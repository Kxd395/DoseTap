import Foundation

public struct WatchCommandAck: Codable, Equatable, Sendable, Identifiable {
    public let schemaVersion: Int
    public let commandId: UUID
    public let kind: WatchCommandKind
    public let outcome: WatchCommandOutcome
    public let message: String
    public let committedEventId: String?
    public let committedSessionId: String?
    public let decidedAt: Date
    public let isReplay: Bool

    public var id: UUID { commandId }

    public init(
        schemaVersion: Int = WatchCompanionSchema.version,
        commandId: UUID,
        kind: WatchCommandKind,
        outcome: WatchCommandOutcome,
        message: String,
        committedEventId: String? = nil,
        committedSessionId: String? = nil,
        decidedAt: Date,
        isReplay: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.commandId = commandId
        self.kind = kind
        self.outcome = outcome
        self.message = Self.clampedMessage(message)
        self.committedEventId = committedEventId
        self.committedSessionId = committedSessionId
        self.decidedAt = decidedAt
        self.isReplay = isReplay
    }

    public func matches(id: UUID, kind: WatchCommandKind) -> Bool {
        schemaVersion == WatchCompanionSchema.version && commandId == id && self.kind == kind
    }

    public func asReplay() -> WatchCommandAck {
        WatchCommandAck(
            schemaVersion: schemaVersion,
            commandId: commandId,
            kind: kind,
            outcome: outcome,
            message: message,
            committedEventId: committedEventId,
            committedSessionId: committedSessionId,
            decidedAt: decidedAt,
            isReplay: true
        )
    }

    private static func clampedMessage(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > WatchCompanionSchema.maxAckMessageLength else { return trimmed }
        return String(trimmed.prefix(WatchCompanionSchema.maxAckMessageLength - 1)) + "…"
    }
}

/// Retain only identity while delivery is uncertain. There is no mutation payload to resend.
public enum WatchLiveCommandState: Equatable, Sendable {
    case sending(commandId: UUID, kind: WatchCommandKind, issuedAt: Date)
    case result(WatchCommandAck)
    case unknown(commandId: UUID, kind: WatchCommandKind, issuedAt: Date)

    public func receipt(in acks: [WatchCommandAck]) -> WatchCommandAck? {
        switch self {
        case .sending(let id, let kind, _), .unknown(let id, let kind, _):
            return acks.first { $0.matches(id: id, kind: kind) && $0.outcome.isStoredInLedger }
        case .result:
            return nil
        }
    }
}
