import Foundation
import DoseCore

@MainActor
struct WatchSnapshotBuilder {
    let sessionRepository: SessionRepository
    let settings: UserSettingsManager
    let alarmService: AlarmService
    let themeManager: ThemeManager
    let nowProvider: () -> Date
    let timeZoneProvider: () -> TimeZone

    init(
        sessionRepository: SessionRepository,
        settings: UserSettingsManager? = nil,
        alarmService: AlarmService? = nil,
        themeManager: ThemeManager? = nil,
        nowProvider: @escaping () -> Date = Date.init,
        timeZoneProvider: @escaping () -> TimeZone = { TimeZone.autoupdatingCurrent }
    ) {
        self.sessionRepository = sessionRepository
        self.settings = settings ?? .shared
        self.alarmService = alarmService ?? .shared
        self.themeManager = themeManager ?? .shared
        self.nowProvider = nowProvider
        self.timeZoneProvider = timeZoneProvider
    }

    /// Pure read of committed phone state. Must never call mutating repository methods.
    func build(publisherId: UUID, revision: Int64) -> WatchSessionSnapshot {
        let now = nowProvider()
        let timeZone = timeZoneProvider()
        let policyMaxSnoozes = alarmService.maxSnoozesAllowed

        let needsReview = !sessionRepository.medicationProjectionIsCurrent()
            || sessionRepository.hasUnprojectedMedicationEvidence
        let dose1Recorded = !needsReview && sessionRepository.dose1Time != nil
        let verifiedDose1 = needsReview ? nil : sessionRepository.dose1TimeForReminders
        let dose1TimeUnknown = !needsReview && (sessionRepository.isDose1TimeUnknown || (dose1Recorded && verifiedDose1 == nil))
        let dose2Recorded = !needsReview && sessionRepository.dose2Time != nil
        let dose2TimeUnknown = !needsReview && sessionRepository.isDose2TimeUnknown
        let verifiedDose2 = (needsReview || dose2TimeUnknown) ? nil : sessionRepository.dose2Time
        let verifiedSkip = !needsReview && sessionRepository.dose2Skipped

        let context = DoseWindowCalculator(
            config: DoseCore.DoseWindowConfig(maxSnoozes: policyMaxSnoozes),
            now: { now }
        ).context(
            dose1At: verifiedDose1,
            dose2TakenAt: verifiedDose2,
            dose2Skipped: verifiedSkip,
            snoozeCount: sessionRepository.snoozeCount,
            wakeFinalAt: sessionRepository.wakeFinalTime,
            checkInCompleted: sessionRepository.checkInCompleted,
            dose1TimeUnknown: dose1TimeUnknown,
            dose2TimeUnknown: dose2TimeUnknown
        )

        let dose2ReminderEnabled: Bool
        if let activeSessionId = sessionRepository.activeSessionId {
            dose2ReminderEnabled = !alarmService.dose2RemindersDisabled(sessionId: activeSessionId)
        } else {
            dose2ReminderEnabled = settings.dose2ReminderEnabled
        }

        let preferredTarget = settings.validTargetOptions.contains(settings.targetIntervalMinutes)
            ? settings.targetIntervalMinutes
            : 165

        let tonightEvents = sessionRepository.fetchTonightSleepEvents()
            .sorted { $0.timestamp > $1.timestamp }
        let boundedEvents = Array(tonightEvents.prefix(WatchCompanionSchema.maxRecentNightEvents))
        let watchEventIds = sessionRepository.watchSourcedEventIds(in: boundedEvents.map(\.id))

        let recentNightEvents: [WatchNightEventSummary] = boundedEvents.map { stored in
            WatchNightEventSummary(
                id: stored.id,
                eventType: EventType(stored.eventType).canonicalString,
                occurredAt: stored.timestamp,
                source: watchEventIds.contains(stored.id) ? .watch : .phone
            )
        }

        let bathroomEvents = tonightEvents.filter {
            EventType($0.eventType).canonicalString == WatchSleepEventKind.bathroom.storageType
        }
        let bathroomCount = bathroomEvents.count
        let lastBathroomTime = bathroomEvents.map(\.timestamp).max()

        var cooldowns: [String: Int] = [:]
        for kind in WatchSleepEventKind.allCases {
            cooldowns[kind.rawValue] = Int(settings.cooldown(for: kind.storageType))
        }
        let bathroomCooldownSeconds = cooldowns[WatchSleepEventKind.bathroom.rawValue]
            ?? WatchSleepEventKind.bathroom.defaultCooldownSeconds

        let blocked: (isBlocked: Bool, reason: WatchHandoffReason?)
        if needsReview {
            blocked = (true, .sessionBoundary)
        } else if sessionRepository.wakeFinalTime != nil && !sessionRepository.checkInCompleted {
            blocked = (true, .morningCheckIn)
        } else if !dose1Recorded && !sessionRepository.dose1OccurrenceIsInCurrentNight(now) {
            blocked = (true, .sessionBoundary)
        } else {
            blocked = (false, nil)
        }

        let recentAcks = sessionRepository.recentWatchAcks(limit: WatchCompanionSchema.maxRecentAcks)

        return WatchSessionSnapshot(
            schemaVersion: WatchCompanionSchema.version,
            publisherId: publisherId,
            snapshotRevision: revision,
            generatedAt: now,
            phoneSessionKey: sessionRepository.currentSessionKey,
            sessionId: sessionRepository.activeSessionId,
            sessionDate: sessionRepository.activeSessionDate,
            dose1Recorded: dose1Recorded,
            dose1Time: verifiedDose1,
            dose1TimeUnknown: dose1TimeUnknown,
            dose2Time: verifiedDose2,
            dose2Skipped: verifiedSkip,
            snoozeCount: sessionRepository.snoozeCount,
            maxSnoozes: policyMaxSnoozes,
            snoozeDurationMinutes: alarmService.snoozeDurationMinutes,
            targetIntervalMinutes: (dose1Recorded && !dose1TimeUnknown) ? sessionRepository.activeDoseTargetMinutes : nil,
            dose2ReminderEnabled: dose2ReminderEnabled,
            preferredTargetIntervalMinutes: preferredTarget,
            preferredReminderEnabled: settings.dose2ReminderEnabled,
            scheduledAlarmTime: (!needsReview && !dose1TimeUnknown && alarmService.alarmScheduled) ? alarmService.targetWakeTime : nil,
            wakeFinalTime: sessionRepository.wakeFinalTime,
            checkInCompleted: sessionRepository.checkInCompleted,
            timezoneIdentifier: timeZone.identifier,
            timezoneOffsetMinutes: timeZone.secondsFromGMT(for: now) / 60,
            bathroomCount: bathroomCount,
            lastBathroomTime: lastBathroomTime,
            bathroomCooldownSeconds: bathroomCooldownSeconds,
            sleepEventCooldownSeconds: cooldowns,
            nightModeActive: themeManager.currentTheme == .night || themeManager.isAutomaticNightActive,
            hapticsEnabled: settings.hapticsEnabled,
            recentNightEvents: recentNightEvents,
            isSessionBlockedByPriorReview: blocked.isBlocked,
            blockedReason: blocked.reason,
            phoneEvaluatedPhase: WatchPhaseCode(context.phase),
            recentAcks: recentAcks,
            dose2Recorded: dose2Recorded,
            dose2TimeUnknown: dose2TimeUnknown
        )
    }
}
