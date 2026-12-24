import Foundation
import DoseCore
import WatchConnectivity
import os.log

private let clientLog = Logger(subsystem: "com.dosetap.ios.watchkitapp", category: "WatchSessionClient")

@MainActor
final class WatchSessionClient: NSObject {
    static let shared = WatchSessionClient()

    let sender = WatchCommandSender()

    var onSnapshotReceived: (@MainActor (WatchSessionSnapshot) -> Void)?
    var onAcksReceived: (@MainActor ([WatchCommandAck]) -> Void)?
    var onLinkChanged: (@MainActor (_ isReachable: Bool, _ companionInstalled: Bool) -> Void)?
    var onContentPendingResolved: (@MainActor () -> Void)?

    private var isActivated = false

    private override init() {
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if !isActivated || session.activationState != .activated {
            session.activate()
            isActivated = true
        }
        publishCurrentLinkState(session)
        consumeExistingApplicationContext(session)
    }

    var isReachable: Bool {
        WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable
    }

    var isCompanionInstalled: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated else { return true }
        return session.isCompanionAppInstalled
    }

    var hasContentPending: Bool {
        WCSession.isSupported() && WCSession.default.hasContentPending
    }

    private func publishCurrentLinkState(_ session: WCSession) {
        let installed = session.activationState == .activated ? session.isCompanionAppInstalled : true
        onLinkChanged?(session.isReachable, installed)
    }

    private func consumeExistingApplicationContext(_ session: WCSession) {
        let context = session.receivedApplicationContext
        guard !context.isEmpty else { return }
        if case .success(let snapshot) = WatchWireCodec.decodeSnapshotEnvelope(context) {
            onSnapshotReceived?(snapshot)
        }
    }

    private func handleIncomingEnvelope(_ extracted: Result<WatchDecodedEnvelope, WatchRejectCode>) {
        guard case .success(let envelope) = extracted else { return }
        switch envelope.type {
        case .snapshot:
            if case .success(let snapshot) = WatchWireCodec.decodeSnapshotData(envelope.payloadData) {
                onSnapshotReceived?(snapshot)
            }
        case .ack:
            if case .success(let ack) = WatchWireCodec.decodeAckData(envelope.payloadData) {
                onAcksReceived?([ack])
            }
            if let snapData = envelope.snapshotData,
               case .success(let snapshot) = WatchWireCodec.decodeSnapshotData(snapData) {
                onSnapshotReceived?(snapshot)
            }
        case .ackBatch:
            if case .success(let acks) = WatchWireCodec.decodeAckBatchData(envelope.payloadData) {
                onAcksReceived?(acks)
            }
        case .command:
            break
        }
    }
}

extension WatchSessionClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let hasPending = session.hasContentPending
        let reachable = session.isReachable
        let installed = activationState == .activated ? session.isCompanionAppInstalled : true
        let contextEnvelope = session.receivedApplicationContext.isEmpty
            ? nil
            : WatchWireCodec.extractEnvelope(from: session.receivedApplicationContext)
        Task { @MainActor in
            if error != nil {
                clientLog.error("WCSession activation completed with error")
            }
            self.onLinkChanged?(reachable, installed)
            if let contextEnvelope {
                self.handleIncomingEnvelope(contextEnvelope)
            }
            if !hasPending {
                self.onContentPendingResolved?()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        let installed = session.activationState == .activated ? session.isCompanionAppInstalled : true
        Task { @MainActor in
            self.onLinkChanged?(reachable, installed)
        }
    }

    nonisolated func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        let installed = session.activationState == .activated ? session.isCompanionAppInstalled : true
        Task { @MainActor in
            self.onLinkChanged?(reachable, installed)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let extracted = WatchWireCodec.extractEnvelope(from: applicationContext)
        let hasPending = session.hasContentPending
        Task { @MainActor in
            self.handleIncomingEnvelope(extracted)
            if !hasPending {
                self.onContentPendingResolved?()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let extracted = WatchWireCodec.extractEnvelope(from: message)
        Task { @MainActor in
            self.handleIncomingEnvelope(extracted)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let extracted = WatchWireCodec.extractEnvelope(from: userInfo)
        let hasPending = session.hasContentPending
        Task { @MainActor in
            self.handleIncomingEnvelope(extracted)
            if !hasPending {
                self.onContentPendingResolved?()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        nonisolated(unsafe) let transfer = userInfoTransfer
        let hasPending = session.hasContentPending
        Task { @MainActor in
            self.sender.handleTransferFinished(transfer, error: error)
            if !hasPending {
                self.onContentPendingResolved?()
            }
        }
    }
}
