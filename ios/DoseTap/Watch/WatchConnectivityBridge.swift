import Foundation
import Combine
import DoseCore
import UIKit
import WatchConnectivity
import os.log

private let bridgeLog = Logger(subsystem: "com.dosetap.app", category: "WatchConnectivityBridge")

@available(iOS 15.0, *)
@MainActor
final class WatchConnectivityBridge: NSObject {
    static let shared = WatchConnectivityBridge()

    private var container: AppContainer?
    private var router: WatchCommandRouter?
    private var publisher: WatchSnapshotPublisher?
    private var deferredQueuedCommands: [WatchCommand] = []
    private var protectedDataObserver: NSObjectProtocol?
    private var isActivated = false

    private override init() {
        super.init()
    }

    func activate(container: AppContainer) {
        self.container = container
        configurePipelineIfNeeded(container: container)

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if !isActivated || session.activationState != .activated {
            session.activate()
            isActivated = true
        }
    }

    func configure(container: AppContainer) {
        self.container = container
        configurePipelineIfNeeded(container: container)
    }

    private func configurePipelineIfNeeded(container: AppContainer) {
        if publisher == nil {
            publisher = WatchSnapshotPublisher(
                sessionRepository: container.sessionRepository,
                eventLogger: container.eventLogger,
                settings: container.settings,
                alarmService: container.alarmService,
                themeManager: .shared,
                nowProvider: { container.dateProvider.now() }
            ) { [weak self] snapshot in
                self?.pushSnapshot(snapshot)
            }
        }

        if router == nil {
            router = WatchCommandRouter(
                coordinator: container.doseCoordinator,
                sessionRepository: container.sessionRepository,
                snapshotProvider: { [weak self] in self?.publisher?.buildNextSnapshot() },
                nowProvider: { container.dateProvider.now() },
                protectedDataProvider: { UIApplication.shared.isProtectedDataAvailable }
            )
            container.sessionRepository.recoverInFlightWatchReceipts(now: container.dateProvider.now())
        }

        if protectedDataObserver == nil {
            protectedDataObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.retryDeferredQueuedCommands()
                }
            }
        }
    }

    private var canCommunicateWithWatch: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    private func pushSnapshot(_ snapshot: WatchSessionSnapshot) {
        guard canCommunicateWithWatch else { return }
        guard let envelope = try? WatchWireCodec.encodeSnapshotEnvelope(snapshot) else { return }
        let session = WCSession.default
        do {
            try session.updateApplicationContext(envelope)
        } catch {
            bridgeLog.error("Failed updating watch applicationContext")
        }
        if session.isReachable {
            session.sendMessage(envelope, replyHandler: nil) { _ in
                bridgeLog.debug("Live watch snapshot sendMessage failed; context remains updated")
            }
        }
    }

    private func pushAckBatch(_ acks: [WatchCommandAck]) {
        guard !acks.isEmpty, canCommunicateWithWatch else { return }
        guard let envelope = try? WatchWireCodec.encodeAckBatchEnvelope(acks) else { return }
        WCSession.default.transferUserInfo(envelope)
    }

    private func processDecodedCommandData(
        _ commandData: Data,
        transport: WatchTransport,
        reply: (([String: Any]) -> Void)?
    ) async {
        let bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "DoseTapWatchCommand")
        defer {
            if bgTaskId != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskId)
            }
        }

        guard canCommunicateWithWatch else {
            return
        }

        guard let router else {
            let fallbackAck = WatchCommandAck(
                commandId: UUID(),
                kind: .requestSnapshot,
                outcome: .retryLater(.phoneNotConfigured),
                message: "DoseTap on iPhone is still starting.",
                decidedAt: Date()
            )
            if let reply, let envelope = try? WatchWireCodec.encodeAckEnvelope(fallbackAck) {
                reply(envelope)
            }
            return
        }

        switch WatchWireCodec.decodeCommandData(commandData) {
        case .failure(let rejectCode):
            let ack = WatchCommandAck(
                commandId: UUID(),
                kind: .requestSnapshot,
                outcome: .rejected(rejectCode),
                message: "Watch command rejected.",
                decidedAt: Date()
            )
            if let reply, let envelope = try? WatchWireCodec.encodeAckEnvelope(ack, snapshot: publisher?.buildNextSnapshot()) {
                reply(envelope)
            }
        case .success(let command):
            let response = await router.handle(command, transport: transport)
            if transport == .queued, case .retryLater = response.ack.outcome {
                if !deferredQueuedCommands.contains(where: { $0.id == command.id }) {
                    deferredQueuedCommands.append(command)
                }
            }
            if let snapshot = response.snapshot {
                pushSnapshot(snapshot)
            }
            if let reply {
                if let envelope = try? WatchWireCodec.encodeAckEnvelope(response.ack, snapshot: response.snapshot) {
                    reply(envelope)
                }
            } else if transport == .queued {
                pushAckBatch([response.ack])
            }
        }
    }

    private func retryDeferredQueuedCommands() async {
        guard let router, !deferredQueuedCommands.isEmpty else { return }
        let pending = deferredQueuedCommands
        deferredQueuedCommands.removeAll()
        var acksToSend: [WatchCommandAck] = []
        var latestSnapshot: WatchSessionSnapshot?
        for command in pending {
            let response = await router.handle(command, transport: .queued)
            if case .retryLater = response.ack.outcome {
                deferredQueuedCommands.append(command)
            } else {
                acksToSend.append(response.ack)
                if let snap = response.snapshot {
                    latestSnapshot = snap
                }
            }
        }
        if let latestSnapshot {
            pushSnapshot(latestSnapshot)
        }
        pushAckBatch(acksToSend)
    }
}

@available(iOS 15.0, *)
extension WatchConnectivityBridge: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            if activationState == .activated {
                self.publisher?.publishImmediately(reason: "wcsession_activated")
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            if session.isReachable {
                self.publisher?.publishImmediately(reason: "watch_reachable")
            }
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.publisher?.publishImmediately(reason: "watch_state_changed")
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let extracted = WatchWireCodec.extractEnvelope(from: message, expectedType: .command)
        nonisolated(unsafe) let reply = replyHandler
        Task { @MainActor in
            switch extracted {
            case .failure(let rejectCode):
                let ack = WatchCommandAck(
                    commandId: UUID(),
                    kind: .requestSnapshot,
                    outcome: .rejected(rejectCode),
                    message: "Watch command rejected.",
                    decidedAt: Date()
                )
                if let env = try? WatchWireCodec.encodeAckEnvelope(ack, snapshot: self.publisher?.buildNextSnapshot()) {
                    reply(env)
                }
            case .success(let envelope):
                await self.processDecodedCommandData(envelope.payloadData, transport: .live) { dict in
                    reply(dict)
                }
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard case .success(let envelope) = WatchWireCodec.extractEnvelope(from: message, expectedType: .command) else {
            return
        }
        Task { @MainActor in
            await self.processDecodedCommandData(envelope.payloadData, transport: .live, reply: nil)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard case .success(let envelope) = WatchWireCodec.extractEnvelope(from: userInfo, expectedType: .command) else {
            return
        }
        Task { @MainActor in
            await self.processDecodedCommandData(envelope.payloadData, transport: .queued, reply: nil)
        }
    }
}
