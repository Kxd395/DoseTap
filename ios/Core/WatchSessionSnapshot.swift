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
    public let dose2Recorded: Bool
    public let dose2Time: Date?
    public let dose2TimeUnknown: Bool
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
        recentAcks: [WatchCommandAck],
        dose2Recorded: Bool? = nil,
        dose2TimeUnknown: Bool = false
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
        self.dose2Recorded = dose2Recorded ?? (dose2Time != nil || dose2TimeUnknown)
        self.dose2Time = dose2Time
        self.dose2TimeUnknown = dose2TimeUnknown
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

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, publisherId, snapshotRevision, generatedAt, phoneSessionKey
        case sessionId, sessionDate, dose1Recorded, dose1Time, dose1TimeUnknown
        case dose2Recorded, dose2Time, dose2TimeUnknown, dose2Skipped
        case snoozeCount, maxSnoozes, snoozeDurationMinutes, targetIntervalMinutes
        case dose2ReminderEnabled, preferredTargetIntervalMinutes, preferredReminderEnabled
        case scheduledAlarmTime, wakeFinalTime, checkInCompleted, timezoneIdentifier
        case timezoneOffsetMinutes, bathroomCount, lastBathroomTime, bathroomCooldownSeconds
        case sleepEventCooldownSeconds, nightModeActive, hapticsEnabled, recentNightEvents
        case isSessionBlockedByPriorReview, blockedReason, phoneEvaluatedPhase, recentAcks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedDose2Time = try c.decodeIfPresent(Date.self, forKey: .dose2Time)
        let decodedDose2Unknown = try c.decodeIfPresent(Bool.self, forKey: .dose2TimeUnknown) ?? false
        let decodedDose2Recorded = try c.decodeIfPresent(Bool.self, forKey: .dose2Recorded) ?? (decodedDose2Time != nil || decodedDose2Unknown)
        self.init(
            schemaVersion: try c.decode(Int.self, forKey: .schemaVersion),
            publisherId: try c.decode(UUID.self, forKey: .publisherId),
            snapshotRevision: try c.decode(Int64.self, forKey: .snapshotRevision),
            generatedAt: try c.decode(Date.self, forKey: .generatedAt),
            phoneSessionKey: try c.decode(String.self, forKey: .phoneSessionKey),
            sessionId: try c.decodeIfPresent(String.self, forKey: .sessionId),
            sessionDate: try c.decodeIfPresent(String.self, forKey: .sessionDate),
            dose1Recorded: try c.decode(Bool.self, forKey: .dose1Recorded),
            dose1Time: try c.decodeIfPresent(Date.self, forKey: .dose1Time),
            dose1TimeUnknown: try c.decode(Bool.self, forKey: .dose1TimeUnknown),
            dose2Time: decodedDose2Time,
            dose2Skipped: try c.decode(Bool.self, forKey: .dose2Skipped),
            snoozeCount: try c.decode(Int.self, forKey: .snoozeCount),
            maxSnoozes: try c.decode(Int.self, forKey: .maxSnoozes),
            snoozeDurationMinutes: try c.decode(Int.self, forKey: .snoozeDurationMinutes),
            targetIntervalMinutes: try c.decodeIfPresent(Int.self, forKey: .targetIntervalMinutes),
            dose2ReminderEnabled: try c.decode(Bool.self, forKey: .dose2ReminderEnabled),
            preferredTargetIntervalMinutes: try c.decode(Int.self, forKey: .preferredTargetIntervalMinutes),
            preferredReminderEnabled: try c.decode(Bool.self, forKey: .preferredReminderEnabled),
            scheduledAlarmTime: try c.decodeIfPresent(Date.self, forKey: .scheduledAlarmTime),
            wakeFinalTime: try c.decodeIfPresent(Date.self, forKey: .wakeFinalTime),
            checkInCompleted: try c.decode(Bool.self, forKey: .checkInCompleted),
            timezoneIdentifier: try c.decode(String.self, forKey: .timezoneIdentifier),
            timezoneOffsetMinutes: try c.decode(Int.self, forKey: .timezoneOffsetMinutes),
            bathroomCount: try c.decode(Int.self, forKey: .bathroomCount),
            lastBathroomTime: try c.decodeIfPresent(Date.self, forKey: .lastBathroomTime),
            bathroomCooldownSeconds: try c.decode(Int.self, forKey: .bathroomCooldownSeconds),
            sleepEventCooldownSeconds: try c.decode([String: Int].self, forKey: .sleepEventCooldownSeconds),
            nightModeActive: try c.decode(Bool.self, forKey: .nightModeActive),
            hapticsEnabled: try c.decode(Bool.self, forKey: .hapticsEnabled),
            recentNightEvents: try c.decode([WatchNightEventSummary].self, forKey: .recentNightEvents),
            isSessionBlockedByPriorReview: try c.decode(Bool.self, forKey: .isSessionBlockedByPriorReview),
            blockedReason: try c.decodeIfPresent(WatchHandoffReason.self, forKey: .blockedReason),
            phoneEvaluatedPhase: try c.decode(WatchPhaseCode.self, forKey: .phoneEvaluatedPhase),
            recentAcks: try c.decode([WatchCommandAck].self, forKey: .recentAcks),
            dose2Recorded: decodedDose2Recorded,
            dose2TimeUnknown: decodedDose2Unknown
        )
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
