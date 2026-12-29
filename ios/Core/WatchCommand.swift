import Foundation

public struct WatchCommandExpectation: Codable, Equatable, Sendable {
    public let publisherId: UUID?
    public let snapshotRevision: Int64?
    public let sessionId: String?
    public let sessionDate: String?
    public let dose1Time: Date?
    public let dose2Recorded: Bool
    public let dose2Skipped: Bool
    public let snoozeCount: Int?

    public init(
        publisherId: UUID? = nil,
        snapshotRevision: Int64? = nil,
        sessionId: String? = nil,
        sessionDate: String? = nil,
        dose1Time: Date? = nil,
        dose2Recorded: Bool = false,
        dose2Skipped: Bool = false,
        snoozeCount: Int? = nil
    ) {
        self.publisherId = publisherId
        self.snapshotRevision = snapshotRevision
        self.sessionId = sessionId
        self.sessionDate = sessionDate
        self.dose1Time = dose1Time
        self.dose2Recorded = dose2Recorded
        self.dose2Skipped = dose2Skipped
        self.snoozeCount = snoozeCount
    }

    public static func from(_ snapshot: WatchSessionSnapshot?) -> WatchCommandExpectation {
        guard let snapshot else {
            return WatchCommandExpectation()
        }
        return WatchCommandExpectation(
            publisherId: snapshot.publisherId,
            snapshotRevision: snapshot.snapshotRevision,
            sessionId: snapshot.sessionId,
            sessionDate: snapshot.sessionDate ?? snapshot.phoneSessionKey,
            dose1Time: snapshot.dose1Time,
            dose2Recorded: snapshot.dose2Recorded || snapshot.dose2Time != nil,
            dose2Skipped: snapshot.dose2Skipped,
            snoozeCount: snapshot.snoozeCount
        )
    }
}

public struct WatchCommand: Codable, Equatable, Sendable, Identifiable {
    public let schemaVersion: Int
    public let commandId: UUID
    public let kind: WatchCommandKind
    public let issuedAt: Date
    public let occurredAt: Date?
    public let expectation: WatchCommandExpectation
    public let payload: WatchCommandPayload

    public var id: UUID { commandId }

    public var isQueueable: Bool {
        schemaVersion == WatchCompanionSchema.version && kind.isQueueable && payload.kind == kind
    }

    public static func refresh(snapshot: WatchSessionSnapshot?, now: Date) -> WatchCommand {
        WatchCommand(kind: .requestSnapshot, issuedAt: now, expectation: .from(snapshot), payload: .snapshotRequest)
    }

    public init(
        schemaVersion: Int = WatchCompanionSchema.version,
        commandId: UUID = UUID(),
        kind: WatchCommandKind,
        issuedAt: Date,
        occurredAt: Date? = nil,
        expectation: WatchCommandExpectation,
        payload: WatchCommandPayload
    ) {
        self.schemaVersion = schemaVersion
        self.commandId = commandId
        self.kind = kind
        self.issuedAt = issuedAt
        self.occurredAt = occurredAt
        self.expectation = expectation
        self.payload = payload
    }
}
