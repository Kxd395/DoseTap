import XCTest
import AlarmKit
import SwiftUI
import UIKit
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
        var wholeSecondReadback = false
        var failNext = false
        var failsCancel = false
        var ignoresCancel = false
        var invalidAlarmPresent = false
        var cancellationAttempts = 0
        var onSchedule: (() -> Void)?
        var authorizationDescription: String { "Test authorization" }
        func requestAuthorization() async throws { if denied { throw SystemDoseAlarmError.permission } }
        func containsAlarm() throws -> Bool { target != nil || invalidAlarmPresent }
        func deadline(includingAlerting: Bool) throws -> Date? {
            guard wholeSecondReadback, let target else { return target }
            return Date(timeIntervalSince1970: target.timeIntervalSince1970.rounded(.down))
        }
        func cancel() throws {
            cancellationAttempts += 1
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
        func deadline(includingAlerting: Bool) throws -> Date? { target }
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
        var authorized = false
        var removed: [String] = []
        var retainedPending: [UNNotificationRequest] = []
        var retainedDelivered: [String] = []
        var deliveredReadbackAvailable = true
        func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}
        func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
        func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { false }
        func authorizationStatus() async -> UNAuthorizationStatus { authorized ? .authorized : .denied }
        func pendingRequests() async -> [UNNotificationRequest] { retainedPending }
        func deliveredIdentifiers() async -> [String]? { deliveredReadbackAvailable ? retainedDelivered : nil }
        func add(_ request: UNNotificationRequest) async throws {
            guard authorized else { return XCTFail("Unexpected notification write") }
            retainedPending.removeAll { $0.identifier == request.identifier }
            retainedPending.append(request)
        }
        func removePendingRequests(withIdentifiers identifiers: [String]) {
            removed += identifiers
            if authorized { retainedPending.removeAll { identifiers.contains($0.identifier) } }
        }
        func removeDeliveredNotifications(withIdentifiers identifiers: [String]) { removed += identifiers }
    }
    func testReadbackAllowsSerializationWithoutAcceptingAnotherDeadline() {
        let whole = Date(timeIntervalSince1970: 1_800_000_000)
        let request = whole.addingTimeInterval(0.875)
        XCTAssertTrue(SystemAlarmDeadline.matches(whole, request))
        XCTAssertTrue(SystemAlarmDeadline.matches(whole.addingTimeInterval(1), request))
        let early = whole.addingTimeInterval(0.25)
        XCTAssertTrue(SystemAlarmDeadline.matches(whole.addingTimeInterval(1), early))
        XCTAssertTrue(SystemAlarmDeadline.matches(whole, early))
        XCTAssertFalse(SystemAlarmDeadline.matches(whole.addingTimeInterval(0.99), early))
        XCTAssertFalse(SystemAlarmDeadline.matches(whole.addingTimeInterval(1.01), early))
        XCTAssertFalse(SystemAlarmDeadline.matches(whole.addingTimeInterval(2), early))
        XCTAssertTrue(SystemAlarmDeadline.matches(request.addingTimeInterval(0.0005), request))
        XCTAssertFalse(SystemAlarmDeadline.matches(nil, request))
        XCTAssertFalse(SystemAlarmDeadline.matches(request.addingTimeInterval(0.3), request))
        XCTAssertFalse(SystemAlarmDeadline.matches(whole.addingTimeInterval(1), whole))
        XCTAssertFalse(SystemAlarmDeadline.matches(whole.addingTimeInterval(-1), request))
        XCTAssertFalse(SystemAlarmDeadline.matches(whole.addingTimeInterval(10), request))
    }

    func testOnlyScheduledFixedAlarmsVerifyAFutureWake() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Requires AlarmKit") }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SystemAlarmDeadline.fixed(.fixed(date), state: .scheduled), date)
        XCTAssertNil(SystemAlarmDeadline.fixed(nil, state: .scheduled))
        for state in [Alarm.State.paused, .countdown, .alerting] {
            XCTAssertNil(SystemAlarmDeadline.fixed(.fixed(date), state: state))
        }
        XCTAssertEqual(SystemAlarmDeadline.fixed(.fixed(date), state: .alerting, includingAlerting: true), date)
        XCTAssertNil(SystemAlarmDeadline.fixed(.fixed(date), state: .paused, includingAlerting: true))
    }

    func testUnverifiedTestAlarmIsCancelledAndResidualAlarmIsReported() async throws {
        let native = Native(), now = Date()
        let expected = now.addingTimeInterval(60)
        XCTAssertThrowsError(try native.verifyScheduled(at: expected))
        XCTAssertEqual(native.cancellationAttempts, 1, "Missing readback must not skip a cancellation attempt")
        native.target = expected.addingTimeInterval(10)
        XCTAssertThrowsError(try native.verifyScheduled(at: expected))
        XCTAssertNil(native.target)
        native.target = expected.addingTimeInterval(10)
        native.ignoresCancel = true
        XCTAssertThrowsError(try native.verifyScheduled(at: expected)) { error in
            XCTAssertEqual(error as? SystemDoseAlarmError, .cleanup)
        }
        native.target = nil
        native.invalidAlarmPresent = true
        let alarm = service(native, now: now)
        let result = await alarm.completeDose2Reminders(sessionId: "night", activeSessionId: { "night" })
        XCTAssertEqual(result, .unverified, "An invalid alarm with the owned ID is still present")
    }

    func testWholeSecondSystemReadbackKeepsOriginalAbsoluteDeadline() async {
        let native = Native()
        native.wholeSecondReadback = true
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) + 0.875)
        let alarm = service(native, Notifications(), now: now)
        let requested = now.addingTimeInterval(180 * 60)
        guard case .scheduled = await alarm.scheduleDose2Alarm(at: requested, dose1Time: now) else {
            return XCTFail("Expected whole-second system readback to verify")
        }
        XCTAssertTrue(alarm.alarmScheduled)
        XCTAssertEqual(alarm.targetWakeTime, requested)
        XCTAssertEqual(native.target, requested)
    }

    func testProductionDeletionPathCancelsTheSystemWakeAndClearsThePhoneTarget() async throws {
        let native = Native(), notifications = Notifications()
        let now = Date()
        let alarm = service(native, notifications, now: now)
        let repo = SessionRepository(storage: .inMemory(),
            notificationScheduler: SystemNotificationScheduler(alarmService: alarm), clock: { now })
        XCTAssertTrue(repo.setDose1Time(now).isCommitted)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let target = now.addingTimeInterval(180 * 60)
        guard case .scheduled = await alarm.scheduleDose2Alarm(at: target, dose1Time: now) else {
            return XCTFail("System alarm not armed")
        }
        XCTAssertEqual(native.target, target)
        notifications.removed.removeAll()
        XCTAssertTrue(repo.deleteSession(sessionDate: date))
        XCTAssertNil(native.target)
        XCTAssertNil(alarm.targetWakeTime)
        XCTAssertFalse(alarm.alarmScheduled)
        XCTAssertTrue(Set(SessionRepository.sessionNotificationIdentifiers).isSubset(of: Set(notifications.removed)))
        // A stale in-process projection on foreground cannot start ringing after deletion.
        alarm.targetWakeTime = target
        alarm.alarmScheduled = true
        alarm.checkForDueAlarm(now: target, repository: repo)
        XCTAssertFalse(alarm.isAlarmRinging)
        XCTAssertNil(alarm.targetWakeTime)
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
    private var originalSchedule: (prep: Int, wake: Int, cutoff: Int)!

    override func setUp() async throws {
        // The automated travel and alarm fixtures use fixed nights. A previous
        // UI test's preparation time must not roll one over during a reload.
        let settings = UserSettingsManager.shared
        originalSchedule = (settings.prepTimeMinutes, settings.wakeTimeMinutes, settings.missedCheckInCutoffHours)
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        settings.missedCheckInCutoffHours = 4
    }

    func testSkipCancellationWarningExplicitlySaysNotTaken() async throws {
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

    private func restoredNight(storage: EventStorage? = nil, choice: String? = nil,
                               now: Date, elapsed: TimeInterval = 151 * 60) -> SessionRepository {
        let repo = SessionRepository(storage: storage ?? .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let metadata = choice ?? #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":180}"#
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-elapsed), metadata: metadata,
                                       reviewedAlarmChoice: true).isCommitted)
        return repo
    }

    private func restoreAlarms(_ native: Native?, _ notifications: Notifications, now: Date,
                               notificationsEnabled: Bool = true) -> () -> AlarmService {
        let domain = "SystemDoseAlarmTests.\(UUID())"
        domains.append(domain)
        let defaults = UserDefaults(suiteName: domain)!
        return {
            AlarmService(notificationClient: notifications, defaults: defaults,
                nowProvider: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! },
                configurationProvider: { AlarmConfiguration(notificationsEnabled: notificationsEnabled, windowOpenAlert: true,
                    fifteenMinWarning: true, fiveMinWarning: true, soundEnabled: false, criticalAlertsEnabled: false,
                    snoozeDurationMinutes: 10, maxSnoozes: 3) }, systemWakeAlarm: native)
        }
    }

    func testSnoozedOutcomeUndoChecksSystemWakeAndCancellationBeforeClaimingRestoration() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        enum Scenario: CaseIterable { case verified, notificationsOff, stopped, failedCancellation, replaced }
        for scenario in Scenario.allCases {
            let native = Native(), notifications = Notifications()
            notifications.authorized = scenario != .notificationsOff
            let make = restoreAlarms(native, notifications, now: now, notificationsEnabled: notifications.authorized)
            let alarm = make()
            let repo = restoredNight(now: now)
            let undo = UndoStateManager()
            let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarm,
                dateProvider: EditClock(instant: now), undoState: undo, sessionRepo: repo)
            AppContainer.setupUndoCallbacks(for: coordinator)
            _ = await alarm.reconcileSession(repo, reason: .test)
            XCTAssertTrue(alarm.alarmScheduled)
            if scenario == .notificationsOff {
                XCTAssertFalse(alarm.reminderScheduled)
                XCTAssertTrue(notifications.retainedPending.isEmpty)
                XCTAssertNil(alarm.lastSchedulingError)
            }
            guard case .success = await coordinator.snooze() else { return XCTFail("Expected snooze") }
            let expected = try XCTUnwrap(native.target)
            let first = try XCTUnwrap(repo.dose1Time)
            if scenario == .stopped { native.target = nil }
            native.failsCancel = scenario == .failedCancellation
            _ = await coordinator.skipDose()
            if scenario == .notificationsOff { XCTAssertNil(native.target) }
            if native.failsCancel { XCTAssertNotNil(coordinator.completionCleanupNotice) }
            if scenario == .replaced {
                native.onSchedule = {
                    native.onSchedule = nil
                    XCTAssertTrue(repo.reconcileDose1(sessionDate: repo.currentSessionKey, takenAt: first, amountMg: nil).isCommitted)
                }
            }
            _ = await undo.performUndoResult()
            XCTAssertFalse(repo.dose2Skipped)
            if scenario == .verified || scenario == .notificationsOff {
                XCTAssertEqual(native.target, expected)
                XCTAssertTrue(alarm.alarmScheduled)
                XCTAssertNil(undo.failureBannerMessage)
            } else {
                XCTAssertNotNil(undo.failureBannerMessage)
                XCTAssertFalse(alarm.alarmScheduled)
                if scenario == .failedCancellation {
                    XCTAssertEqual(native.target, expected)
                    XCTAssertNotNil(alarm.lastSchedulingError)
                    native.failsCancel = false
                } else {
                    XCTAssertNil(native.target)
                }
            }
            let fresh = make()
            _ = await fresh.reconcileSession(repo, reason: .appActive)
            if scenario == .stopped || scenario == .replaced {
                XCTAssertNil(native.target)
            } else {
                XCTAssertEqual(native.target, expected)
                XCTAssertEqual(fresh.snoozeCount, 1)
            }
        }
    }

    func testNotificationSwitchOffRemovesLegacyRequestsWithoutTouchingSystemWake() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let native = Native(), notifications = SuspendingNotifications()
        var enabled = true
        let domain = "SystemDoseAlarmTests.\(UUID())"
        domains.append(domain)
        let alarm = AlarmService(notificationClient: notifications, defaults: UserDefaults(suiteName: domain)!,
            nowProvider: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! },
            configurationProvider: { AlarmConfiguration(notificationsEnabled: enabled, windowOpenAlert: true,
                fifteenMinWarning: true, fiveMinWarning: true, soundEnabled: false, criticalAlertsEnabled: false,
                snoozeDurationMinutes: 10, maxSnoozes: 3) }, systemWakeAlarm: native)
        let target = now.addingTimeInterval(180 * 60)
        _ = await alarm.scheduleDose2Alarm(at: target, dose1Time: now)
        _ = await alarm.scheduleDose2Reminders(dose1Time: now)
        XCTAssertTrue(alarm.alarmScheduled && alarm.reminderScheduled)
        notifications.retainedPending.append(UNNotificationRequest(identifier: AlarmService.NotificationID.dose2Alarm,
            content: UNMutableNotificationContent(), trigger: nil))
        notifications.retainedDelivered = [AlarmService.NotificationID.windowWarning5, SupplyReminderService.requestID]
        enabled = false
        native.denied = true
        let result = await alarm.disableDoseNotifications()
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(notifications.retainedPending.isEmpty)
        XCTAssertEqual(notifications.retainedDelivered, [SupplyReminderService.requestID])
        XCTAssertEqual(native.cancellationAttempts, 0)
        XCTAssertEqual(native.target, target)
        XCTAssertTrue(alarm.alarmScheduled)
        XCTAssertFalse(alarm.reminderScheduled)
    }

    func testSiriWakeWarningSurvivesDismissalAndRetriesOnlyCancellation() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z")).addingTimeInterval(0.123456)
        let repo = restoredNight(now: now), logger = EventLogger(sessionRepo: repo, clock: { now })
        let native = Native(), notifications = Notifications()
        let alarms = restoreAlarms(native, notifications, now: now)()
        let doses = repo.fetchDoseEventsForActiveSession()
        native.target = now.addingTimeInterval(600)
        native.failsCancel = true
        native.onSchedule = { XCTFail("Final wake must never schedule a wake") }
        let saved = try await LogSleepEventIntent.record(.wakeFinal, in: repo, logger: logger,
            finalWakeCommitted: { id, wake in
                let result = await alarms.completeFinalWake(in: repo, sessionId: id, wakeTime: wake, fromWakeLog: true)
                XCTAssertEqual(result, .unverified)
            }) {}
        XCTAssertTrue(saved)
        XCTAssertNotNil(repo.sleepEventSaveError)
        logger.discardFailedEvent()
        XCTAssertNil(repo.sleepEventSaveError)
        let notice = try XCTUnwrap(alarms.finalWakeCancellationNotice)
        repo.reload() // SQLite stores the wake at millisecond precision.
        XCTAssertEqual(alarms.finalWakeCancellationNotice, notice)
        XCTAssertFalse(alarms.finalWakeCancellationVerified(in: repo))
        let failed = await alarms.retryFinalWakeCancellation(notice, in: repo)
        XCTAssertEqual(failed, .unverified)
        XCTAssertNotNil(native.target)
        native.failsCancel = false
        notifications.retainedDelivered = [AlarmService.reminderNotificationIdentifiers[0]]
        let residual = await alarms.retryFinalWakeCancellation(try XCTUnwrap(alarms.finalWakeCancellationNotice), in: repo)
        XCTAssertEqual(residual, .unverified)
        XCTAssertNil(native.target)
        notifications.retainedDelivered = ["unrelated"]
        let retry = try XCTUnwrap(alarms.finalWakeCancellationNotice)
        let verified = await alarms.retryFinalWakeCancellation(retry, in: repo)
        XCTAssertEqual(verified, .cancelled)
        XCTAssertTrue(alarms.finalWakeCancellationVerified(in: repo))
        XCTAssertNil(alarms.finalWakeCancellationNotice)
        XCTAssertNil(alarms.lastSchedulingError)
        XCTAssertNil(alarms.lastSystemAlarmCancellationError)
        XCTAssertFalse(notifications.removed.contains("unrelated"))
        XCTAssertEqual(repo.fetchDoseEventsForActiveSession(), doses)
        XCTAssertEqual(repo.fetchTonightSleepEvents().filter { $0.eventType == "wake_final" }.count, 1)
        XCTAssertFalse(repo.dose2Skipped)
        XCTAssertNil(repo.dose2Time)
    }

    func testFinalWakeRetryRejectsUnreadableWakeAndClearedOrReplacedNight() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        for reset in ["delete", "events", "night", "restore", "all"] {
            let native = Native(), repo = restoredNight(now: now)
            let alarms = restoreAlarms(native, Notifications(), now: now)()
            native.target = now.addingTimeInterval(600)
            native.ignoresCancel = true
            XCTAssertTrue(repo.setWakeFinalTime(now))
            _ = await alarms.completeFinalWake(in: repo, sessionId: repo.activeSessionId, wakeTime: now, fromWakeLog: true)
            let notice = try XCTUnwrap(alarms.finalWakeCancellationNotice)
            native.ignoresCancel = false
            XCTAssertEqual(sqlite3_exec(repo.storage.db, "ALTER TABLE sleep_events RENAME TO unavailable", nil, nil, nil), SQLITE_OK)
            let blocked = await alarms.retryFinalWakeCancellation(notice, in: repo)
            XCTAssertEqual(blocked, .unverified)
            XCTAssertEqual(native.cancellationAttempts, 1)
            XCTAssertEqual(sqlite3_exec(repo.storage.db, "ALTER TABLE unavailable RENAME TO sleep_events", nil, nil, nil), SQLITE_OK)
            let pending = try XCTUnwrap(alarms.finalWakeCancellationNotice)
            switch reset {
            case "delete": XCTAssertTrue(repo.deleteSleepEvent(id: try XCTUnwrap(repo.fetchTonightSleepEvents().first?.id)))
            case "events": XCTAssertTrue(repo.clearTonightsEvents())
            case "night": repo.clearTonight()
            case "restore": alarms.prepareAfterRestore(repo)
            default: XCTAssertTrue(repo.clearAllData())
            }
            XCTAssertNil(alarms.finalWakeCancellationNotice, reset)
            XCTAssertNil(repo.sleepEventSaveError, reset)
            let stale = await alarms.retryFinalWakeCancellation(pending, in: repo)
            XCTAssertEqual(stale, .notApplicable, reset)
            XCTAssertNotNil(native.target, reset)
            XCTAssertEqual(native.cancellationAttempts, 1, reset)
        }
    }

    func testFinalWakeVerifiesCurrentSessionAndRetriesFailedCleanupAfterRestore() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let native = Native(), notifications = Notifications()
        notifications.authorized = true
        let make = restoreAlarms(native, notifications, now: now)
        let alarms = make(), repo = restoredNight(now: now)
        let id = try XCTUnwrap(repo.activeSessionId)
        _ = await alarms.reconcileSession(repo, reason: .test)
        XCTAssertNotNil(native.target)
        let events = repo.fetchDoseEventsForActiveSession()
        sqlite3_commit_hook(repo.storage.db, { _ in 1 }, nil)
        XCTAssertFalse(repo.setWakeFinalTime(now))
        sqlite3_commit_hook(repo.storage.db, nil, nil)
        let rejected = await alarms.completeFinalWake(in: repo, sessionId: id, wakeTime: now)
        XCTAssertEqual(rejected, .notApplicable)
        XCTAssertNotNil(native.target)
        XCTAssertTrue(repo.setWakeFinalTime(now))
        for (session, time) in [("previous", now), (id, now.addingTimeInterval(-1))] {
            let stale = await alarms.completeFinalWake(in: repo, sessionId: session, wakeTime: time)
            XCTAssertEqual(stale, .notApplicable)
            XCTAssertNotNil(native.target)
        }
        native.ignoresCancel = true
        let failed = await alarms.completeFinalWake(in: repo, sessionId: id, wakeTime: now)
        XCTAssertEqual(failed, .unverified)
        XCTAssertNotNil(alarms.lastSchedulingError)
        let priorNotice = try XCTUnwrap(alarms.finalWakeCancellationNotice)
        XCTAssertNotNil(native.target)
        XCTAssertTrue(notifications.retainedPending.isEmpty)
        alarms.prepareAfterRestore(repo)
        XCTAssertNil(alarms.finalWakeCancellationNotice)
        _ = await alarms.reconcileSession(repo, reason: .appActive)
        XCTAssertNotNil(alarms.finalWakeCancellationNotice)
        let staleRetry = await alarms.retryFinalWakeCancellation(priorNotice, in: repo)
        XCTAssertEqual(staleRetry, .notApplicable)
        native.ignoresCancel = false
        _ = await alarms.reconcileSession(repo, reason: .appActive)
        XCTAssertNil(alarms.finalWakeCancellationNotice)
        XCTAssertTrue(alarms.restoreCancellationVerified)
        XCTAssertFalse(alarms.restorePending)
        let restarted = make()
        _ = await restarted.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
        XCTAssertNil(native.target)
        XCTAssertTrue(notifications.retainedPending.isEmpty)
        XCTAssertEqual(repo.fetchDoseEventsForActiveSession(), events)
        XCTAssertFalse(repo.checkInCompleted)
        XCTAssertFalse(repo.dose2Skipped)
        XCTAssertNil(repo.dose2Time)
    }

    func testFinalWakeAndForegroundShareReadbackWithoutCancellingReplacementAlarm() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let native = Native(), notifications = SuspendingNotifications()
        let alarms = service(native, notifications, now: now), repo = restoredNight(now: now)
        let id = try XCTUnwrap(repo.activeSessionId)
        native.target = now.addingTimeInterval(600)
        XCTAssertTrue(repo.setWakeFinalTime(now))
        notifications.suspendNextPendingReadback = true
        var checking = true
        let cleanup = Task {
            defer { checking = false }
            return await alarms.completeFinalWake(in: repo, sessionId: id, wakeTime: now)
        }
        while checking && notifications.pendingReadbackCalls == 0 { await Task.yield() }
        guard checking else { return XCTFail("Expected a suspended final wake readback") }
        XCTAssertFalse(alarms.finalWakeCancellationVerified(in: repo))
        XCTAssertNil(alarms.finalWakeCancellationForRetry(in: repo))
        let newerTarget = now.addingTimeInterval(180 * 60)
        Task { @MainActor in
            repo.clearTonight()
            XCTAssertTrue(repo.setDose1Time(now).isCommitted)
            native.target = newerTarget
            notifications.resumePendingReadback()
        }
        let foreground = await alarms.reconcileSession(repo, reason: .appActive)
        let stale = await cleanup.value
        XCTAssertEqual(stale, .notApplicable)
        XCTAssertEqual(foreground.wakeResult.failure?.code, .cancelled)
        XCTAssertEqual(native.cancellationAttempts, 1)
        XCTAssertEqual(native.target, newerTarget)
        XCTAssertNil(alarms.lastSchedulingError)
        XCTAssertNil(alarms.finalWakeCancellationNotice)
    }

    func testHistoryFinalWakeCancelsOnlyAfterCommitAndRemovalNeverSchedules() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let native = Native(), repo = restoredNight(now: now)
        let alarms = restoreAlarms(native, Notifications(), now: now)()
        let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarms, sessionRepo: repo)
        let target = now.addingTimeInterval(600)
        native.target = target
        let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
        let id = UUID().uuidString
        let rejected = await coordinator.saveHistorySleepEvent(id: id, eventType: "wake_final", timestamp: now,
            notes: "", review: review, original: nil, remove: false, confirmed: false)
        guard case .retryRequired = rejected else { return XCTFail("An unconfirmed edit must be rejected") }
        XCTAssertNil(repo.wakeFinalTime)
        XCTAssertEqual(native.target, target)
        XCTAssertEqual(native.cancellationAttempts, 0)
        native.ignoresCancel = true
        let result = await coordinator.saveHistorySleepEvent(id: id, eventType: "wake_final", timestamp: now,
            notes: "", review: review, original: nil, remove: false, confirmed: true)
        XCTAssertEqual(result, .attentionRequired(message: AlarmService.finalWakeWarning))
        XCTAssertEqual(repo.wakeFinalTime, now)
        XCTAssertEqual(native.target, target)
        let retry = try XCTUnwrap(alarms.finalWakeCancellationForRetry(in: repo))
        native.ignoresCancel = false
        let completed = await alarms.retryFinalWakeCancellation(retry, in: repo)
        XCTAssertEqual(completed, .cancelled)
        XCTAssertNil(native.target)
        let original = try XCTUnwrap(repo.fetchTonightSleepEvents().first)
        let removed = await coordinator.saveHistorySleepEvent(id: id, eventType: "wake_final", timestamp: now,
            notes: "", review: review, original: original, remove: true, confirmed: true)
        guard case .attentionRequired = removed else { return XCTFail("Check reminders after removing a wake") }
        XCTAssertNil(repo.wakeFinalTime)
        XCTAssertNil(native.target)
        XCTAssertNil(alarms.finalWakeCancellationForRetry(in: repo))
        let stale = await alarms.retryFinalWakeCancellation(retry, in: repo)
        XCTAssertEqual(stale, .notApplicable)
        XCTAssertNil(repo.dose2Time)
    }

    func testEarlierDoseOneRecordedAfterWakeKeepsThatWakeAcrossRestart() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setWakeFinalTime(now))
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-600)).isCommitted)
        XCTAssertEqual(repo.wakeFinalTime, now)
        XCTAssertEqual(repo.currentContext.phase, .finalizing)
        XCTAssertEqual(store.loadCurrentSessionState().terminalState, "finalizing_wake")
        let restored = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertEqual(restored.wakeFinalTime, now)
        XCTAssertEqual(restored.currentContext.phase, .finalizing)
    }

    func testWakeBeforeLaterDoseOneDoesNotCancelThatAlarmOnRestore() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let native = Native(), notifications = Notifications()
        notifications.authorized = true
        let alarms = restoreAlarms(native, notifications, now: now)()
        let repo = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let oldWake = now.addingTimeInterval(-170 * 60)
        XCTAssertTrue(repo.setWakeFinalTime(oldWake))
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-151 * 60),
            metadata: #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":180}"#, reviewedAlarmChoice: true).isCommitted)
        _ = await alarms.reconcileSession(repo, reason: .test)
        let target = try XCTUnwrap(native.target)
        alarms.prepareAfterRestore(repo)
        XCTAssertNil(repo.wakeFinalTime)
        _ = await alarms.reconcileSession(repo, reason: .appActive)
        XCTAssertEqual(native.target, target)
        XCTAssertTrue(alarms.alarmScheduled)
        XCTAssertNil(alarms.restoreReview)
    }

    func testFinalWakePreventsInterruptedHandoffReplayAndPreservesNoAlarm() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let native = Native(), notifications = Notifications()
        notifications.authorized = true
        let make = restoreAlarms(native, notifications, now: now)
        let repo = restoredNight(now: now), id = try XCTUnwrap(repo.activeSessionId)
        XCTAssertTrue(repo.setWakeFinalTime(now))
        let alarm = make()
        _ = await alarm.reconcileSession(repo, reason: .appActive)
        XCTAssertNil(native.target)
        XCTAssertTrue(notifications.retainedPending.isEmpty)
        _ = await alarm.disableDose2Reminders(sessionId: id, activeSessionId: { repo.activeSessionId })
        alarm.prepareAfterRestore(repo)
        notifications.deliveredReadbackAvailable = false
        _ = await alarm.reconcileSession(repo, reason: .appActive)
        XCTAssertTrue(alarm.dose2RemindersDisabled(sessionId: id))
        let action = try XCTUnwrap(alarm.finalWakeCancellationForRetry(in: repo))
        XCTAssertTrue(alarm.restorePending)
        notifications.deliveredReadbackAvailable = true
        let result = await alarm.retryFinalWakeCancellation(action, in: repo)
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(alarm.dose2RemindersDisabled(sessionId: id))
        XCTAssertTrue(alarm.restoreCancellationVerified)
        XCTAssertFalse(alarm.restorePending)
        XCTAssertNil(alarm.restoreReview)
        XCTAssertNil(native.target)
    }

    func testNotificationsOffStillRequiresAlarmPermissionAndSupportsRestoreAndOptOut() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let native = Native(), notifications = Notifications()
        let make = restoreAlarms(native, notifications, now: now, notificationsEnabled: false)
        let alarm = make(), repo = restoredNight(now: now)
        let id = try XCTUnwrap(repo.activeSessionId)
        native.denied = true
        let denied = await alarm.reconcileSession(repo, reason: .test)
        XCTAssertEqual(denied.wakeResult.failure?.code, .systemAlarm)
        XCTAssertEqual(alarm.lastSchedulingError, SystemDoseAlarmError.permission.localizedDescription)
        XCTAssertFalse(alarm.alarmScheduled)
        XCTAssertNil(native.target)
        native.denied = false
        _ = await alarm.reconcileSession(repo, reason: .manualRetry)
        let expected = now.addingTimeInterval(29 * 60)
        XCTAssertEqual(native.target, expected)
        XCTAssertNil(alarm.lastSchedulingError)
        alarm.prepareAfterRestore(repo)
        _ = await alarm.reconcileSession(repo, reason: .appActive)
        XCTAssertNil(alarm.restoreReview)
        XCTAssertTrue(alarm.alarmScheduled)
        XCTAssertEqual(native.target, expected)
        native.target = nil
        alarm.prepareAfterRestore(repo)
        _ = await alarm.reconcileSession(repo, reason: .appActive)
        let review = try XCTUnwrap(alarm.restoreReview)
        XCTAssertTrue(alarm.availableRestoreIntervals(review).contains(195))
        await alarm.resolveRestoredAlarm(review, minutes: 195, in: repo)
        XCTAssertEqual(native.target, now.addingTimeInterval(44 * 60))
        XCTAssertNil(alarm.lastSchedulingError)
        let disabled = await alarm.disableDose2Reminders(sessionId: id, activeSessionId: { repo.activeSessionId })
        XCTAssertEqual(disabled, .cancelled)
        let fresh = make()
        _ = await fresh.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
        XCTAssertTrue(fresh.dose2RemindersDisabled(sessionId: id))
        XCTAssertFalse(fresh.alarmScheduled)
        XCTAssertNil(native.target)
        XCTAssertTrue(notifications.retainedPending.isEmpty)
    }

    func testRestoreRetiredChoiceKeepsVerifiedAbsoluteTargetAndSnoozeAcrossRestart() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        for snooze in [false, true] {
            let native = Native(), notifications = Notifications()
            notifications.authorized = true
            let make = restoreAlarms(native, notifications, now: now), alarm = make()
            let repo = restoredNight(now: now)
            let id = try XCTUnwrap(repo.activeSessionId)
            _ = await alarm.reconcileSession(repo, reason: .test)
            XCTAssertNil(try repo.storage.pendingAlarmHandoff(sessionID: id))
            if snooze {
                XCTAssertTrue(repo.incrementSnoozeIfActive())
                let result = await alarm.snoozeAlarm(dose1Time: repo.dose1Time)
                XCTAssertNotNil(result)
            }
            let expected = now.addingTimeInterval((snooze ? 39 : 29) * 60)
            XCTAssertEqual(native.target, expected)
            alarm.prepareAfterRestore(repo)
            let report = await alarm.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
            XCTAssertNil(report.wakeResult.failure)
            XCTAssertNil(report.reminderResult.failure)
            XCTAssertTrue(alarm.alarmScheduled)
            XCTAssertEqual(native.target, expected)
            XCTAssertEqual(alarm.snoozeCount, snooze ? 1 : 0)
            XCTAssertEqual(Set(notifications.retainedPending.map(\.identifier)),
                           Set(AlarmService.reminderNotificationIdentifiers.dropFirst()))
            let restarted = make()
            XCTAssertFalse(restarted.alarmScheduled)
            _ = await restarted.reconcileSession(repo, reason: .appActive)
            XCTAssertEqual(native.target, expected)
            XCTAssertTrue(restarted.alarmScheduled)
        }
    }

    func testRestoreOnlyUsesTheActiveLedgerAmongSeparateSameDaySessions() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        for scenario in ["closed", "open", "ambiguous", "overlap", "duplicate"] {
            let storage = EventStorage.inMemory()
            let repo = restoredNight(storage: storage, now: now)
            let date = try XCTUnwrap(repo.activeSessionDate)
            let active = try XCTUnwrap(repo.activeSessionId)
            let dose = try XCTUnwrap(repo.dose1Time)
            let foreign = scenario == "duplicate" ? active : "other-night"
            let owner = scenario == "ambiguous" ? "NULL" : "'\(foreign)'"
            let start = storage.isoFormatter.string(from: dose.addingTimeInterval(-4 * 3600))
            let finish = storage.isoFormatter.string(from: dose.addingTimeInterval(scenario == "overlap" ? 60 : -1800))
            let end = scenario == "open" ? "NULL" : "'\(finish)'"
            if scenario != "duplicate" {
                XCTAssertEqual(sqlite3_exec(storage.db, """
                    INSERT INTO sleep_sessions (session_id,session_date,start_utc,end_utc)
                    VALUES ('other-night','\(date)','\(start)',\(end))
                    """, nil, nil, nil), SQLITE_OK)
            }
            XCTAssertEqual(sqlite3_exec(storage.db, """
                INSERT INTO dose_events (id,event_type,timestamp,session_date,session_id)
                VALUES ('prior-dose','dose1','\(start)','\(date)',\(owner))
                """, nil, nil, nil), SQLITE_OK)
            if scenario == "closed" {
                XCTAssertEqual(try repo.restoredAlarmDose()?.timestampUTC, dose)
                let notifications = Notifications()
                notifications.authorized = true
                let alarm = restoreAlarms(nil, notifications, now: now)()
                alarm.prepareAfterRestore(repo)
                _ = await alarm.reconcileSession(repo, reason: .manualRetry)
                let review = try XCTUnwrap(alarm.restoreReview)
                XCTAssertTrue(notifications.retainedPending.isEmpty)
                await alarm.resolveRestoredAlarm(review, minutes: nil, in: repo)
                XCTAssertFalse(alarm.restorePending)
                XCTAssertTrue(alarm.dose2RemindersDisabled(sessionId: active))
            } else {
                XCTAssertThrowsError(try repo.restoredAlarmDose(), scenario)
            }
        }
    }

    func testDose1UndoVerifiesAlarmCancellationOnBothReviewAndBanner() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        for direct in [true, false] {
            for scenario in ["clean", "throws", "ignored", "delivered", "unavailable"] {
                let repo = restoredNight(now: now, elapsed: 60)
                let native = Native(), notifications = Notifications(), undo = UndoStateManager()
                let alarm = restoreAlarms(native, notifications, now: now)()
                let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarm,
                    dateProvider: EditClock(instant: now), undoState: undo, sessionRepo: repo)
                AppContainer.setupUndoCallbacks(for: coordinator)
                let target = try XCTUnwrap(repo.medicationUndo)
                let dose = try XCTUnwrap(repo.dose1Time)
                let receipt = MedicationMutationReceipt(operation: .dose1, sessionId: target.sessionId,
                    sessionDate: target.sessionDate, timestamp: dose, eventID: target.eventID)
                undo.register(.takeDose1(at: dose), receipt: receipt, in: repo, expected: undo.registrationID)
                native.target = now.addingTimeInterval(8_400)
                native.failsCancel = scenario == "throws"
                native.ignoresCancel = scenario == "ignored"
                if scenario == "delivered" {
                    notifications.retainedDelivered = [try XCTUnwrap(AlarmService.wakeNotificationIdentifiers.first)]
                }
                notifications.deliveredReadbackAvailable = scenario != "unavailable"
                if direct {
                    switch await coordinator.undoRecentDose1(target) {
                    case .success: XCTAssertEqual(scenario, "clean")
                    case .attentionRequired(let message):
                        XCTAssertNotEqual(scenario, "clean")
                        XCTAssertTrue(message.contains("Dose 1 undone"))
                        XCTAssertFalse(message.contains("reminders cancelled"))
                    default: XCTFail("Expected a committed Undo")
                    }
                } else {
                    let result = await undo.performUndoResult()
                    guard case .success = result else { return XCTFail("Undo must not be offered twice") }
                    XCTAssertEqual(undo.failureBannerMessage != nil, scenario != "clean", scenario)
                }
                XCTAssertNil(repo.dose1Time)
                XCTAssertNil(repo.medicationUndo)
                XCTAssertNil(repo.storage.loadCurrentSessionState().dose1Time)
                XCTAssertNil(alarm.targetWakeTime)
                XCTAssertEqual(native.target != nil, ["throws", "ignored"].contains(scenario))
                XCTAssertFalse(undo.isVisible)
            }
        }
    }

    func testRestoreWithoutLocalProofRequiresExplicitChoiceEvenWithPendingHandoff() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let notifications = Notifications()
        notifications.authorized = true
        let make = restoreAlarms(nil, notifications, now: now), alarm = make()
        let repo = restoredNight(now: now)
        _ = await alarm.disableDose2Reminders(sessionId: "unrelated", activeSessionId: { "unrelated" })
        alarm.prepareAfterRestore(repo)
        _ = await alarm.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
        XCTAssertNotNil(alarm.restoreReview)
        let restarted = make()
        _ = await restarted.reconcileSession(repo, reason: .appActive)
        let review = try XCTUnwrap(restarted.restoreReview)
        XCTAssertTrue(notifications.retainedPending.isEmpty)
        XCTAssertNil(restarted.targetWakeTime)
        notifications.authorized = false
        await restarted.resolveRestoredAlarm(review, minutes: 195, in: repo)
        XCTAssertFalse(restarted.alarmScheduled)
        XCTAssertNotNil(restarted.lastSchedulingError)
        notifications.authorized = true
        let retried = make()
        _ = await retried.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
        XCTAssertEqual(retried.targetWakeTime, now.addingTimeInterval(44 * 60))
        XCTAssertTrue(retried.alarmScheduled)
        XCTAssertTrue(notifications.retainedPending.contains { $0.identifier == AlarmService.NotificationID.dose2Alarm })
        XCTAssertEqual(repo.fetchDoseEventsForActiveSession().count, 1)
    }

    func testAcknowledgementOrMissingSystemWakeDoesNotReplayOriginalTarget() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        for acknowledged in [true, false] {
            let native = Native(), notifications = Notifications()
            notifications.authorized = true
            let make = restoreAlarms(native, notifications, now: now), alarm = make()
            let repo = restoredNight(now: now)
            _ = await alarm.reconcileSession(repo, reason: .test)
            if acknowledged { alarm.stopRinging(acknowledge: true) } else { native.target = nil }
            alarm.prepareAfterRestore(repo)
            _ = await alarm.reconcileSession(repo, reason: .manualRetry)
            XCTAssertNil(native.target)
            XCTAssertTrue(notifications.retainedPending.isEmpty)
            let restarted = make()
            _ = await restarted.reconcileSession(repo, reason: .appActive)
            let review = try XCTUnwrap(restarted.restoreReview)
            await restarted.resolveRestoredAlarm(review, minutes: nil, in: repo)
            let afterChoice = make()
            _ = await afterChoice.reconcileSession(repo, reason: .appActive)
            XCTAssertTrue(afterChoice.dose2RemindersDisabled(sessionId: try XCTUnwrap(repo.activeSessionId)))
            XCTAssertNil(native.target)
        }
    }

    func testRestoreOffAndCompletedCasesVerifyCancellationAndRejectStaleChoice() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        for scenario in ["off", "skipped", "completed", "expired", "unknown", "finalWake"] {
            let native = Native(), notifications = Notifications()
            let make = restoreAlarms(native, notifications, now: now), alarm = make()
            let choice = scenario == "off" ? #"{"dose2_reminder_enabled":false}"#
                : scenario == "unknown" ? #"{"time_precision":"unknown","dose2_reminder_enabled":true,"reminder_interval_minutes":180}"# : nil
            let repo = restoredNight(choice: choice, now: now, elapsed: (scenario == "expired" ? 241 : 151) * 60)
            if scenario == "skipped" { XCTAssertTrue(repo.skipDose2().isCommitted) }
            if scenario == "completed" { XCTAssertTrue(repo.setDose2Time(now).isCommitted) }
            if scenario == "finalWake" { XCTAssertTrue(repo.setWakeFinalTime(now)) }
            native.target = now.addingTimeInterval(600)
            native.ignoresCancel = true
            alarm.prepareAfterRestore(repo)
            let failed = await alarm.reconcileSession(repo, reason: .manualRetry)
            XCTAssertNotNil(failed.wakeResult.failure)
            XCTAssertTrue(alarm.restorePending)
            native.ignoresCancel = false
            let restarted = make()
            _ = await restarted.reconcileSession(repo, reason: .appActive)
            XCTAssertNil(native.target)
            XCTAssertFalse(restarted.restorePending)
            XCTAssertNil(restarted.restoreReview)
            if scenario == "off" { XCTAssertTrue(restarted.dose2RemindersDisabled(sessionId: try XCTUnwrap(repo.activeSessionId))) }
            if scenario == "finalWake" { XCTAssertEqual(repo.wakeFinalTime, now) }
        }
        let native = Native(), repo = restoredNight(now: now)
        let alarm = restoreAlarms(native, Notifications(), now: now)()
        alarm.prepareAfterRestore(repo)
        _ = await alarm.reconcileSession(repo, reason: .test)
        let stale = try XCTUnwrap(alarm.restoreReview)
        XCTAssertTrue(repo.skipDose2().isCommitted)
        await alarm.resolveRestoredAlarm(stale, minutes: 180, in: repo)
        XCTAssertNil(native.target)
    }

    func testRestoreInvalidatesUnderlyingUndoAndConfirmationEvenWhenIdentityMatches() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let repo = restoredNight(now: now)
        let undo = UndoStateManager()
        let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: service(Native(), now: now),
            dateProvider: EditClock(instant: now), undoState: undo, sessionRepo: repo)
        guard case .needsConfirm(.dose2Record(let prompt)) = await coordinator.takeDose2() else {
            return XCTFail("Expected an unconsumed Dose 2 review")
        }
        let target = try XCTUnwrap(repo.medicationUndo)
        let when = try XCTUnwrap(repo.dose1Time)
        let receipt = MedicationMutationReceipt(operation: .dose1, sessionId: target.sessionId,
            sessionDate: target.sessionDate, timestamp: when, eventID: target.eventID)
        undo.register(.takeDose1(at: when), receipt: receipt, in: repo, expected: undo.registrationID)
        XCTAssertTrue(undo.isVisible)
        coordinator.invalidateAfterRestore()
        repo.reloadAfterRestore()
        let result = await undo.performUndoResult()
        XCTAssertEqual(result, .noAction)
        guard case .blocked = await coordinator.confirmDose2(prompt) else { return XCTFail("Stale consent") }
        XCTAssertNil(repo.dose2Time)
        XCTAssertNotNil(repo.dose1Time)

        let empty = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        coordinator.sessionRepo = empty
        let stale = try XCTUnwrap(coordinator.prepareDose1Review())
        coordinator.invalidateAfterRestore()
        XCTAssertNil(coordinator.prepareDose1ReviewForRetry(stale))
        XCTAssertNotNil(coordinator.prepareDose1Review())
    }

    func testRecoveryBlockedAfterSwapKeepsGuardButRejectedPassphraseDoesNot() throws {
        let now = Date(timeIntervalSince1970: 1_832_502_600)
        let native = Native(), notifications = Notifications()
        let make = restoreAlarms(native, notifications, now: now)
        let service = make()
        native.target = now.addingTimeInterval(500)
        XCTAssertThrowsError(try service.protectingRestore { () throws -> Void in
            throw EncryptedBackupError.invalidPassphraseOrCorrupted
        })
        XCTAssertFalse(service.restorePending)
        XCTAssertFalse(make().restorePending)
        XCTAssertThrowsError(try service.protectingRestore { () throws -> Void in
            throw EncryptedBackupError.recoveryRequired
        })
        XCTAssertTrue(service.restorePending)
        XCTAssertTrue(make().restorePending)
        XCTAssertEqual(native.target, now.addingTimeInterval(500))
        XCTAssertTrue(notifications.removed.isEmpty)
    }

    func testInterruptedRestoreCannotReplayAndReadFailureCannotAuthorizeCancellation() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let repo = restoredNight(now: now), native = Native(), notifications = Notifications()
        let make = restoreAlarms(native, notifications, now: now), service = make()
        service.protectingRestore { }
        let restarted = make()
        native.target = now.addingTimeInterval(60)
        XCTAssertEqual(sqlite3_exec(repo.storage.db, "ALTER TABLE dose_events RENAME TO hidden_doses", nil, nil, nil), SQLITE_OK)
        let failure = await restarted.reconcileSession(repo, reason: .appActive)
        XCTAssertNotNil(failure.wakeResult.failure)
        XCTAssertEqual(native.target, now.addingTimeInterval(60))
        XCTAssertTrue(restarted.restorePending)
        XCTAssertTrue(notifications.removed.isEmpty)
        XCTAssertEqual(sqlite3_exec(repo.storage.db, "ALTER TABLE hidden_doses RENAME TO dose_events", nil, nil, nil), SQLITE_OK)
        _ = await restarted.reconcileSession(repo, reason: .manualRetry)
        XCTAssertNil(native.target)
        XCTAssertNotNil(restarted.restoreReview)
    }

    func testRetiredSnoozedBackupOnAnotherPhoneDoesNotInferDeadlineFromPreferences() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = EventStorage(dbPath: folder.appendingPathComponent("source.sqlite").path)
        let repo = restoredNight(storage: source, now: now)
        let notifications = Notifications()
        notifications.authorized = true
        let original = restoreAlarms(Native(), notifications, now: now)()
        _ = await original.reconcileSession(repo, reason: .test)
        XCTAssertNil(try source.pendingAlarmHandoff(sessionID: XCTUnwrap(repo.activeSessionId)))
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        let snoozed = await original.snoozeAlarm(dose1Time: repo.dose1Time)
        XCTAssertNotNil(snoozed)
        let url = folder.appendingPathComponent("synthetic.dosetapbackup")
        let phrase = UUID().uuidString
        _ = try source.createEncryptedBackup(passphrase: phrase, to: url)
        let destination = EventStorage(dbPath: folder.appendingPathComponent("destination.sqlite").path)
        let other = SessionRepository(storage: destination, notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let native = Native()
        let make = restoreAlarms(native, Notifications(), now: now)
        let alarm = make()
        _ = try alarm.protectingRestore { try other.restoreKeepingTonight(from: url, passphrase: phrase) }
        alarm.prepareAfterRestore(other)
        _ = await alarm.reconcileSession(other, reason: .manualRetry)
        XCTAssertNil(native.target)
        XCTAssertEqual(other.snoozeCount, 1)
        let restarted = make()
        _ = await restarted.reconcileSession(other, reason: .appActive)
        let review = try XCTUnwrap(restarted.restoreReview)
        await restarted.resolveRestoredAlarm(review, minutes: 210, in: other)
        XCTAssertEqual(native.target, now.addingTimeInterval(59 * 60))
        XCTAssertEqual(restarted.snoozeCount, 1)
        XCTAssertNotNil(restarted.lastSchedulingError, "Safety notification denial remains visible beside the verified wake.")
    }

    func testOlderEncryptedRestoreCannotReplaceNewerAcknowledgedOutcomes() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for skip in [true, false] {
            let storage = EventStorage(dbPath: folder.appendingPathComponent(UUID().uuidString).path)
            let repo = restoredNight(storage: storage, now: now)
            let url = folder.appendingPathComponent(UUID().uuidString)
            let phrase = UUID().uuidString
            _ = try storage.createEncryptedBackup(passphrase: phrase, to: url)
            XCTAssertTrue((skip ? repo.skipDose2() : repo.setDose2Time(now)).isCommitted)
            let oldRows = repo.fetchDoseEventsForActiveSession()
            XCTAssertThrowsError(try repo.restoreKeepingTonight(from: url, passphrase: phrase)) { error in
                XCTAssertTrue(error is SessionRepository.RestoreConflict)
            }
            repo.reload()
            XCTAssertEqual(repo.fetchDoseEventsForActiveSession(), oldRows)
            let current = folder.appendingPathComponent(UUID().uuidString)
            _ = try storage.createEncryptedBackup(passphrase: phrase, to: current)
            _ = try repo.restoreKeepingTonight(from: current, passphrase: phrase)
            repo.reloadAfterRestore()
            XCTAssertEqual(repo.fetchDoseEventsForActiveSession(), oldRows)
        }
    }

    override func tearDown() async throws {
        for domain in domains { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let settings = UserSettingsManager.shared
        settings.prepTimeMinutes = originalSchedule.prep
        settings.wakeTimeMinutes = originalSchedule.wake
        settings.missedCheckInCutoffHours = originalSchedule.cutoff
    }
    private func service(_ native: any SystemDoseAlarmScheduling, _ notifications: (any AlarmNotificationCenterClient)? = nil, now: Date) -> AlarmService {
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

    func testEditingDoseOneAcrossWakeMatchesSavedMarkersAndOnlyCancelsAfterCommit() async throws {
        // UNCalendarNotificationTrigger checks nextTriggerDate against the real clock.
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-09-02T03:00:00Z"))
        let wake = now.addingTimeInterval(-1800)
        let before = wake.addingTimeInterval(-600)
        let after = wake.addingTimeInterval(600)
        for usePlan in [false, true] {
            let storage = EventStorage.inMemory(), native = Native()
            let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
                clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
            let notifications = Notifications()
            notifications.authorized = true
            let alarms = service(native, notifications, now: now)
            let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarms,
                dateProvider: EditClock(instant: now), sessionRepo: repo)
            XCTAssertTrue(repo.setWakeFinalTime(wake))
            XCTAssertTrue(repo.setDose1Time(after, metadata: #"{"reminder_interval_minutes":180,"dose2_reminder_enabled":true}"#).isCommitted)
            let day = try XCTUnwrap(repo.activeSessionDate)
            func edit(_ time: Date) async throws -> DoseActionCoordinator.ActionResult {
                let review = try repo.historySnapshot(sessionDate: day)
                if usePlan {
                    let plan = NightDoseEditPlan(dose1: .taken(at: time, approximate: false, amountMg: nil),
                                                 dose2: .unrecorded, reason: "Correct first dose time")
                    return await coordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight", source: "test")
                }
                let id = try XCTUnwrap(review.events.first { $0.eventType == "dose1" }?.id)
                let change = HistoryDoseChange(eventType: "dose1", timestamp: time, replacingEventID: id,
                                               remove: false, reason: "Correct first dose time")
                return await coordinator.saveHistoryDoseChange(change, review: review, confirmed: true, warningConfirmed: true)
            }
            let target = after.addingTimeInterval(180 * 60)
            native.target = target
            XCTAssertNil(repo.finalWakeForDose1)
            storage.medicationFaultInjector = { $0 == .commit ? MedicationStorageInjectedFailure(code: .diskFull, detail: "Synthetic") : nil }
            let rejected = try await edit(before)
            storage.medicationFaultInjector = nil
            guard case .retryRequired = rejected else { return XCTFail("The failed transaction cannot report success.") }
            XCTAssertEqual(native.target, target)
            XCTAssertEqual(native.cancellationAttempts, 0)
            XCTAssertEqual(repo.dose1Time, after)
            XCTAssertNil(storage.loadCurrentSessionState().terminalState)
            let committed = try await edit(before)
            guard case .success = committed else { return XCTFail("Expected verified cancellation, got \(committed)") }
            XCTAssertEqual(repo.dose1Time, before)
            XCTAssertEqual(repo.finalWakeForDose1, wake)
            XCTAssertEqual(storage.loadCurrentSessionState().terminalState, "finalizing_wake")
            XCTAssertNil(native.target)
            XCTAssertNil(try repo.restoredAlarmDose())
            let reopened = try await edit(after)
            repo.reload()
            XCTAssertEqual(repo.dose1Time, after)
            XCTAssertNil(repo.finalWakeForDose1)
            XCTAssertNil(storage.loadCurrentSessionState().terminalState)
            XCTAssertNotNil(try repo.restoredAlarmDose())
            guard case .success = reopened else { return XCTFail("Expected a verified schedule, got \(reopened)") }
            XCTAssertEqual(native.target, target)
            native.target = target
            native.ignoresCancel = true
            let uncertain = try await edit(wake)
            XCTAssertEqual(repo.finalWakeForDose1, wake)
            XCTAssertEqual(uncertain, .attentionRequired(message: AlarmService.finalWakeWarning))
            XCTAssertEqual(DoseActionResultPresentation(result: uncertain).feedback?.kind, .warning)
            XCTAssertNotNil(alarms.finalWakeCancellationForRetry(in: repo))
            XCTAssertNil(repo.dose2Time)
        }
    }

    func testChangingFirstDoseToSkippedRestoresWakeAndRequiresReviewedRemoval() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-02T03:00:00Z"))
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let wake = now.addingTimeInterval(-1800)
        XCTAssertTrue(repo.setWakeFinalTime(wake))
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-900)).isCommitted)
        let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
        let id = try XCTUnwrap(review.events.first { $0.eventType == "dose1" }?.id)
        let change = HistoryDoseChange(eventType: "dose1_skipped", timestamp: now, replacingEventID: id,
                                       remove: false, reason: "No medication tonight")
        let native = Native(), notifications = Notifications()
        notifications.deliveredReadbackAvailable = false
        let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: service(native, notifications, now: now),
            dateProvider: EditClock(instant: now), sessionRepo: repo)
        native.target = now.addingTimeInterval(1800)
        let result = await coordinator.saveHistoryDoseChange(change, review: review, confirmed: true, warningConfirmed: true)
        XCTAssertNil(native.target)
        guard case .attentionRequired = result else {
            return XCTFail("Missing notification readback cannot be a verified cancellation: \(result)")
        }
        XCTAssertNil(repo.dose1Time)
        XCTAssertEqual(storage.loadCurrentSessionState().terminalState, "finalizing_wake")
        repo.reload()
        XCTAssertEqual(repo.wakeFinalTime, wake)
        let logger = EventLogger(sessionRepo: repo, clock: { now })
        let record = try XCTUnwrap(repo.fetchTonightSleepEvents().first { EventType($0.eventType) == .wakeFinal })
        XCTAssertNil(logger.deleteEventReturningSnapshot(id: try XCTUnwrap(UUID(uuidString: record.id))))
        XCTAssertEqual(repo.fetchTonightSleepEvents().first?.id, record.id)
    }

    func testDuplicateCleanupCannotDeleteFinalWakeOutsideReviewedEditor() {
        let now = Date()
        let rows = ["wake_final", "wake_final", "bathroom", "bathroom"].map {
            DoseTap.StoredSleepEvent(id: UUID().uuidString, eventType: $0, timestamp: now, sessionDate: "2026-09-01")
        }
        let duplicates = buildStoredEventDuplicateGroups(events: rows)
        XCTAssertEqual(Set(duplicates.flatMap(\.events).map(\.id)), Set(rows.suffix(2).map(\.id)))
    }

    func testUnknownFirstDoseAnchorCannotHideAnEveningFinalWake() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T23:00:00Z"))
        let wake = now.addingTimeInterval(-7200)
        for second in [NightDose2State.unrecorded, .skipped, .takenUnknownTime(amountMg: nil)] {
            for unverified in [false, true] {
                let storage = EventStorage.inMemory(), native = Native(), alarms = service(native, now: now)
                let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
                    clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
                XCTAssertTrue(repo.setDose1Time(wake.addingTimeInterval(-1800)).isCommitted)
                XCTAssertTrue(repo.setWakeFinalTime(wake))
                let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
                let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarms,
                    dateProvider: EditClock(instant: now), sessionRepo: repo)
                native.target = now.addingTimeInterval(1800)
                native.ignoresCancel = unverified
                let plan = NightDoseEditPlan(dose1: .takenUnknownTime(amountMg: nil),
                    dose2: second, reason: "The time was unknown")
                let result = await coordinator.saveNightDoseEditPlan(plan, review: review, surface: "morning_check_in", source: "test")
                repo.reload()
                XCTAssertNil(repo.dose1TimeForReminders)
                XCTAssertEqual(repo.finalWakeForDose1, wake)
                XCTAssertEqual(storage.loadCurrentSessionState().terminalState, "finalizing_wake")
                XCTAssertEqual(native.target != nil, unverified)
                XCTAssertEqual(alarms.finalWakeCancellationVerified(in: repo), !unverified)
                XCTAssertEqual(alarms.finalWakeCancellationForRetry(in: repo) != nil, unverified)
                if unverified {
                    XCTAssertEqual(result, .attentionRequired(message: AlarmService.finalWakeWarning))
                } else if second != .unrecorded {
                    guard case .success = result else { return XCTFail("Expected a saved outcome: \(result)") }
                    XCTAssertEqual(repo.dose2Skipped, second == .skipped)
                    XCTAssertEqual(repo.isDose2TimeUnknown, second.isTaken)
                } else {
                    guard case .attentionRequired = result else { return XCTFail("The first dose time is unavailable.") }
                }
            }
        }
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

    func testUnknownDoseOneAfterFinalWakeKeepsVerifiedCancellationOrRetry() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-02T03:00:00Z"))
        for fails in [false, true] {
            let native = Native(), alarm = service(native, now: now)
            let repo = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
                clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
            XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-7200)).isCommitted)
            XCTAssertTrue(repo.setWakeFinalTime(now.addingTimeInterval(-3600)))
            let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
            let coordinator = DoseActionCoordinator(core: DoseTapCore(), alarmService: alarm,
                dateProvider: EditClock(instant: now), sessionRepo: repo)
            native.target = now.addingTimeInterval(1800)
            native.ignoresCancel = fails
            let plan = NightDoseEditPlan(dose1: .takenUnknownTime(amountMg: nil),
                                         dose2: .unrecorded, reason: "Unknown time")
            let result = await coordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight", source: "test")
            guard case .attentionRequired = result else { return XCTFail("No reminders can be scheduled from an unknown time.") }
            XCTAssertNil(repo.dose1TimeForReminders)
            XCTAssertEqual(native.target != nil, fails)
            XCTAssertEqual(alarm.finalWakeCancellationVerified(in: repo), !fails)
            XCTAssertEqual(alarm.finalWakeCancellationForRetry(in: repo) != nil, fails)
        }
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

    func testFailedReplacementDoesNotRestoreAStaleSystemDeadline() async {
        let native = Native(), now = Date()
        let alarm = service(native, now: now)
        let expected = now.addingTimeInterval(180 * 60)
        _ = await alarm.scheduleDose2Alarm(at: expected, dose1Time: now)
        native.target = expected.addingTimeInterval(30)
        native.failNext = true
        let result = await alarm.scheduleDose2Alarm(at: expected.addingTimeInterval(600), dose1Time: now)
        XCTAssertEqual(result.failure?.previousScheduleRestored, false)
        XCTAssertFalse(alarm.alarmScheduled)
        XCTAssertNil(native.target)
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

    final class SuspendingNotifications: AlarmNotificationCenterClient {
        var authorized = true
        var removed: [String] = []
        var retainedPending: [UNNotificationRequest] = []
        var retainedDelivered: [String] = []
        var deliveredReadbackAvailable = true
        var failsNotificationRemoval = false
        var suspendNextPendingReadback = false
        private(set) var pendingReadbackCalls = 0
        private var pendingContinuation: CheckedContinuation<Void, Never>?

        func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}
        func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
        func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { authorized }
        func authorizationStatus() async -> UNAuthorizationStatus { authorized ? .authorized : .denied }
        func pendingRequests() async -> [UNNotificationRequest] {
            pendingReadbackCalls += 1
            if suspendNextPendingReadback {
                suspendNextPendingReadback = false
                await withCheckedContinuation { continuation in
                    pendingContinuation = continuation
                }
            }
            return retainedPending
        }
        func resumePendingReadback() {
            guard let continuation = pendingContinuation else { return }
            pendingContinuation = nil
            continuation.resume()
        }
        func deliveredIdentifiers() async -> [String]? {
            deliveredReadbackAvailable ? retainedDelivered : nil
        }
        func add(_ request: UNNotificationRequest) async throws {
            retainedPending.removeAll { $0.identifier == request.identifier }
            retainedPending.append(request)
        }
        func removePendingRequests(withIdentifiers identifiers: [String]) {
            removed += identifiers
            if !failsNotificationRemoval {
                retainedPending.removeAll { identifiers.contains($0.identifier) }
            }
        }
        func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
            removed += identifiers
            if !failsNotificationRemoval {
                retainedDelivered.removeAll { identifiers.contains($0) }
            }
        }
    }

    private func mountTonightView(
        core: DoseTapCore,
        eventLogger: EventLogger,
        undoState: UndoStateManager,
        coordinator: DoseActionCoordinator,
        repo: SessionRepository,
        sizeClass: UserInterfaceSizeClass
    ) -> UIHostingController<AnyView> {
        let root = AnyView(
            LegacyTonightView(
                core: core,
                eventLogger: eventLogger,
                undoState: undoState,
                coordinator: coordinator,
                sessionRepo: repo
            )
            .environmentObject(ThemeManager.shared)
            .environmentObject(undoState)
            .environment(\.horizontalSizeClass, sizeClass)
        )
        let host = UIHostingController(rootView: root)
        let width: CGFloat = sizeClass == .regular ? 1024 : 390
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: 844)
        host.view.layoutIfNeeded()
        return host
    }

    func testResidualNotificationFailureAfterDose2CompletionPersistsAcrossTonightRedrawAndRetriesWithoutReplayingDose() async throws {
        let settings = UserSettingsManager.shared
        let previousPrep = settings.prepTimeMinutes
        let previousSound = settings.soundEnabled
        settings.prepTimeMinutes = 18 * 60
        settings.soundEnabled = false
        defer {
            settings.prepTimeMinutes = previousPrep
            settings.soundEnabled = previousSound
        }

        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T22:00:00Z"))
        let now = first.addingTimeInterval(160 * 60) // 00:40, in-window
        let residualID = AlarmService.reminderNotificationIdentifiers[0]

        for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
            for isSkip in [false, true] {
                let native = Native()
                let notifications = SuspendingNotifications()
                let alarm = service(native, notifications, now: now)
                let storage = EventStorage.inMemory()
                let repo = SessionRepository(
                    storage: storage,
                    notificationScheduler: FakeNotificationScheduler(),
                    clock: { now },
                    timeZoneProvider: { TimeZone(secondsFromGMT: 0)! }
                )
                XCTAssertTrue(repo.setDose1Time(first, metadata: #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":180}"#, reviewedAlarmChoice: true).isCommitted)
                let sessionId = try XCTUnwrap(repo.activeSessionId)
                let sessionDate = try XCTUnwrap(repo.activeSessionDate)
                let core = DoseTapCore(); core.setSessionRepository(repo)
                let eventLogger = EventLogger(sessionRepo: repo, clock: { now })
                let undoState = UndoStateManager()
                let coordinator = DoseActionCoordinator(
                    core: core,
                    alarmService: alarm,
                    dateProvider: EditClock(instant: now),
                    eventLogger: eventLogger,
                    undoState: undoState,
                    sessionRepo: repo
                )

                _ = await alarm.scheduleDose2Alarm(at: first.addingTimeInterval(180 * 60), dose1Time: first)
                if isSkip {
                    notifications.retainedDelivered = [residualID]
                } else {
                    notifications.retainedPending = [
                        UNNotificationRequest(identifier: residualID, content: UNMutableNotificationContent(), trigger: nil)
                    ]
                }
                notifications.failsNotificationRemoval = true
                notifications.suspendNextPendingReadback = true

                let host = mountTonightView(
                    core: core, eventLogger: eventLogger, undoState: undoState,
                    coordinator: coordinator, repo: repo, sizeClass: sizeClass
                )
                XCTAssertEqual(
                    HomeStateResolver.resolve(
                        doseStatus: core.currentStatus, currentSessionDate: sessionDate,
                        activeSessionDate: sessionDate, incompleteSessionDate: nil,
                        awaitingRolloverMessage: nil, checkInCompleted: false, hasMorningCheckIn: false
                    ).showsDosePrimaryAction,
                    true
                )

                let actionTask: Task<DoseActionCoordinator.ActionResult, Never>
                if isSkip {
                    actionTask = Task { @MainActor in await coordinator.skipDose() }
                } else {
                    guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
                        return XCTFail("Expected ordinary Dose 2 confirmation")
                    }
                    actionTask = Task { @MainActor in await coordinator.confirmDose2(confirmation) }
                }

                while notifications.pendingReadbackCalls == 0 { await Task.yield() }
                // Medication already committed and native alarm cancelled while notification readback is suspended.
                XCTAssertNil(native.target)
                XCTAssertEqual(core.currentStatus, .completed)
                // Redraw Tonight into morning closeout (CompactDoseButton removed in both layouts).
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                XCTAssertFalse(
                    HomeStateResolver.resolve(
                        doseStatus: core.currentStatus, currentSessionDate: sessionDate,
                        activeSessionDate: sessionDate, incompleteSessionDate: nil,
                        awaitingRolloverMessage: nil, checkInCompleted: false, hasMorningCheckIn: false
                    ).showsDosePrimaryAction
                )

                notifications.resumePendingReadback()
                let result = await actionTask.value
                guard case .attentionRequired(let message) = result else {
                    return XCTFail("Expected attentionRequired for residual pending notification: \(result)")
                }

                let notice = try XCTUnwrap(coordinator.completionCleanupNotice, "Feedback must survive CompactDoseButton removal")
                XCTAssertEqual(notice.sessionId, sessionId)
                XCTAssertEqual(notice.message, message)
                if isSkip {
                    XCTAssertEqual(notice.outcome, .skipped)
                    XCTAssertTrue(notice.title.contains("skipped (not taken)"))
                    XCTAssertTrue(message.contains("skipped (not taken)"))
                    XCTAssertFalse(message.localizedCaseInsensitiveContains("recorded"))
                } else {
                    XCTAssertEqual(notice.outcome, .taken(eventName: "Dose 2"))
                    XCTAssertTrue(message.contains("Do not log the dose again"))
                }

                let expectedType = isSkip ? "dose2_skipped" : "dose2"
                let eventsBeforeRetry = storage.fetchDoseEvents(sessionId: sessionId, sessionDate: sessionDate)
                    .filter { $0.eventType == expectedType }
                XCTAssertEqual(eventsBeforeRetry.count, 1)

                // Retry clears residual notification without writing a second medication event.
                notifications.failsNotificationRemoval = false
                let retryResult = await coordinator.retryCompletionReminderCleanup()
                guard case .success = retryResult else {
                    return XCTFail("Expected reminder cleanup retry to verify cancellation: \(retryResult)")
                }
                XCTAssertNil(coordinator.completionCleanupNotice)
                XCTAssertTrue(notifications.retainedPending.isEmpty)
                XCTAssertTrue(notifications.retainedDelivered.isEmpty)
                let eventsAfterRetry = storage.fetchDoseEvents(sessionId: sessionId, sessionDate: sessionDate)
                    .filter { $0.eventType == expectedType }
                XCTAssertEqual(eventsAfterRetry.count, 1, "Retry must never replay a medication write")
            }
        }
    }

    func testCompletionCleanupRetryRechecksStorageFailureUndoAndNewSession() async throws {
        let settings = UserSettingsManager.shared
        let previousPrep = settings.prepTimeMinutes
        let previousSound = settings.soundEnabled
        settings.prepTimeMinutes = 18 * 60
        settings.soundEnabled = false
        defer {
            settings.prepTimeMinutes = previousPrep
            settings.soundEnabled = previousSound
        }

        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T22:00:00Z"))
        let now = first.addingTimeInterval(160 * 60)
        let residualID = AlarmService.reminderNotificationIdentifiers[0]
        let native = Native()
        let notifications = SuspendingNotifications()
        let alarm = service(native, notifications, now: now)
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { now },
            timeZoneProvider: { TimeZone(secondsFromGMT: 0)! }
        )
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let core = DoseTapCore(); core.setSessionRepository(repo)
        let coordinator = DoseActionCoordinator(core: core, alarmService: alarm, dateProvider: EditClock(instant: now), sessionRepo: repo)
        notifications.retainedPending = [UNNotificationRequest(identifier: residualID, content: UNMutableNotificationContent(), trigger: nil)]
        notifications.failsNotificationRemoval = true

        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation")
        }
        guard case .attentionRequired = await coordinator.confirmDose2(confirmation) else {
            return XCTFail("Expected residual notification warning")
        }
        XCTAssertNotNil(coordinator.completionCleanupNotice)

        // 1. Undo clears stale completion notice and blocks stale cleanup.
        let undoTarget = try XCTUnwrap(repo.medicationUndo)
        XCTAssertTrue(repo.undoMedication(undoTarget).isCommitted)
        XCTAssertNil(coordinator.completionCleanupNotice)
        guard case .blocked = await coordinator.retryCompletionReminderCleanup() else {
            return XCTFail("Undo must invalidate pending completion cleanup retry")
        }

        guard case .needsConfirm(.dose2Record(let secondConfirm)) = await coordinator.takeDose2() else {
            return XCTFail("Expected fresh Dose 2 confirmation")
        }
        guard case .attentionRequired = await coordinator.confirmDose2(secondConfirm) else {
            return XCTFail("Expected residual notification warning")
        }
        XCTAssertNotNil(coordinator.completionCleanupNotice)

        // 2. Storage read failure during retry keeps notice visible and never cancels alarms.
        let removedBeforeFailure = notifications.removed.count
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE current_session RENAME TO broken_current_session", nil, nil, nil), SQLITE_OK)
        let readFailedRetry = await coordinator.retryCompletionReminderCleanup()
        guard case .attentionRequired = readFailedRetry else {
            return XCTFail("Expected attentionRequired on storage read failure: \(readFailedRetry)")
        }
        XCTAssertNotNil(coordinator.completionCleanupNotice)
        XCTAssertEqual(notifications.removed.count, removedBeforeFailure)
        XCTAssertEqual(sqlite3_exec(storage.db, "ALTER TABLE broken_current_session RENAME TO current_session", nil, nil, nil), SQLITE_OK)
        repo.refreshForTimeChange()

        // Reload after a read failure must not restore an old Undo authorization.
        XCTAssertNil(repo.medicationUndo)
        XCTAssertNotNil(coordinator.completionCleanupNotice)

        // 3. Switching to a new session never cancels the newer session's scheduled alarm.
        repo.clearTonight()
        let nextFirst = now
        XCTAssertTrue(repo.setDose1Time(nextFirst).isCommitted)
        XCTAssertNotEqual(repo.activeSessionId, undoTarget.sessionId)
        let newerTarget = nextFirst.addingTimeInterval(180 * 60)
        native.target = newerTarget
        XCTAssertNil(coordinator.completionCleanupNotice)
        guard case .blocked = await coordinator.retryCompletionReminderCleanup() else {
            return XCTFail("Switched session must block prior session cleanup")
        }
        XCTAssertEqual(native.target, newerTarget, "Retry must never cancel a newer session's alarm")
    }
}
