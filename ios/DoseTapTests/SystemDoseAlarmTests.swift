import XCTest
import UserNotifications
import DoseCore
import SQLite3
@testable import DoseTap

@MainActor
final class SystemDoseAlarmTests: XCTestCase {
    final class Native: SystemDoseAlarmScheduling {
        var target: Date?
        var denied = false
        var drops = false
        var failNext = false
        var failsCancel = false
        var ignoresCancel = false
        var onSchedule: (() -> Void)?
        var authorizationDescription: String { "Test authorization" }
        func requestAuthorization() async throws { if denied { throw SystemDoseAlarmError.permission } }
        func deadline() throws -> Date? { target }
        func cancel() throws {
            if failsCancel { throw SystemDoseAlarmError.verification }
            if !ignoresCancel { target = nil }
        }
        func schedule(at date: Date) async throws {
            if failNext { failNext = false; throw SystemDoseAlarmError.verification }
            onSchedule?()
            target = drops ? nil : date
        }
    }
    final class SuspendingNative: SystemDoseAlarmScheduling {
        var target: Date?
        var scheduleCalls = 0
        private var pending: (date: Date, continuation: CheckedContinuation<Void, Never>)?
        var authorizationDescription: String { "Test authorization" }
        func requestAuthorization() async throws {}
        func deadline() throws -> Date? { target }
        func cancel() throws { target = nil }
        func schedule(at date: Date) async throws {
            scheduleCalls += 1
            await withCheckedContinuation { continuation in
                pending = (date, continuation)
            }
            target = date
        }
        func resumeSchedule() {
            guard let pending else { return }
            self.pending = nil
            pending.continuation.resume()
        }
    }
    final class Notifications: AlarmNotificationCenterClient {
        var removed: [String] = []
        var retainedPending: [UNNotificationRequest] = []
        var retainedDelivered: [String] = []
        var deliveredReadbackAvailable = true
        func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}
        func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
        func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { false }
        func authorizationStatus() async -> UNAuthorizationStatus { .denied }
        func pendingRequests() async -> [UNNotificationRequest] { retainedPending }
        func deliveredIdentifiers() async -> [String]? { deliveredReadbackAvailable ? retainedDelivered : nil }
        func add(_ request: UNNotificationRequest) async throws { XCTFail("Wake must use system alarms") }
        func removePendingRequests(withIdentifiers identifiers: [String]) { removed += identifiers }
        func removeDeliveredNotifications(withIdentifiers identifiers: [String]) { removed += identifiers }
    }
    func testResetChecksSupplyPendingDeliveredAndNativeAlarmReadback() async {
        let native = Native(), notifications = Notifications()
        let alarm = service(native, notifications, now: Date())
        alarm.prepareAlarmsForDataReset()
        XCTAssertTrue(notifications.removed.contains(SupplyReminderService.requestID))
        let clean = await alarm.verifyDataResetAlarmCancellation()
        XCTAssertTrue(clean)
        notifications.retainedDelivered = [SupplyReminderService.requestID]
        let delivered = await alarm.verifyDataResetAlarmCancellation()
        XCTAssertFalse(delivered)
        notifications.retainedDelivered = []
        notifications.retainedPending = [UNNotificationRequest(identifier: SupplyReminderService.requestID,
            content: UNMutableNotificationContent(), trigger: nil)]
        let pending = await alarm.verifyDataResetAlarmCancellation()
        XCTAssertFalse(pending)
        notifications.retainedPending = []
        native.target = Date().addingTimeInterval(60)
        let nativeRemaining = await alarm.verifyDataResetAlarmCancellation()
        XCTAssertFalse(nativeRemaining)
        native.target = nil
        native.failsCancel = true
        alarm.prepareAlarmsForDataReset()
        let failedCancellation = await alarm.verifyDataResetAlarmCancellation()
        XCTAssertFalse(failedCancellation)
    }

    private var domains: [String] = []
    func testSkipCancellationWarningExplicitlySaysNotTaken() async throws {
        let settings = UserSettingsManager.shared
        let previousPrep = settings.prepTimeMinutes
        settings.prepTimeMinutes = 18 * 60
        defer { settings.prepTimeMinutes = previousPrep }
        struct Clock: DateProviding { let date: Date; func now() -> Date { date } }
        let native = Native(), first = Date(timeIntervalSince1970: 1_800_000_000)
        let now = first.addingTimeInterval(170 * 60), storage = EventStorage.inMemory()
        let alarm = service(native, now: now)
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(), clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let core = DoseTapCore(); core.setSessionRepository(repo)
        let coordinator = DoseActionCoordinator(core: core, alarmService: alarm, dateProvider: Clock(date: now), sessionRepo: repo)
        _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(900), dose1Time: first)
        native.failsCancel = true
        let result = await coordinator.skipDose()
        guard case .attentionRequired(let message) = result else { return XCTFail("Expected saved skip with alarm warning") }
        XCTAssertTrue(repo.dose2Skipped)
        XCTAssertNil(repo.dose2Time)
        XCTAssertTrue(message.contains("skipped (not taken)"))
        XCTAssertEqual(DoseActionResultPresentation(result: result).feedback?.title, "Record saved; alarm needs attention")
    }
    func testUnavailableDeliveredReadbackCannotClaimCancellation() async {
        let notifications = Notifications(), now = Date()
        notifications.deliveredReadbackAvailable = false
        let alarm = service(Native(), notifications, now: now)
        let result = await alarm.completeDose2Reminders(sessionId: "night", activeSessionId: { "night" })
        XCTAssertNotNil(result.warning)
    }
    func testMorningCancellationFailurePreservesSavedDoseAndQuestionnaire() async throws {
        let native = Native(), first = Date(timeIntervalSince1970: 1_800_000_000)
        let now = first.addingTimeInterval(170 * 60)
        let alarm = service(native, now: now)
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(), clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let id = try XCTUnwrap(repo.activeSessionId), date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, loadRememberedSettings: false)
        model.loggedDose1Time = first; model.loggedDose2Time = nil
        model.dose2Reconciliation = .taken; model.reconcileDose2Time = now
        _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(900), dose1Time: first)
        native.failsCancel = true
        let saved = await model.submit(using: repo, alarmService: alarm)
        XCTAssertTrue(saved)
        XCTAssertNotNil(model.reminderCancellationWarning)
        XCTAssertNotNil(repo.fetchMorningCheckIn(for: date))
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date).filter { $0.eventType == "dose2" }.map(\.timestamp), [now])
    }
    func testMorningDoseCommitCancelsBeforeQuestionnaireFailureAndRetryDoesNotRepeatDose() async throws {
        let native = Native(), notifications = Notifications()
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let now = first.addingTimeInterval(170 * 60)
        let alarm = service(native, notifications, now: now)
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let id = try XCTUnwrap(repo.activeSessionId), date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, loadRememberedSettings: false)
        model.loggedDose1Time = first; model.loggedDose2Time = nil
        model.dose2Reconciliation = .taken; model.reconcileDose2Time = now
        _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(15 * 60), dose1Time: first)
        XCTAssertEqual(sqlite3_exec(storage.db, "CREATE TEMP TRIGGER reject_morning BEFORE INSERT ON checkin_submissions BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END", nil, nil, nil), SQLITE_OK)
        let failed = await model.submit(using: repo, alarmService: alarm)
        XCTAssertFalse(failed)
        XCTAssertEqual(repo.dose2Time, now)
        XCTAssertNil(native.target)
        XCTAssertNil(model.reminderCancellationWarning)
        XCTAssertNotNil(model.submissionErrorMessage)
        XCTAssertTrue(model.hasCommittedDoseReconciliation)
        XCTAssertEqual(sqlite3_exec(storage.db, "DROP TRIGGER reject_morning", nil, nil, nil), SQLITE_OK)
        model.reconcileDose2Time = now.addingTimeInterval(600)
        let saved = await model.submit(using: repo, alarmService: alarm)
        XCTAssertTrue(saved)
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date).filter { $0.eventType == "dose2" }.map(\.timestamp), [now])
    }
    func testCompletedDoseCancelsOnlyOwnedRolesAndStopsRinging() async {
        let native = Native(), notifications = Notifications(), now = Date()
        let alarm = service(native, notifications, now: now)
        _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(100), dose1Time: now)
        notifications.removed = []
        alarm.startRinging()
        let result = await alarm.completeDose2Reminders(sessionId: "night", activeSessionId: { "night" })
        XCTAssertEqual(result, .cancelled)
        XCTAssertNil(native.target)
        XCTAssertFalse(alarm.isAlarmRinging)
        XCTAssertEqual(Set(notifications.removed), Set(AlarmService.wakeNotificationIdentifiers + AlarmService.reminderNotificationIdentifiers))
    }

    func testHistoricalCompletionCannotCancelCurrentAlarm() async {
        let native = Native(), notifications = Notifications(), now = Date()
        let alarm = service(native, notifications, now: now)
        _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(100), dose1Time: now)
        notifications.removed = []
        let result = await alarm.completeDose2Reminders(sessionId: "old", activeSessionId: { "current" })
        XCTAssertEqual(result, .notApplicable)
        XCTAssertNotNil(native.target)
        XCTAssertTrue(notifications.removed.isEmpty)
    }

    func testCompletionReportsFailedOrIgnoredSystemCancellation() async {
        for ignore in [false, true] {
            let native = Native(), now = Date()
            let alarm = service(native, now: now)
            _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(100), dose1Time: now)
            native.failsCancel = !ignore; native.ignoresCancel = ignore
            let result = await alarm.completeDose2Reminders(sessionId: "night", activeSessionId: { "night" })
            XCTAssertNotNil(result.warning)
            XCTAssertNotNil(native.target)
        }
    }

    func testCompletionDoesNotClaimRemainingNotificationsWereRemoved() async {
        for delivered in [false, true] {
            let native = Native(), notifications = Notifications(), now = Date()
            let alarm = service(native, notifications, now: now)
            let id = AlarmService.reminderNotificationIdentifiers[0]
            if delivered { notifications.retainedDelivered = [id] }
            else { notifications.retainedPending = [UNNotificationRequest(identifier: id, content: UNMutableNotificationContent(), trigger: nil)] }
            let result = await alarm.completeDose2Reminders(sessionId: "night", activeSessionId: { "night" })
            XCTAssertNotNil(result.warning)
        }
    }
    override func tearDown() async throws {
        for domain in domains { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }
    private func service(_ native: any SystemDoseAlarmScheduling, _ notifications: Notifications? = nil, now: Date) -> AlarmService {
        let domain = "SystemDoseAlarmTests.\(UUID())"; domains.append(domain)
        return AlarmService(notificationClient: notifications ?? Notifications(), defaults: UserDefaults(suiteName: domain)!,
            nowProvider: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! },
            configurationProvider: { AlarmConfiguration(notificationsEnabled: true, windowOpenAlert: true,
                fifteenMinWarning: true, fiveMinWarning: true, soundEnabled: false, criticalAlertsEnabled: false,
                snoozeDurationMinutes: 10, maxSnoozes: 3) }, systemWakeAlarm: native)
    }
    private struct EditClock: DateProviding {
        let instant: Date
        func now() -> Date { instant }
    }

    func testEditingDose1KeepsTonightIntervalAndReschedulesFromCorrectedTime() async throws {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-02T02:00:00Z"))
        let now = first.addingTimeInterval(3600)
        let native = Native(), alarm = service(native, now: now)
        let repo = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let usual = UserSettingsManager.shared.targetIntervalMinutes
        let selected = usual == 225 ? 165 : 225
        let metadata = #"{"reminder_interval_minutes":\#(selected),"dose2_reminder_enabled":true}"#
        XCTAssertTrue(repo.setDose1Time(first, metadata: metadata).isCommitted)
        let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
        let edited = first.addingTimeInterval(600)
        let plan = NightDoseEditPlan(dose1: .taken(at: edited, approximate: false, amountMg: nil),
                                     dose2: .unrecorded, reason: "Corrected first time")
        let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarm,
            dateProvider: EditClock(instant: now), sessionRepo: repo)
        _ = await coordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight", source: "test")
        repo.reload()
        XCTAssertEqual(repo.dose1Time, edited)
        XCTAssertEqual(repo.activeDoseTargetMinutes, selected)
        XCTAssertEqual(native.target, edited.addingTimeInterval(Double(selected) * 60))
        XCTAssertEqual(UserSettingsManager.shared.targetIntervalMinutes, usual)
    }

    func testUnknownDose1EditCancelsAlarmsAndCannotRecreateFromPlaceholder() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-02T00:15:00Z"))
        let first = now.addingTimeInterval(-3600)
        let native = Native(), alarm = service(native, now: now)
        let repo = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
        let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarm,
            dateProvider: EditClock(instant: now), sessionRepo: repo)
        _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(3600), dose1Time: first)
        XCTAssertNotNil(native.target)
        var newSchedules = 0
        native.onSchedule = { newSchedules += 1 }
        let plan = NightDoseEditPlan(dose1: .takenUnknownTime(amountMg: nil),
                                     dose2: .unrecorded, reason: "Cannot remember time")
        _ = await coordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight", source: "test")
        let saved = try repo.historySnapshot(sessionDate: review.sessionDate)
        XCTAssertEqual(saved.events.first(where: { $0.eventType == "dose1" })?.timePrecision, "unknown")
        XCTAssertNil(native.target)
        repo.reload()
        let placeholder = try XCTUnwrap(repo.dose1Time)
        native.target = now.addingTimeInterval(900) // Simulate an old system alarm after restart.
        _ = await alarm.reconcileSession(repo, reason: .manualRetry)
        XCTAssertNil(native.target)
        guard case .blocked = await coordinator.retryDose1Alarm(
            sessionId: review.sessionId, dose1: placeholder, targetMinutes: 225
        ) else { return XCTFail("Retry must not schedule from an unknown time") }
        _ = await coordinator.reconcileActiveSessionRemindersAfterUndo(sessionId: review.sessionId)
        XCTAssertEqual(newSchedules, 0)
        XCTAssertNil(native.target)
    }

    func testLedgerReadFailureDoesNotCancelOrRescheduleAnAcknowledgedAlarm() async throws {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T22:00:00Z"))
        let now = first.addingTimeInterval(600), target = first.addingTimeInterval(165 * 60)
        let native = Native(), notifications = Notifications(), db = EventStorage.inMemory()
        let alarm = service(native, notifications, now: now)
        let repo = SessionRepository(storage: db, notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        _ = await alarm.scheduleDose2Alarm(at: target, dose1Time: first)
        XCTAssertEqual(native.target, target)
        let before = notifications.removed
        native.onSchedule = { XCTFail("Do not replace the last verified alarm") }
        XCTAssertEqual(sqlite3_exec(db.db, "ALTER TABLE dose_events RENAME TO unavailable", nil, nil, nil), SQLITE_OK)
        for reload in [false, true] {
            if reload { repo.reload() }
            let report = await alarm.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
            XCTAssertNotNil(report.wakeResult.failure)
            XCTAssertEqual(native.target, target)
            XCTAssertEqual(alarm.targetWakeTime, target)
            XCTAssertEqual(notifications.removed, before)
            XCTAssertNil(db.loadCurrentSessionState().sessionEnd)
            let watch = WatchSnapshotBuilder(sessionRepository: repo, alarmService: alarm, nowProvider: { now })
                .build(publisherId: UUID(), revision: 1)
            XCTAssertTrue(watch.isSessionBlockedByPriorReview)
            XCTAssertNil(watch.scheduledAlarmTime)
            XCTAssertNil(watch.dose1Time)
        }
    }

    func testRetryStopsWhenDose1PrecisionChangesAtTheSameStoredTimestamp() async throws {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T22:00:00Z"))
        let now = first.addingTimeInterval(135 * 60)
        let native = Native(), alarm = service(native, now: now)
        let repo = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
        let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarm,
            dateProvider: EditClock(instant: now), sessionRepo: repo)
        native.onSchedule = {
            let plan = NightDoseEditPlan(dose1: .takenUnknownTime(amountMg: nil),
                                         dose2: .unrecorded, reason: "Cannot remember time")
            XCTAssertTrue(repo.saveNightDoseEditPlan(plan, review: review, surface: "tonight", source: "test").isCommitted)
        }
        let result = await coordinator.retryDose1Alarm(sessionId: review.sessionId, dose1: first, targetMinutes: 225)
        XCTAssertEqual(repo.dose1Time, first)
        XCTAssertNil(repo.dose1TimeForReminders)
        XCTAssertNil(native.target)
        guard case .blocked = result else { return XCTFail("An in-flight retry must stop after a change to unknown time") }
    }

    func testSystemAlarmSchedulesDespiteSeparateNotificationDenialAndKeepsAbsoluteTarget() async {
        let native = Native(), notifications = Notifications(), now = Date()
        let alarm = service(native, notifications, now: now)
        let target = now.addingTimeInterval(165 * 60)
        let result = await alarm.scheduleDose2Alarm(at: target, dose1Time: now)
        XCTAssertNil(result.failure)
        XCTAssertTrue(alarm.alarmScheduled)
        XCTAssertEqual(native.target, target)
        XCTAssertFalse(notifications.removed.contains(SupplyReminderService.requestID))
        XCTAssertTrue(Set(notifications.removed).isSubset(of: Set(AlarmService.wakeNotificationIdentifiers)))
        alarm.cancelWakeAlarms()
        XCTAssertNil(native.target)
    }
    func testDeniedAndMissingSystemAlarmNeverClaimSuccess() async {
        let native = Native(), now = Date()
        let alarm = service(native, now: now)
        native.denied = true
        let denied = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(100), dose1Time: now)
        XCTAssertEqual(denied.failure?.code, .systemAlarm)
        XCTAssertFalse(alarm.alarmScheduled)
        native.denied = false; native.drops = true
        let dropped = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(100), dose1Time: now)
        XCTAssertNotNil(dropped.failure)
        XCTAssertFalse(alarm.alarmScheduled)
    }
    func testFailedReplacementRestoresPreviousTargetAndCancellationWinsRace() async {
        let native = Native(), now = Date()
        let alarm = service(native, now: now)
        let old = now.addingTimeInterval(100)
        _ = await alarm.scheduleDose2Alarm(at: old, dose1Time: now)
        native.failNext = true
        let failed = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(200), dose1Time: now)
        XCTAssertTrue(failed.failure?.previousScheduleRestored == true)
        XCTAssertEqual(alarm.targetWakeTime, old)
        XCTAssertEqual(native.target, old)
        native.onSchedule = { alarm.cancelWakeAlarms() }
        let cancelled = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(300), dose1Time: now)
        XCTAssertEqual(cancelled.failure?.code, .cancelled)
        XCTAssertNil(native.target)
        XCTAssertFalse(alarm.alarmScheduled)
    }
    func testCancellationFailureRemainsVisibleAfterSessionStateReset() async {
        let native = Native(), now = Date()
        let alarm = service(native, now: now)
        _ = await alarm.scheduleDose2Alarm(at: now.addingTimeInterval(100), dose1Time: now)
        native.failsCancel = true
        alarm.cancelAllAlarms()
        alarm.clearDose2AlarmState()
        XCTAssertNotNil(native.target)
        XCTAssertNotNil(alarm.lastSchedulingError)
        XCTAssertTrue(alarm.lockScreenAlarmStatus.contains("Could not cancel"))
        native.failsCancel = false
        alarm.cancelAllAlarms()
        XCTAssertNil(native.target)
        XCTAssertNil(alarm.lastSystemAlarmCancellationError)
    }
    func testOverlappingWakeSchedulesFailClosedWithoutCancellingVerifiedWinner() async {
        let native = SuspendingNative(), now = Date()
        let alarm = service(native, now: now)
        let firstTarget = now.addingTimeInterval(100)
        let secondTarget = now.addingTimeInterval(200)
        let first = Task { @MainActor in
            await alarm.scheduleDose2Alarm(at: firstTarget, dose1Time: now)
        }
        while native.scheduleCalls == 0 { await Task.yield() }

        let overlapping = await alarm.scheduleDose2Alarm(at: secondTarget, dose1Time: now)
        XCTAssertEqual(overlapping.failure?.code, .cancelled)
        XCTAssertEqual(native.scheduleCalls, 1)

        native.resumeSchedule()
        let verified = await first.value
        XCTAssertNil(verified.failure)
        XCTAssertEqual(native.target, firstTarget)
        XCTAssertTrue(alarm.alarmScheduled)
        XCTAssertEqual(alarm.targetWakeTime, firstTarget)
    }
}
