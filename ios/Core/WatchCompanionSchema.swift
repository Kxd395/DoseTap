import Foundation

public enum WatchCompanionSchema {
    public static let version = 1
    public static let schemaKey = "dt.schema"
    public static let typeKey = "dt.type"
    public static let payloadKey = "dt.payload"
    public static let snapshotKey = "dt.snapshot"

    public static let maxCommandBytes = 16_384
    public static let maxSnapshotBytes = 49_152
    public static let maxRecentNightEvents = 20
    public static let maxRecentAcks = 20
    public static let maxQueuedActions = 200

    public static let liveDoseCommandMaxAge: TimeInterval = 120
    public static let snoozeCommandMaxAge: TimeInterval = 60
    public static let maxFutureSkew: TimeInterval = 300
    public static let sleepEventMaxAge: TimeInterval = 7 * 86_400

    public static let undoWindow: TimeInterval = 5
    public static let undoServerLimit: TimeInterval = 600

    public static let freshSnapshotAge: TimeInterval = 300
    public static let staleSnapshotAge: TimeInterval = 1_800

    public static let validDose1Targets: [Int] = [165, 180, 195, 210, 225]

    /// Owner decision gate G11: allow Watch medication commands while the paired iPhone is
    /// locked after first unlock (SQLite remains accessible after first unlock).
    public static let medicationCommandsWhilePhoneLocked = true

    public static let maxAckMessageLength = 140
}

public enum WatchMessageType: String, Codable, Equatable, Sendable {
    case snapshot
    case command
    case ack
    case ackBatch
}

public enum WatchTransport: String, Codable, Equatable, Sendable {
    case live
    case queued
}
