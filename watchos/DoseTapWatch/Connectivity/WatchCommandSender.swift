import Foundation
import DoseCore
import WatchConnectivity
import os.log

private let senderLog = Logger(subsystem: "com.dosetap.ios.watchkitapp", category: "WatchCommandSender")

/// Single watch-side owner of WatchConnectivity outbound transfers.
/// Medication commands are strictly live `sendMessage` only (never `transferUserInfo`).
@MainActor
final class WatchCommandSender {
    var canRetryTransfer: ((WatchCommand) -> Bool)?
    private var transfersByCommandId: [UUID: WCSessionUserInfoTransfer] = [:]

    func sendLiveCommand(
        _ command: WatchCommand,
        timeoutSeconds: TimeInterval = 15,
        onReply: @escaping @MainActor (Result<(WatchCommandAck, WatchSessionSnapshot?), WatchLiveSendError>) -> Void
    ) {
        guard WCSession.isSupported() else {
            onReply(.failure(.notReachable))
            return
        }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            onReply(.failure(.notReachable))
            return
        }
        guard let envelope = try? WatchWireCodec.encodeCommandEnvelope(command) else {
            onReply(.failure(.encodingFailed))
            return
        }

        final class CompletionGate: @unchecked Sendable {
            private let lock = NSLock()
            private var resolved = false
            func claim() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                guard !resolved else { return false }
                resolved = true
                return true
            }
        }

        let gate = CompletionGate()

        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled, gate.claim() else { return }
            senderLog.warning("Live watch command timed out kind=\(command.kind.rawValue, privacy: .private)")
            onReply(.failure(.timedOut))
        }

        session.sendMessage(
            envelope,
            replyHandler: { reply in
                let decoded = WatchWireCodec.decodeAckEnvelope(reply)
                Task { @MainActor in
                    timeoutTask.cancel()
                    guard gate.claim() else { return }
                    switch decoded {
                    case .success(let pair) where pair.ack.matches(id: command.id, kind: command.kind):
                        onReply(.success(pair))
                    case .success, .failure:
                        onReply(.failure(.malformedReply))
                    }
                }
            },
            errorHandler: { _ in
                Task { @MainActor in
                    timeoutTask.cancel()
                    guard gate.claim() else { return }
                    onReply(.failure(.transportFailed))
                }
            }
        )
    }

    /// Queues a non-medication sleep event or undo via guaranteed `transferUserInfo` delivery,
    /// plus a live `sendMessage` fast-path if iPhone is currently reachable.
    func enqueueSleepEventTransfer(
        _ command: WatchCommand,
        onFastReply: @escaping @MainActor (WatchCommandAck, WatchSessionSnapshot?) -> Void
    ) {
        guard command.isQueueable else {
            senderLog.error("Refused to queue medication command via transferUserInfo")
            return
        }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard let envelope = try? WatchWireCodec.encodeCommandEnvelope(command) else { return }

        if transfersByCommandId[command.commandId] == nil {
            let transfer = session.transferUserInfo(envelope)
            transfersByCommandId[command.commandId] = transfer
        }

        if session.activationState == .activated, session.isReachable {
            sendLiveCommand(command, timeoutSeconds: 8) { result in
                if case .success(let pair) = result {
                    onFastReply(pair.0, pair.1)
                }
            }
        }
    }

    /// Re-sends a still-pending sleep event using live `sendMessage` only (avoiding duplicate transfers).
    func resendPendingLive(
        _ command: WatchCommand,
        onReply: @escaping @MainActor (WatchCommandAck, WatchSessionSnapshot?) -> Void
    ) {
        guard command.isQueueable else { return }
        sendLiveCommand(command, timeoutSeconds: 8) { result in
            if case .success(let pair) = result {
                onReply(pair.0, pair.1)
            }
        }
    }

    /// Cancels an outstanding `transferUserInfo` matching `targetCommandId` (used on 5s Undo).
    func cancelPendingTransfer(for targetCommandId: UUID) {
        if let transfer = transfersByCommandId.removeValue(forKey: targetCommandId) {
            transfer.cancel()
        }
        guard WCSession.isSupported() else { return }
        for transfer in WCSession.default.outstandingUserInfoTransfers {
            if case .success(let cmd) = WatchWireCodec.decodeCommandEnvelope(transfer.userInfo),
               cmd.commandId == targetCommandId {
                transfer.cancel()
            }
        }
    }

    func handleTransferFinished(_ transfer: WCSessionUserInfoTransfer, error: Error?) {
        guard case .success(let cmd) = WatchWireCodec.decodeCommandEnvelope(transfer.userInfo) else {
            return
        }
        transfersByCommandId.removeValue(forKey: cmd.commandId)
        if error != nil, cmd.isQueueable, canRetryTransfer?(cmd) == true {
            if let envelope = try? WatchWireCodec.encodeCommandEnvelope(cmd) {
                transfersByCommandId[cmd.commandId] = WCSession.default.transferUserInfo(envelope)
            }
        }
    }
}

enum WatchLiveSendError: Error, Equatable, Sendable {
    case notReachable
    case encodingFailed
    case timedOut
    case malformedReply
    case transportFailed
}
