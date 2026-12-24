import Foundation

public struct WatchSessionSnapshot: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let publisherId: UUID
    public let snapshotRevision: Int64
    public let generatedAt: Date
    public let phoneSessionKey: String
    public let sessionId: String?
    public let sessionDate: String?
    public let dose1Recorded: Bool
    public let dose1Time: Date?
    public let dose1TimeUnknown: Bool
    public let dose2Time: Date?
    public let dose2Skipped: Bool
    public let snoozeCount: Int
    public let maxSnoozes: Int
    public let snoozeDurationMinutes: Int
    public let targetIntervalMinutes: Int?
    public let dose2ReminderEnabled: Bool
    public let preferredTargetIntervalMinutes: Int
    public let preferredReminderEnabled: Bool
    public let scheduledAlarmTime: Date?
    public let wakeFinalTime: Date?
    public let checkInCompleted: Bool
    public let timezoneIdentifier: String
    public let timezoneOffsetMinutes: Int
    public let bathroomCount: Int
    public let lastBathroomTime: Date?
    public let bathroomCooldownSeconds: Int
    public let sleepEventCooldownSeconds: [String: Int]
    public let nightModeActive: Bool
    public let hapticsEnabled: Bool
    public let recentNightEvents: [WatchNightEventSummary]
    public let isSessionBlockedByPriorReview: Bool
    public let blockedReason: WatchHandoffReason?
    public let phoneEvaluatedPhase: WatchPhaseCode
    public let recentAcks: [WatchCommandAck]

    public init(
        schemaVersion: Int = WatchCompanionSchema.version,
        publisherId: UUID,
        snapshotRevision: Int64,
        generatedAt: Date,
        phoneSessionKey: String,
        sessionId: String?,
        sessionDate: String?,
        dose1Recorded: Bool,
        dose1Time: Date?,
        dose1TimeUnknown: Bool,
        dose2Time: Date?,
        dose2Skipped: Bool,
        snoozeCount: Int,
        maxSnoozes: Int,
        snoozeDurationMinutes: Int,
        targetIntervalMinutes: Int?,
        dose2ReminderEnabled: Bool,
        preferredTargetIntervalMinutes: Int,
        preferredReminderEnabled: Bool,
        scheduledAlarmTime: Date?,
        wakeFinalTime: Date?,
        checkInCompleted: Bool,
        timezoneIdentifier: String,
        timezoneOffsetMinutes: Int,
        bathroomCount: Int,
        lastBathroomTime: Date?,
        bathroomCooldownSeconds: Int,
        sleepEventCooldownSeconds: [String: Int],
        nightModeActive: Bool,
        hapticsEnabled: Bool,
        recentNightEvents: [WatchNightEventSummary],
        isSessionBlockedByPriorReview: Bool,
        blockedReason: WatchHandoffReason?,
        phoneEvaluatedPhase: WatchPhaseCode,
        recentAcks: [WatchCommandAck]
    ) {
        self.schemaVersion = schemaVersion
        self.publisherId = publisherId
        self.snapshotRevision = snapshotRevision
        self.generatedAt = generatedAt
        self.phoneSessionKey = phoneSessionKey
        self.sessionId = sessionId
        self.sessionDate = sessionDate
        self.dose1Recorded = dose1Recorded
        self.dose1Time = dose1Time
        self.dose1TimeUnknown = dose1TimeUnknown
        self.dose2Time = dose2Time
        self.dose2Skipped = dose2Skipped
        self.snoozeCount = snoozeCount
        self.maxSnoozes = maxSnoozes
        self.snoozeDurationMinutes = snoozeDurationMinutes
        self.targetIntervalMinutes = targetIntervalMinutes
        self.dose2ReminderEnabled = dose2ReminderEnabled
        self.preferredTargetIntervalMinutes = preferredTargetIntervalMinutes
        self.preferredReminderEnabled = preferredReminderEnabled
        self.scheduledAlarmTime = scheduledAlarmTime
        self.wakeFinalTime = wakeFinalTime
        self.checkInCompleted = checkInCompleted
        self.timezoneIdentifier = timezoneIdentifier
        self.timezoneOffsetMinutes = timezoneOffsetMinutes
        self.bathroomCount = bathroomCount
        self.lastBathroomTime = lastBathroomTime
        self.bathroomCooldownSeconds = bathroomCooldownSeconds
        self.sleepEventCooldownSeconds = sleepEventCooldownSeconds
        self.nightModeActive = nightModeActive
        self.hapticsEnabled = hapticsEnabled
        self.recentNightEvents = Array(recentNightEvents.prefix(WatchCompanionSchema.maxRecentNightEvents))
        self.isSessionBlockedByPriorReview = isSessionBlockedByPriorReview
        self.blockedReason = blockedReason
        self.phoneEvaluatedPhase = phoneEvaluatedPhase
        self.recentAcks = Array(recentAcks.prefix(WatchCompanionSchema.maxRecentAcks))
    }

    /// Returns true if an incoming snapshot should replace a cached snapshot.
    public static func shouldAccept(incoming: WatchSessionSnapshot, over existing: WatchSessionSnapshot?) -> Bool {
        guard incoming.schemaVersion == WatchCompanionSchema.version else { return false }
        guard let existing else { return true }
        if incoming.publisherId != existing.publisherId {
            return true
        }
        return incoming.snapshotRevision > existing.snapshotRevision
    }
}
