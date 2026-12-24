import Foundation

public enum WatchPendingState: Codable, Equatable, Sendable {
    case queued
    case sent(attempts: Int, lastAttemptAt: Date)
    case acknowledged(WatchCommandOutcome, at: Date)
    case dismissed
}

public struct WatchPendingAction: Codable, Equatable, Sendable, Identifiable {
    public let command: WatchCommand
    public var state: WatchPendingState
    public let createdAt: Date

    public var id: UUID { command.commandId }

    public init(command: WatchCommand, state: WatchPendingState = .queued, createdAt: Date) {
        self.command = command
        self.state = state
        self.createdAt = createdAt
    }

    public var isPendingDelivery: Bool {
        switch state {
        case .queued, .sent:
            return true
        case .acknowledged, .dismissed:
            return false
        }
    }

    public var acknowledgedOutcome: WatchCommandOutcome? {
        if case .acknowledged(let outcome, _) = state {
            return outcome
        }
        return nil
    }
}
