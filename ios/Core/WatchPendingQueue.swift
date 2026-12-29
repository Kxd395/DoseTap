import Foundation

public enum WatchQueueError: Error, Equatable, Sendable {
    case medicationCommandNotQueueable
    case queueFull
}

public struct WatchPendingQueue: Codable, Equatable, Sendable {
    public private(set) var actions: [WatchPendingAction]

    public init(actions: [WatchPendingAction] = []) {
        self.actions = actions.filter { $0.command.isQueueable }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(actions: try container.decode([WatchPendingAction].self, forKey: .actions))
    }

    public func canRetryTransfer(_ command: WatchCommand) -> Bool {
        command.isQueueable && actions.contains {
            $0.id == command.id && $0.command.payload == command.payload && $0.isPendingDelivery
        }
    }

    /// Enqueue a queueable watch command (sleep event or undo). Medication commands are rejected.
    public mutating func enqueue(_ command: WatchCommand, now: Date) throws {
        guard command.isQueueable else {
            throw WatchQueueError.medicationCommandNotQueueable
        }
        if actions.contains(where: { $0.id == command.commandId }) {
            return
        }
        guard actions.count < WatchCompanionSchema.maxQueuedActions else {
            throw WatchQueueError.queueFull
        }
        actions.append(WatchPendingAction(command: command, state: .queued, createdAt: now))
    }

    public mutating func markSent(_ id: UUID, at now: Date) {
        guard let index = actions.firstIndex(where: { $0.id == id }) else { return }
        switch actions[index].state {
        case .queued:
            actions[index].state = .sent(attempts: 1, lastAttemptAt: now)
        case .sent(let attempts, _):
            actions[index].state = .sent(attempts: attempts + 1, lastAttemptAt: now)
        case .acknowledged, .dismissed:
            break
        }
    }

    /// Idempotently apply an acknowledgement. Transient `retryLater` outcomes keep the action pending.
    public mutating func apply(_ ack: WatchCommandAck) {
        guard let index = actions.firstIndex(where: { ack.matches(id: $0.id, kind: $0.command.kind) }) else { return }
        switch actions[index].state {
        case .acknowledged, .dismissed:
            return
        case .queued, .sent:
            if case .retryLater = ack.outcome {
                return
            }
            actions[index].state = .acknowledged(ack.outcome, at: ack.decidedAt)
        }
    }

    public mutating func apply(recent acks: [WatchCommandAck]) {
        for ack in acks {
            apply(ack)
        }
    }

    /// Dismiss a failed, blocked, or rejected entry from the Night Log.
    public mutating func dismiss(_ id: UUID) {
        guard let index = actions.firstIndex(where: { $0.id == id }) else { return }
        if case .acknowledged(let outcome, _) = actions[index].state, outcome.isDismissibleFailure {
            actions[index].state = .dismissed
        }
    }

    /// Commands eligible for resend using backoff 0 / 15 / 60 / 300 s (capped at 300 s).
    public func resendCandidates(now: Date) -> [WatchCommand] {
        actions.compactMap { action in
            switch action.state {
            case .queued:
                return action.command
            case .sent(let attempts, let lastAttemptAt):
                let delay = Self.backoffSeconds(forAttempts: attempts)
                if now.timeIntervalSince(lastAttemptAt) >= delay {
                    return action.command
                }
                return nil
            case .acknowledged, .dismissed:
                return nil
            }
        }
    }

    public static func backoffSeconds(forAttempts attempts: Int) -> TimeInterval {
        switch attempts {
        case ...0: return 0
        case 1: return 15
        case 2: return 60
        default: return 300
        }
    }

    /// Keep failed logs visible until dismissed, even when a delayed receipt is already old.
    public mutating func prune(acknowledgedBefore cutoff: Date) {
        actions.removeAll { action in
            switch action.state {
            case .dismissed:
                return true
            case .acknowledged(let outcome, let at):
                if case .sleepEvent = action.command.payload, outcome.isDismissibleFailure,
                   outcome != .blocked(.cancelledByUndo) { return false }
                return at < cutoff
            case .queued, .sent:
                return false
            }
        }
    }

    public var pendingCount: Int {
        actions.filter(\.isPendingDelivery).count
    }

    public func pendingActions(of kind: WatchSleepEventKind) -> [WatchPendingAction] {
        let undoneTargetIds: Set<UUID> = Set(actions.compactMap { action in
            guard case .undoSleepEvent(let targetId) = action.command.payload else { return nil }
            if case .acknowledged(let outcome, _) = action.state, !outcome.isSuccessLike {
                return nil
            }
            return targetId
        })
        return actions.filter { action in
            guard action.isPendingDelivery,
                  case .sleepEvent(let eventKind) = action.command.payload,
                  eventKind == kind,
                  !undoneTargetIds.contains(action.id) else {
                return false
            }
            return true
        }
    }

    public func failedSleepEventActions(of kind: WatchSleepEventKind? = nil) -> [WatchPendingAction] {
        actions.filter { action in
            guard case .sleepEvent(let eventKind) = action.command.payload else { return false }
            if let kind, eventKind != kind { return false }
            guard case .acknowledged(let outcome, _) = action.state else { return false }
            if case .blocked(.cancelledByUndo) = outcome { return false }
            return outcome.isDismissibleFailure
        }
    }
}
