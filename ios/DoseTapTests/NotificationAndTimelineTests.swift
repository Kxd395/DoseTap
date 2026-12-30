//
//  NotificationAndTimelineTests.swift
//  DoseTapTests
//
//  Notification center integration and timeline filtering tests.
//  Extracted from DoseTapTests.swift for maintainability.
//

import SQLite3
import XCTest
@testable import DoseTap
import DoseCore
@preconcurrency import UserNotifications

// MARK: - Notification Center Integration

@MainActor
final class NotificationCenterIntegrationTests: XCTestCase {
    
    private final class RecordingUNNotificationScheduler: NotificationScheduling, @unchecked Sendable {
        let center: UNUserNotificationCenter
        private(set) var cancelled: [String] = []
        
        init(center: UNUserNotificationCenter = .current()) {
            self.center = center
        }
        
        func cancelNotifications(withIdentifiers ids: [String]) {
            cancelled = ids
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
    
    override func setUp() async throws {
        EventStorage.shared.clearAllData()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }
    
    override func tearDown() async throws {
        EventStorage.shared.clearAllData()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }
    
    func test_deleteSession_cancelsPendingUNNotifications() async throws {
        let center = UNUserNotificationCenter.current()
        
        for id in SessionRepository.sessionNotificationIdentifiers {
            let content = UNMutableNotificationContent()
            content.title = "Test"
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
            let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
            try await center.add(request)
        }
        
        let recordingScheduler = RecordingUNNotificationScheduler(center: center)
        let repo = SessionRepository(storage: EventStorage.shared, notificationScheduler: recordingScheduler)
        repo.setDose1Time(Date())
        let sessionDate = repo.currentSessionDateString()
        repo.deleteSession(sessionDate: sessionDate)
        
        let pendingAfter = await pendingIdentifiers(center)
        let remaining = Set(pendingAfter)
        let expected = Set(SessionRepository.sessionNotificationIdentifiers)
        
        XCTAssertEqual(Set(recordingScheduler.cancelled), expected, "deleteSession should cancel canonical identifiers")
        XCTAssertTrue(remaining.isDisjoint(with: expected), "No session identifiers should remain pending")
    }
    
    func test_skipDose_cancelsWakeAlarms() async throws {
        let center = UNUserNotificationCenter.current()
        
        let wakeIds = [
            "dosetap_dose2_alarm",
            "dosetap_dose2_pre_alarm",
            "dosetap_followup_1",
            "dosetap_followup_2",
            "dosetap_followup_3",
        ]
        for id in wakeIds {
            let content = UNMutableNotificationContent()
            content.title = "Wake Alarm"
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 30, repeats: false)
            let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
            try await center.add(request)
        }
        
        let recordingScheduler = RecordingUNNotificationScheduler(center: center)
        let repo = SessionRepository(storage: EventStorage.shared, notificationScheduler: recordingScheduler)
        repo.setDose1Time(Date())
        repo.skipDose2()
        
        let pendingAfter = await pendingIdentifiers(center)
        let remaining = Set(pendingAfter)
        
        XCTAssertTrue(remaining.isDisjoint(with: Set(wakeIds)), "Wake alarms should be cancelled on skip")
        XCTAssertTrue(Set(recordingScheduler.cancelled).isSuperset(of: Set(wakeIds)), "Skip should request cancellation of wake alarms")
    }
    
    private func pendingIdentifiers(_ center: UNUserNotificationCenter) async -> [String] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                continuation.resume(returning: requests.map { $0.identifier })
            }
        }
    }
}

// MARK: - Verified Alarm Scheduling

/// Exercises the medication-alarm boundary without relying on the simulator's
/// global notification center. The fake deliberately supports add failures,
/// silent drops, and re-entrant cancellation so success cannot be inferred from
/// a fire-and-forget API call.
@MainActor
final class AlarmSchedulingTests: XCTestCase {
    private final class InjectedNotificationError: LocalizedError {
        let identifier: String

        init(identifier: String) {
            self.identifier = identifier
        }

        var errorDescription: String? {
            "Injected notification failure for \(identifier)"
        }
    }

    @MainActor
    private final class FakeNotificationCenter: AlarmNotificationCenterClient {
        var authorization: UNAuthorizationStatus = .authorized
        var requestsByIdentifier: [String: UNNotificationRequest] = [:]
        var failingIdentifiers: Set<String> = []
        var remainingFailureCounts: [String: Int] = [:]
        var silentlyDroppedIdentifiers: Set<String> = []
        var onPendingRead: (() async -> Void)?
        var onAdd: ((UNNotificationRequest) -> Void)?
        var onAuthorization: (() async -> Void)?
        var ignoresRemoval = false
        private(set) var removedIdentifiers: [String] = []
        private(set) var categories: Set<UNNotificationCategory> = []

        func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}

        func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
            self.categories = categories
        }

        func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
            authorization == .authorized
                || authorization == .provisional
                || authorization == .ephemeral
        }

        func authorizationStatus() async -> UNAuthorizationStatus {
            let callback = onAuthorization
            onAuthorization = nil
            await callback?()
            return authorization
        }

        func add(_ request: UNNotificationRequest) async throws {
            let callback = onAdd
            callback?(request)
            if let remaining = remainingFailureCounts[request.identifier], remaining > 0 {
                remainingFailureCounts[request.identifier] = remaining - 1
                throw InjectedNotificationError(identifier: request.identifier)
            }
            if failingIdentifiers.contains(request.identifier) {
                throw InjectedNotificationError(identifier: request.identifier)
            }
            guard !silentlyDroppedIdentifiers.contains(request.identifier) else {
                return
            }
            requestsByIdentifier[request.identifier] = request
        }

        func pendingRequests() async -> [UNNotificationRequest] {
            let callback = onPendingRead
            onPendingRead = nil
            let snapshot = Array(requestsByIdentifier.values)
            await callback?()
            return snapshot
        }

        func removePendingRequests(withIdentifiers identifiers: [String]) {
            removedIdentifiers.append(contentsOf: identifiers)
            guard !ignoresRemoval else { return }
            for identifier in identifiers {
                requestsByIdentifier.removeValue(forKey: identifier)
            }
        }

        func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {}
        func deliveredIdentifiers() async -> [String]? { [] }

        func removePending(identifier: String) {
            requestsByIdentifier.removeValue(forKey: identifier)
        }
    }

    @MainActor
    private final class TestEnvironment {
        var now: Date
        var timeZone: TimeZone
        var notificationsEnabled = true
        var activeSessionID: String?
        weak var repository: SessionRepository?

        init(now: Date, timeZone: TimeZone) {
            self.now = now
            self.timeZone = timeZone
        }
    }

    private struct FixedDateProvider: DateProviding, @unchecked Sendable {
        let date: Date

        func now() -> Date { date }
    }

    private var defaultsDomains: [String] = []

    override func tearDown() async throws {
        for domain in defaultsDomains {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        defaultsDomains.removeAll()
    }

    func testExtraDoseReviewCannotSurviveAnEditAtTheSameStoredTimestamp() async throws {
        let (app, _, now) = try makeUndoFixture()
        let repo = app.sessionRepository, coordinator = app.doseCoordinator
        XCTAssertTrue(repo.setDose2Time(now.addingTimeInterval(-2)).isCommitted)
        let review = try XCTUnwrap(coordinator.prepareExtraDoseConfirmation())
        XCTAssertTrue(coordinator.isExtraDoseConfirmationActive(review))
        XCTAssertEqual(sqlite3_exec(repo.storage.db,
            "UPDATE dose_events SET metadata=json_set(COALESCE(metadata,'{}'),'$.time_precision','unknown') WHERE event_type='dose2'",
            nil, nil, nil), SQLITE_OK)
        guard case .blocked = await coordinator.confirmExtraDose(review) else {
            return XCTFail("A precision edit must retire earlier consent")
        }
        XCTAssertFalse(coordinator.isExtraDoseConfirmationActive(review))
        XCTAssertTrue(repo.isDose2TimeUnknown)
        XCTAssertEqual(repo.dose2Time, review.dose2Time)
        XCTAssertFalse(repo.fetchDoseEventsForActiveSession().contains { $0.eventType == "extra_dose" })
    }

    func testMedicationUndoPreservesExtraEvenDuringAlarmCancellation() async throws {
        for duringCancellation in [false, true] {
            let (app, client, now) = try makeUndoFixture()
            let repo = app.sessionRepository, undo = app.undoState, coordinator = app.doseCoordinator
            var original: MedicationUndo?
            if duringCancellation {
                client.onPendingRead = {
                    original = repo.medicationUndo
                    XCTAssertTrue(repo.setDose2Time(now, isEarly: false, isExtraDose: true).isCommitted)
                }
            }
            guard case .needsConfirm(.dose2Record(let review)) = await coordinator.takeDose2() else {
                return XCTFail("Expected a Dose 2 review")
            }
            let occurrence = now.addingTimeInterval(-1)
            _ = await coordinator.confirmDose2(review, occurrence: occurrence)
            if !duringCancellation {
                original = repo.medicationUndo
                XCTAssertTrue(undo.isVisible)
                let extra = try XCTUnwrap(coordinator.prepareExtraDoseConfirmation())
                _ = await coordinator.confirmExtraDose(extra)
            }
            let before = repo.fetchDoseEventsForActiveSession()
            XCTAssertEqual(Set(before.map(\.eventType)), ["dose1", "dose2", "extra_dose"])
            XCTAssertFalse(undo.isVisible)
            XCTAssertNil(undo.currentAction)
            let result = await undo.performUndoResult()
            XCTAssertEqual(result, .noAction)
            let stale = try XCTUnwrap(original)
            XCTAssertFalse(repo.undoMedication(stale).isCommitted)
            XCTAssertFalse(repo.clearDose2().isCommitted, "Direct removal must also protect dependent records")
            let reopened = SessionRepository(storage: repo.storage, notificationScheduler: FakeNotificationScheduler(),
                clock: { now }, timeZoneProvider: { .current })
            XCTAssertEqual(reopened.fetchDoseEventsForActiveSession().sorted { $0.id < $1.id }, before.sorted { $0.id < $1.id })
            XCTAssertEqual(reopened.dose2Time, occurrence)
            XCTAssertTrue(repo.storage.validateActiveDoseStateInvariant().isEmpty)
            XCTAssertTrue(client.requestsByIdentifier.isEmpty)
            XCTAssertFalse(app.alarmService.alarmScheduled)
        }
    }

    func testDose2WakeConfirmationUndoLeavesEditableDiary() async throws {
        let (app, _, _) = try makeUndoFixture()
        let repo = app.sessionRepository
        let night = try XCTUnwrap(repo.activeSessionDate)
        guard case .needsConfirm(.dose2Record(let review)) = await app.doseCoordinator.takeDose2() else {
            return XCTFail("Expected Dose 2 confirmation")
        }
        _ = await app.doseCoordinator.confirmDose2(review, wakeMethod: .natural)
        XCTAssertEqual(try repo.nightOutcomeSnapshot(sessionDate: night).record?.answers.wakeMethod, .natural)
        guard case .success = await app.undoState.performUndoResult() else { return XCTFail("Expected Undo") }
        repo.reload()
        let snapshot = try repo.nightOutcomeSnapshot(sessionDate: night)
        var answers = try XCTUnwrap(snapshot.record?.answers)
        XCTAssertEqual(answers.wakeMethod, .unknown)
        answers.dayType = .dayOff
        XCTAssertTrue(repo.saveNightOutcome(answers, review: snapshot, reason: "").isCommitted)
        XCTAssertNil(repo.dose2Time)
    }

    func testUndoDose2AndSkipRestoreOnlyRemainingReminders() async throws {
        for skip in [false, true] {
            let (app, client, now) = try makeUndoFixture()
            let repo = app.sessionRepository, coordinator = app.doseCoordinator
            let first = try XCTUnwrap(repo.dose1Time)
            let targetTime = now.addingTimeInterval(30 * 60)
            guard case .scheduled = await app.alarmService.scheduleDose2Alarm(at: targetTime, dose1Time: first) else {
                return XCTFail("Expected a verified wake before the outcome")
            }
            if skip {
                _ = await coordinator.skipDose()
            } else {
                guard case .needsConfirm(.dose2Record(let review)) = await coordinator.takeDose2() else {
                    return XCTFail("Expected a Dose 2 review")
                }
                _ = await coordinator.confirmDose2(review)
            }
            XCTAssertTrue(client.requestsByIdentifier.isEmpty)
            let target = try XCTUnwrap(repo.medicationUndo)
            guard case .success = await app.undoState.performUndoResult() else { return XCTFail("Expected undo") }
            XCTAssertNil(repo.dose2Time)
            XCTAssertFalse(repo.dose2Skipped)
            XCTAssertEqual(repo.fetchDoseEventsForActiveSession().map(\.eventType), ["dose1"])
            XCTAssertFalse(repo.undoMedication(target).isCommitted)
            XCTAssertTrue(repo.storage.validateActiveDoseStateInvariant().isEmpty)
            XCTAssertEqual(app.alarmService.targetWakeTime, now.addingTimeInterval(30 * 60))
            XCTAssertTrue(app.alarmService.alarmScheduled)
            XCTAssertTrue(app.alarmService.reminderScheduled)
        }
    }

    func testUndoRejectsSameTimeReplacementAndStaleButton() async throws {
        let (app, client, now) = try makeUndoFixture()
        let repo = app.sessionRepository, undo = app.undoState, coordinator = app.doseCoordinator
        guard case .needsConfirm(.dose2Record(let review)) = await coordinator.takeDose2() else {
            return XCTFail("Expected a Dose 2 review")
        }
        _ = await coordinator.confirmDose2(review)
        let original = try XCTUnwrap(repo.medicationUndo)
        let button = undo.registrationID
        let date = try XCTUnwrap(repo.activeSessionDate)
        XCTAssertTrue(repo.reconcileDose2(sessionDate: date, takenAt: now, amountMg: nil).isCommitted)
        XCTAssertFalse(undo.isVisible)
        XCTAssertFalse(repo.undoMedication(original).isCommitted)
        XCTAssertEqual(repo.dose2Time, now)
        XCTAssertFalse(repo.fetchDoseEventsForActiveSession().contains { $0.id == original.eventID })
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        let snapshot = DeletedEventSnapshot(id: "event", eventType: "water", displayName: "Water", timestamp: now)
        undo.register(.deleteEvent(snapshot: snapshot))
        let result = await undo.performUndoResult(expected: button)
        XCTAssertEqual(result, .noAction)
        XCTAssertEqual(undo.currentAction, .deleteEvent(snapshot: snapshot))
        undo.dismiss()
        let dismissed = await undo.performUndoResult()
        XCTAssertEqual(dismissed, .noAction)
    }

    func testUndoRechecksDurableRevisionEvenWithoutRepositoryNotification() throws {
        for statement in [
            "UPDATE dose_events SET metadata = '{\"reason\":\"changed\"}' WHERE event_type = 'dose2'",
            "UPDATE dose_events SET id = 'replacement' WHERE event_type = 'dose2'",
            "UPDATE dose_events SET is_hazard = 1 WHERE event_type = 'dose2'",
            "UPDATE current_session SET session_id = 'different'",
            "UPDATE current_session SET dose2_time = NULL",
            "INSERT INTO dose_events (id, session_id, session_date, timestamp, event_type) SELECT 'late', NULL, session_date, dose2_time, 'Dose 3' FROM current_session",
            "ALTER TABLE dose_events RENAME TO unavailable"
        ] {
            let (app, _, now) = try makeUndoFixture()
            let repo = app.sessionRepository
            XCTAssertTrue(repo.setDose2Time(now).isCommitted)
            let target = try XCTUnwrap(repo.medicationUndo)
            XCTAssertEqual(sqlite3_exec(repo.storage.db, statement, nil, nil, nil), SQLITE_OK)
            XCTAssertFalse(repo.undoMedication(target).isCommitted, statement)
            XCTAssertEqual(repo.dose2Time, now)
            if !statement.contains("RENAME") {
                XCTAssertTrue(repo.storage.fetchDoseEvents(sessionId: target.sessionId, sessionDate: target.sessionDate)
                    .contains { $0.eventType == "dose2" })
            }
        }
    }

    func testDose1ReviewUndoRequiresTheOriginalEventEvenAtTheSameTime() async throws {
        for replace in [false, true] {
            let (app, _, _) = try makeUndoFixture()
            let repo = app.sessionRepository
            let first = try XCTUnwrap(repo.medicationUndo)
            let time = try XCTUnwrap(repo.dose1Time)
            if replace {
                XCTAssertTrue(repo.reconcileDose1(sessionDate: first.sessionDate, takenAt: time, amountMg: nil).isCommitted)
            }
            let result = await app.doseCoordinator.undoRecentDose1(first)
            let events = repo.storage.fetchDoseEvents(sessionId: first.sessionId, sessionDate: first.sessionDate)
            if replace {
                if case .success = result { XCTFail("A stale review cannot undo the replacement") }
                XCTAssertEqual(events.map(\.eventType), ["dose1"])
                XCTAssertNotEqual(events.first?.id, first.eventID)
                XCTAssertEqual(repo.storage.loadCurrentSessionState().dose1Time, time)
            } else {
                guard case .success = result else { return XCTFail("Expected the original Dose 1 to be undone") }
                XCTAssertTrue(events.isEmpty)
                XCTAssertNil(repo.storage.loadCurrentSessionState().dose1Time)
            }
        }
    }

    func testDose1UndoRejectsDependentSkipAndSessionClosure() throws {
        let (app, _, _) = try makeUndoFixture()
        let repo = app.sessionRepository
        let first = try XCTUnwrap(repo.medicationUndo)
        XCTAssertTrue(repo.skipDose2().isCommitted)
        let skip = try XCTUnwrap(repo.medicationUndo)
        XCTAssertFalse(repo.undoMedication(first).isCommitted)
        XCTAssertTrue(repo.dose2Skipped)
        repo.completeCheckIn()
        XCTAssertFalse(repo.undoMedication(skip).isCommitted)
        XCTAssertTrue(repo.storage.loadCurrentSessionState().dose2Skipped)
    }

    func testUndoInvalidatedByRestoreEvenWhenEventIDsAreIdentical() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storage = EventStorage(dbPath: dir.appendingPathComponent("undo.sqlite").path)
        let (app, _, _) = try makeUndoFixture(storage: storage)
        _ = await app.doseCoordinator.skipDose()
        let target = try XCTUnwrap(app.sessionRepository.medicationUndo)
        let backup = dir.appendingPathComponent("undo.dosetapbackup")
        let passphrase = UUID().uuidString
        _ = try storage.createEncryptedBackup(passphrase: passphrase, to: backup)
        _ = try storage.restoreEncryptedBackup(from: backup, passphrase: passphrase)
        app.sessionRepository.reload()
        XCTAssertFalse(app.undoState.isVisible)
        XCTAssertFalse(storage.undoMedication(target).isCommitted)
        XCTAssertTrue(app.sessionRepository.dose2Skipped)
        XCTAssertTrue(app.sessionRepository.fetchDoseEventsForActiveSession().contains { $0.id == target.eventID })
    }

    func testDelayedSkipDoesNotReplaceNewUndo() async throws {
        let (app, client, now) = try makeUndoFixture()
        let undo = app.undoState
        let action = UndoableAction.deleteEvent(snapshot: .init(id: "water", eventType: "water", displayName: "Water", timestamp: now))
        client.onPendingRead = { undo.register(action) }
        _ = await app.doseCoordinator.skipDose()
        XCTAssertEqual(undo.currentAction, action)
        undo.onUndo = { received, target, alarm in received == action && target == nil && alarm == nil }
        let result = await undo.performUndoResult()
        XCTAssertEqual(result, .success(action: action))
        XCTAssertTrue(app.sessionRepository.dose2Skipped)
    }

    func testFailedSkipUndoDoesNotRearmRemindersOrReportSuccess() async throws {
        let (app, client, _) = try makeUndoFixture()
        _ = await app.doseCoordinator.skipDose()
        let repo = app.sessionRepository, target = try XCTUnwrap(app.sessionRepository.medicationUndo)
        repo.storage.medicationFaultInjector = { $0 == .commit ? .init(code: .io, detail: "Injected") : nil }
        let result = await app.undoState.performUndoResult()
        XCTAssertEqual(result, .noAction)
        XCTAssertNotNil(app.undoState.failureBannerMessage)
        XCTAssertTrue(repo.storage.loadCurrentSessionState().dose2Skipped)
        XCTAssertTrue(repo.fetchDoseEventsForActiveSession().contains { $0.id == target.eventID })
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
    }

    func testSnoozeUndoRestoresOriginalAlarmAndCount() async throws {
        let (app, _, now) = try makeUndoFixture()
        let target = now.addingTimeInterval(30 * 60)
        let first = try XCTUnwrap(app.sessionRepository.dose1Time)
        guard case .scheduled = await app.alarmService.scheduleDose2Alarm(at: target, dose1Time: first),
              case .success = await app.doseCoordinator.snooze() else { return XCTFail("Expected a snoozed alarm") }
        XCTAssertEqual(app.sessionRepository.snoozeCount, 1)
        guard case .success = await app.undoState.performUndoResult() else { return XCTFail("Expected snooze undo") }
        XCTAssertEqual(app.sessionRepository.snoozeCount, 0)
        XCTAssertEqual(app.alarmService.targetWakeTime, target)
        XCTAssertTrue(app.sessionRepository.storage.validateActiveDoseStateInvariant().isEmpty)
    }

    private func snoozedFixture(_ defaults: UserDefaults) async throws -> (UndoFixture, FakeNotificationCenter, Date, MedicationUndo) {
        let (app, client, now) = try makeUndoFixture(defaults: defaults)
        let original = now.addingTimeInterval(30 * 60)
        let first = try XCTUnwrap(app.sessionRepository.dose1Time)
        guard case .scheduled = await app.alarmService.scheduleDose2Alarm(at: original, dose1Time: first),
              case .scheduled = await app.alarmService.scheduleDose2Reminders(dose1Time: first),
              case .success = await app.doseCoordinator.snooze() else {
            XCTFail("Unable to snooze")
            throw InjectedNotificationError(identifier: "fixture")
        }
        return (app, client, original, try XCTUnwrap(app.sessionRepository.medicationUndo))
    }

    func testInterruptedOutcomeUndoRestoresOnlyAfterTheLedgerReversalCommitted() async throws {
        for skip in [false, true] {
            for committed in [false, true] {
                let defaults = makeDefaults()
                let (app, client, original, _) = try await snoozedFixture(defaults)
                let repo = app.sessionRepository
                let alarm = app.alarmService
                let predecessor = repo.checkedActiveDoseEvents
                let prior = try XCTUnwrap(alarm.captureOutcomeReminder(in: repo))
                if skip { _ = await app.doseCoordinator.skipDose() }
                else {
                    guard case .needsConfirm(.dose2Record(let review)) = await app.doseCoordinator.takeDose2() else {
                        return XCTFail("Expected Dose 2 review")
                    }
                    _ = await app.doseCoordinator.confirmDose2(review, wakeMethod: .natural)
                }
                let target = try XCTUnwrap(repo.medicationUndo)
                let completed = repo.checkedActiveDoseEvents
                let key = "alarmService_schedule_v1"
                XCTAssertNil(defaults.data(forKey: key))
                var intentBeforeCommit: Data?
                repo.storage.medicationFaultInjector = { point in
                    guard point == .commit else { return nil }
                    intentBeforeCommit = defaults.data(forKey: key)
                    return committed ? nil : .init(code: .io, detail: "Injected")
                }
                XCTAssertEqual(alarm.commitOutcomeUndo(target, prior: prior, in: repo), committed)
                repo.storage.medicationFaultInjector = nil
                let intent = try XCTUnwrap(intentBeforeCommit)
                if !committed {
                    XCTAssertNil(defaults.data(forKey: key), "A rejected Undo must discard its pending recovery")
                }
                // Simulate process death immediately before or after the SQLite commit.
                defaults.set(intent, forKey: key)
                app.clock.now = original.addingTimeInterval(60)
                let fresh = makeService(client: client, environment: app.clock, defaults: defaults)
                XCTAssertNil(fresh.targetWakeTime, "A pending reversal alone cannot authorize a wake")
                let reopened = SessionRepository(storage: repo.storage, notificationScheduler: FakeNotificationScheduler(),
                    clock: { app.clock.now }, timeZoneProvider: { .current })
                let expected = committed ? original.addingTimeInterval(600) : nil
                for _ in 0..<2 {
                    fresh.checkForDueAlarm(now: app.clock.now, repository: reopened)
                    let report = await fresh.reconcileSession(reopened, reason: .appActive)
                    XCTAssertNil(report.wakeResult.failure)
                    XCTAssertEqual(fresh.targetWakeTime, expected)
                    XCTAssertEqual(fresh.snoozeCount, committed ? 1 : 0)
                    XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm],
                                   expected?.timeIntervalSince1970)
                    XCTAssertEqual(reopened.checkedActiveDoseEvents, committed ? predecessor : completed)
                }
            }
        }
    }

    func testOutcomeUndoRestoresSnoozedWakeAcrossOriginalDeadlineAndRestart() async throws {
        for skip in [false, true] {
            for watch in [false, true] {
                for afterOriginal in [false, true] {
                    let defaults = makeDefaults()
                    let (app, client, original, token) = try await snoozedFixture(defaults)
                    let repo = app.sessionRepository, alarm = app.alarmService, coordinator = app.doseCoordinator
                    let desired = original.addingTimeInterval(600)
                    let before = repo.checkedActiveDoseEvents
                    if afterOriginal { app.clock.now = original.addingTimeInterval(60) }
                    if watch {
                        let command = WatchCommand(kind: skip ? .skipDose2 : .confirmDose2, issuedAt: app.clock.now,
                            expectation: .init(sessionId: repo.activeSessionId, dose1Time: repo.dose1Time, snoozeCount: 1),
                            payload: skip ? .skipDose2(userConfirmed: true) : .dose2(wakeMethod: .natural))
                        if skip { _ = await coordinator.skipDose2FromWatch(command) }
                        else { _ = await coordinator.recordDose2FromWatch(command) }
                    } else if skip {
                        _ = await coordinator.skipDose()
                    } else {
                        guard case .needsConfirm(.dose2Record(let review)) = await coordinator.takeDose2() else {
                            return XCTFail("Expected Dose 2 review")
                        }
                        _ = await coordinator.confirmDose2(review, wakeMethod: .natural)
                    }
                    XCTAssertEqual(repo.dose2Skipped, skip)
                    XCTAssertEqual(repo.dose2Time != nil, !skip)
                    XCTAssertTrue(client.requestsByIdentifier.isEmpty)
                    for count in [1, 2] {
                        if count == 2 {
                            guard case .success = await coordinator.snooze() else { return XCTFail("Second snooze") }
                            XCTAssertEqual(alarm.targetWakeTime, desired.addingTimeInterval(600))
                            XCTAssertEqual(repo.snoozeCount, 2)
                            XCTAssertEqual(alarm.snoozeCount, 2)
                        }
                        let button = app.undoState.registrationID
                        guard case .success = await app.undoState.performUndoResult(expected: button) else {
                            return XCTFail("Expected Undo")
                        }
                        let repeated = await app.undoState.performUndoResult(expected: button)
                        XCTAssertEqual(repeated, .noAction)
                        XCTAssertNil(app.undoState.failureBannerMessage)
                        XCTAssertEqual(repo.checkedActiveDoseEvents, before)
                        XCTAssertEqual(repo.storage.loadCurrentSessionState().snoozeCount, 1)
                        XCTAssertEqual(repo.snoozeCount, 1)
                        XCTAssertEqual(alarm.snoozeCount, 1)
                        XCTAssertEqual(alarm.targetWakeTime, desired)
                        XCTAssertTrue(alarm.alarmScheduled && alarm.reminderScheduled)
                        XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], desired.timeIntervalSince1970)
                        let fresh = makeService(client: client, environment: app.clock, defaults: defaults)
                        XCTAssertEqual(fresh.targetWakeTime, desired)
                        XCTAssertEqual(fresh.snoozeCount, 1)
                        let reopened = SessionRepository(storage: repo.storage, notificationScheduler: FakeNotificationScheduler(),
                            clock: { app.clock.now }, timeZoneProvider: { .current })
                        let report = await fresh.reconcileSession(reopened, reason: .appActive)
                        XCTAssertNil(report.wakeResult.failure)
                        XCTAssertEqual(reopened.checkedActiveDoseEvents, before)
                        XCTAssertEqual(reopened.snoozeCount, fresh.snoozeCount)
                        XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], desired.timeIntervalSince1970)
                        let decoder = JSONDecoder()
                        decoder.dateDecodingStrategy = .millisecondsSince1970
                        let data = try XCTUnwrap(defaults.data(forKey: "alarmService_schedule_v1"))
                        let schedule = try decoder.decode(PersistedAlarmSchedule.self, from: data)
                        XCTAssertEqual(schedule.snoozeLink?.eventID, token.eventID)
                        XCTAssertEqual(schedule.snoozeLink?.sessionID, token.sessionId)
                        XCTAssertEqual(schedule.snoozeLink?.priorDeadline, original)
                    }
                }
            }
        }
    }

    func testOutcomeUndoNeverInventsAWakeOrOverridesANewerDecision() async throws {
        enum Scenario: CaseIterable { case off, acknowledged, stoppedLater, expired, replacement, changedFirst, missingProof }
        for scenario in Scenario.allCases {
            let defaults = makeDefaults()
            let (app, client, original, token) = try await snoozedFixture(defaults)
            let repo = app.sessionRepository, alarm = app.alarmService
            switch scenario {
            case .off:
                _ = await alarm.disableDose2Reminders(sessionId: token.sessionId, activeSessionId: { repo.activeSessionId })
            case .acknowledged: alarm.acknowledgeAlarm()
            case .missingProof: alarm.cancelWakeAlarms()
            case .changedFirst:
                let first = try XCTUnwrap(repo.dose1Time)
                XCTAssertTrue(repo.reconcileDose1(sessionDate: token.sessionDate, takenAt: first, amountMg: nil).isCommitted)
            default: break
            }
            _ = await app.doseCoordinator.skipDose()
            switch scenario {
            case .stoppedLater: alarm.stopRinging()
            case .expired: app.clock.now = original.addingTimeInterval(600)
            case .replacement:
                XCTAssertTrue(repo.deleteSession(sessionDate: token.sessionDate))
                XCTAssertTrue(repo.setDose1Time(original.addingTimeInterval(-195 * 60)).isCommitted)
                XCTAssertNotEqual(repo.activeSessionId, token.sessionId)
            default: break
            }
            let result = await app.undoState.performUndoResult()
            if scenario == .replacement { XCTAssertEqual(result, .noAction) }
            else {
                guard case .success = result else { return XCTFail("Medication Undo failed") }
                XCTAssertFalse(repo.dose2Skipped)
                XCTAssertEqual(repo.snoozeCount, 1)
                if scenario == .off { XCTAssertTrue(alarm.dose2RemindersDisabled(sessionId: token.sessionId)) }
                else { XCTAssertNotNil(app.undoState.failureBannerMessage, "\(scenario)") }
            }
            XCTAssertFalse(alarm.alarmScheduled)
            let fresh = makeService(client: client, environment: app.clock, defaults: defaults)
            _ = await fresh.reconcileSession(repo, reason: .appActive)
            XCTAssertFalse(fresh.alarmScheduled)
            XCTAssertNil(fresh.targetWakeTime, "\(scenario)")
            XCTAssertTrue(wakeNotificationDeadlines(client).isEmpty)
            if scenario == .expired { XCTAssertFalse(pendingReminderIDs(client).isEmpty) }
        }
    }

    func testOutcomeUndoRetryKeepsExactSnoozeAndRejectsReentrantSnooze() async throws {
        let defaults = makeDefaults()
        let (app, client, original, _) = try await snoozedFixture(defaults)
        let repo = app.sessionRepository, before = repo.checkedActiveDoseEvents
        _ = await app.doseCoordinator.skipDose()
        client.onPendingRead = {
            guard case .blocked = await app.doseCoordinator.snooze(surface: .watch) else {
                return XCTFail("A concurrent snooze cannot take over the Undo receipt")
            }
            XCTAssertEqual(repo.checkedActiveDoseEvents, before)
        }
        client.authorization = .denied
        _ = await app.undoState.performUndoResult()
        XCTAssertNotNil(app.undoState.failureBannerMessage)
        XCTAssertNotNil(app.alarmService.lastSchedulingError)
        XCTAssertFalse(app.alarmService.alarmScheduled)
        client.authorization = .authorized
        let fresh = makeService(client: client, environment: app.clock, defaults: defaults)
        let report = await fresh.reconcileSession(repo, reason: .manualRetry)
        XCTAssertNil(report.wakeResult.failure)
        XCTAssertEqual(fresh.snoozeCount, 1)
        XCTAssertEqual(repo.checkedActiveDoseEvents, before)
        XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm],
                       original.addingTimeInterval(600).timeIntervalSince1970)
    }

    func testSnoozeUndoCommitFailureDoesNotMoveTheAlarmEvenOnRestart() async throws {
        let defaults = makeDefaults()
        let (app, client, original, token) = try await snoozedFixture(defaults)
        let repo = app.sessionRepository
        let deadlines = wakeNotificationDeadlines(client)
        let snoozed = original.addingTimeInterval(600)
        XCTAssertEqual(deadlines[AlarmService.NotificationID.dose2Alarm], snoozed.timeIntervalSince1970)
        repo.storage.medicationFaultInjector = { $0 == .commit ? .init(code: .io, detail: "Injected") : nil }
        let result = await app.undoState.performUndoResult()
        XCTAssertEqual(result, .noAction)
        XCTAssertNotNil(app.undoState.failureBannerMessage)
        XCTAssertEqual(repo.snoozeCount, 1)
        XCTAssertEqual(repo.storage.loadCurrentSessionState().snoozeCount, 1)
        XCTAssertTrue(repo.fetchDoseEventsForActiveSession().contains { $0.id == token.eventID })
        XCTAssertEqual(app.alarmService.snoozeCount, 1)
        XCTAssertEqual(app.alarmService.targetWakeTime, snoozed)
        XCTAssertEqual(wakeNotificationDeadlines(client), deadlines)
        let fresh = makeService(client: client, environment: makeEnvironment(), defaults: defaults)
        XCTAssertEqual(fresh.targetWakeTime, snoozed)
        XCTAssertEqual(fresh.snoozeCount, 1)
    }

    func testInterruptedSnoozeUndoUsesTheCommittedEventSetAndNeverRepeatsTheWrite() async throws {
        for committed in [false, true] {
            let defaults = makeDefaults()
            let (app, client, original, token) = try await snoozedFixture(defaults)
            let repo = app.sessionRepository
            XCTAssertTrue(app.alarmService.stageSnoozeUndo(token, in: repo))
            if committed { XCTAssertTrue(repo.undoMedication(token).isCommitted) }
            let environment = TestEnvironment(now: original.addingTimeInterval(-1800), timeZone: .current)
            let fresh = makeService(client: client, environment: environment, defaults: defaults)
            let desired = committed ? original : original.addingTimeInterval(600)
            let events = repo.checkedActiveDoseEvents
            XCTAssertNil(fresh.targetWakeTime)
            for _ in 0..<2 {
                fresh.checkForDueAlarm(now: environment.now, repository: repo)
                XCTAssertFalse(fresh.isAlarmRinging)
                assertWindowWarnings(client, first: try XCTUnwrap(repo.dose1Time))
                let report = await fresh.reconcileSession(repo, reason: .appActive)
                XCTAssertNil(report.wakeResult.failure)
                XCTAssertEqual(repo.checkedActiveDoseEvents, events)
                assertWindowWarnings(client, first: try XCTUnwrap(repo.dose1Time))
                XCTAssertEqual(fresh.targetWakeTime, desired)
                XCTAssertEqual(fresh.snoozeCount, committed ? 0 : 1)
                XCTAssertEqual(repo.snoozeCount, fresh.snoozeCount)
                XCTAssertEqual(repo.fetchDoseEventsForActiveSession().contains { $0.id == token.eventID }, !committed)
                XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], desired.timeIntervalSince1970)
            }
        }
    }

    private func assertWindowWarnings(_ client: FakeNotificationCenter, first: Date,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let ids = AlarmService.NotificationID.self
        let deadlines = notificationDeadlines(client.requestsByIdentifier)
        XCTAssertEqual(pendingReminderIDs(client), [ids.windowWarning15, ids.windowWarning5], file: file, line: line)
        XCTAssertEqual(deadlines[ids.windowWarning15], first.addingTimeInterval(225 * 60).timeIntervalSince1970, file: file, line: line)
        XCTAssertEqual(deadlines[ids.windowWarning5], first.addingTimeInterval(235 * 60).timeIntervalSince1970, file: file, line: line)
    }

    func testWarmSnoozeUndoDefersForegroundCleanupUntilReloadAndReconciliation() async throws {
        let (app, client, original, _) = try await snoozedFixture(makeDefaults())
        let repo = app.sessionRepository, alarm = app.alarmService
        let db = try XCTUnwrap(repo.storage.db)
        let first = try XCTUnwrap(repo.dose1Time)
        let pending = notificationDeadlines(client.requestsByIdentifier)
        repo.storage.medicationFaultInjector = { point in
            if point == .commit {
                sqlite3_set_authorizer(db, { _, action, table, _, _, _ in
                    action == SQLITE_READ && table.map { String(cString: $0) } == "dose_events" ? SQLITE_DENY : SQLITE_OK
                }, nil)
            }
            return nil
        }
        let undo = await app.undoState.performUndoResult()
        sqlite3_set_authorizer(db, nil, nil)
        repo.storage.medicationFaultInjector = nil
        guard case .success = undo else { return XCTFail("The SQLite reversal should have committed") }
        XCTAssertTrue(repo.lastStorageReadFailed)
        XCTAssertNotNil(app.undoState.failureBannerMessage)
        repo.refreshForTimeChange()
        XCTAssertEqual(repo.snoozeCount, 0)
        alarm.checkForDueAlarm(now: app.clock.now, repository: repo)
        XCTAssertEqual(notificationDeadlines(client.requestsByIdentifier), pending)
        XCTAssertFalse(alarm.isAlarmRinging)
        let report = await alarm.reconcileSession(repo, reason: .appActive)
        XCTAssertNil(report.wakeResult.failure)
        XCTAssertEqual(alarm.snoozeCount, 0)
        XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], original.timeIntervalSince1970)
        assertWindowWarnings(client, first: first)
    }

    func testPendingSnoozeUndoDefersOnReadFailureButRejectsSameTimeReplacement() async throws {
        let defaults = makeDefaults()
        let (app, client, _, token) = try await snoozedFixture(defaults)
        let repo = app.sessionRepository, first = try XCTUnwrap(repo.dose1Time)
        XCTAssertTrue(app.alarmService.stageSnoozeUndo(token, in: repo))
        XCTAssertTrue(repo.undoMedication(token).isCommitted)
        let fresh = makeService(client: client, environment: app.clock, defaults: defaults)
        let before = notificationDeadlines(client.requestsByIdentifier)
        let db = try XCTUnwrap(repo.storage.db)
        XCTAssertEqual(sqlite3_set_authorizer(db, { _, action, table, _, _, _ in
            action == SQLITE_READ && table.map { String(cString: $0) } == "dose_events" ? SQLITE_DENY : SQLITE_OK
        }, nil), SQLITE_OK)
        fresh.checkForDueAlarm(now: app.clock.now, repository: repo)
        let blocked = await fresh.reconcileSession(repo, reason: .appActive)
        XCTAssertNotNil(blocked.wakeResult.failure)
        XCTAssertEqual(notificationDeadlines(client.requestsByIdentifier), before)
        sqlite3_set_authorizer(db, nil, nil)
        repo.reload()
        XCTAssertTrue(repo.reconcileDose1(sessionDate: token.sessionDate, takenAt: first, amountMg: nil).isCommitted)
        let stale = await fresh.reconcileSession(repo, reason: .appActive)
        XCTAssertNotNil(stale.wakeResult.failure)
        XCTAssertNil(fresh.targetWakeTime)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(defaults.data(forKey: "alarmService_schedule_v1"))
    }

    func testOutcomeUndoRetryAfterTransientLedgerReadUsesSameServiceAndOnlyLiveIntent() async throws {
        enum Retry: CaseIterable { case beforeOriginal, afterOriginal, expired, disabled, replaced }
        for skip in [false, true] {
            for retry in Retry.allCases {
                let (app, client, original, token) = try await snoozedFixture(makeDefaults())
                let repo = app.sessionRepository, alarm = app.alarmService
                let first = try XCTUnwrap(repo.dose1Time)
                let events = repo.checkedActiveDoseEvents
                let prior = try XCTUnwrap(alarm.captureOutcomeReminder(in: repo))
                if skip { _ = await app.doseCoordinator.skipDose() }
                else {
                    guard case .needsConfirm(.dose2Record(let review)) = await app.doseCoordinator.takeDose2() else {
                        return XCTFail("Expected Dose 2 review")
                    }
                    _ = await app.doseCoordinator.confirmDose2(review)
                }
                let outcome = try XCTUnwrap(repo.medicationUndo)
                XCTAssertTrue(alarm.commitOutcomeUndo(outcome, prior: prior, in: repo))
                let db = try XCTUnwrap(repo.storage.db)
                XCTAssertEqual(sqlite3_set_authorizer(db, { _, action, table, column, _, _ in
                    action == SQLITE_READ && table.map { String(cString: $0) } == "dose_events"
                        && column.map { String(cString: $0) } == "metadata" ? SQLITE_DENY : SQLITE_OK
                }, nil), SQLITE_OK)
                let warning = await alarm.restoreOutcomeReminder(prior, for: outcome, in: repo)
                XCTAssertNotNil(warning)
                XCTAssertTrue(repo.lastStorageReadFailed)
                let unreadable = await alarm.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
                XCTAssertNotNil(unreadable.wakeResult.failure)
                XCTAssertNil(alarm.targetWakeTime)
                XCTAssertTrue(client.requestsByIdentifier.isEmpty)
                sqlite3_set_authorizer(db, nil, nil)
                repo.refreshForTimeChange()
                XCTAssertEqual(repo.checkedActiveDoseEvents, events)
                let desired = original.addingTimeInterval(600)
                switch retry {
                case .beforeOriginal: break
                case .afterOriginal: app.clock.now = original.addingTimeInterval(60)
                case .expired: app.clock.now = desired
                case .disabled:
                    _ = await alarm.disableDose2Reminders(sessionId: token.sessionId, activeSessionId: { repo.activeSessionId })
                case .replaced:
                    XCTAssertTrue(repo.reconcileDose1(sessionDate: token.sessionDate, takenAt: first, amountMg: nil).isCommitted)
                }
                let beforeRetry = repo.checkedActiveDoseEvents
                for _ in 0..<2 {
                    alarm.checkForDueAlarm(now: app.clock.now, repository: repo)
                    let report = await alarm.reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
                    if retry == .beforeOriginal || retry == .afterOriginal {
                        guard case .scheduled = report.wakeResult else { return XCTFail("Retry lost the verified snooze") }
                        XCTAssertEqual(alarm.targetWakeTime, desired)
                        XCTAssertEqual(alarm.snoozeCount, 1)
                        XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], desired.timeIntervalSince1970)
                        assertWindowWarnings(client, first: first)
                    } else {
                        XCTAssertFalse(alarm.alarmScheduled)
                        XCTAssertTrue(wakeNotificationDeadlines(client).isEmpty)
                    }
                    XCTAssertEqual(repo.checkedActiveDoseEvents, beforeRetry)
                    XCTAssertEqual(repo.snoozeCount, 1)
                }
            }
        }
    }

    private func checkEditedAlarm(_ app: UndoFixture, client: FakeNotificationCenter, defaults: UserDefaults,
                                  first: Date, deadline: Date, count: Int) async throws {
        let repo = app.sessionRepository, events = repo.checkedActiveDoseEvents
        for restart in [false, true] {
            if restart { repo.reload() }
            let alarm = restart ? makeService(client: client, environment: app.clock, defaults: defaults) : app.alarmService
            for _ in 0..<2 {
                assertWindowWarnings(client, first: first)
                alarm.checkForDueAlarm(now: app.clock.now, repository: repo)
                assertWindowWarnings(client, first: first)
                XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], deadline.timeIntervalSince1970)
                let report = await alarm.reconcileSession(repo, reason: .appActive)
                XCTAssertNil(report.wakeResult.failure)
                XCTAssertNil(report.reminderResult.failure)
                XCTAssertTrue(alarm.alarmScheduled && alarm.reminderScheduled)
                XCTAssertEqual(alarm.targetWakeTime, deadline)
                XCTAssertEqual(alarm.snoozeCount, count)
                XCTAssertEqual(repo.snoozeCount, count)
                XCTAssertTrue(alarm.canStartSnooze(in: repo))
                XCTAssertEqual(repo.checkedActiveDoseEvents, events)
                XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], deadline.timeIntervalSince1970)
                assertWindowWarnings(client, first: first)
            }
        }
    }

    func testSameTimeDose1EditAfterOutcomeUndoRebindsOnlyTheReviewedRevision() async throws {
        for history in [false, true] {
            let defaults = makeDefaults()
            let (app, client, now) = try makeUndoFixture(defaults: defaults)
            let repo = app.sessionRepository, alarm = app.alarmService
            let first = try XCTUnwrap(repo.dose1Time), deadline = now.addingTimeInterval(1800)
            _ = await alarm.scheduleDose2Alarm(at: deadline, dose1Time: first)
            _ = await app.doseCoordinator.skipDose()
            guard case .success = await app.undoState.performUndoResult() else { return XCTFail("Expected skip Undo") }
            XCTAssertTrue(alarm.alarmScheduled)
            let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
            let oldID = try XCTUnwrap(review.events.first { $0.eventType == "dose1" }?.id)
            let result: DoseActionCoordinator.ActionResult
            if history {
                let change = HistoryDoseChange(eventType: "dose1", timestamp: first, replacingEventID: oldID, reason: "Reviewed time")
                result = await app.doseCoordinator.saveHistoryDoseChange(change, review: review, confirmed: true, warningConfirmed: true)
            } else {
                let plan = NightDoseEditPlan(dose1: .taken(at: first, approximate: false, amountMg: 3750),
                                             dose2: .unrecorded, reason: "Added amount")
                result = await app.doseCoordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight_editor", source: "test")
            }
            guard case .success = result else { return XCTFail("Edit failed \(result)") }
            XCTAssertFalse(repo.checkedActiveDoseEvents.contains { $0.id == oldID })
            XCTAssertTrue(alarm.canStartSnooze(in: repo))
            try await checkEditedAlarm(app, client: client, defaults: defaults, first: first, deadline: deadline, count: 0)
            // Equal timestamps alone must never confer ownership on another replacement.
            XCTAssertTrue(repo.reconcileDose1(sessionDate: review.sessionDate, takenAt: first, amountMg: nil).isCommitted)
            alarm.checkForDueAlarm(now: now, repository: repo)
            XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        }
    }

    func testAmountOnlyRevisionKeepsSnoozedDeadlineAndBothWindowWarningsUnlessDisabled() async throws {
        for (offset, disabled) in [(-60, false), (60, false), (60, true), (660, false)] {
            let defaults = makeDefaults()
            let (app, client, original, token) = try await snoozedFixture(defaults)
            let repo = app.sessionRepository, alarm = app.alarmService
            app.clock.now = original.addingTimeInterval(Double(offset))
            if disabled {
                _ = await alarm.disableDose2Reminders(sessionId: token.sessionId, activeSessionId: { repo.activeSessionId })
            }
            let first = try XCTUnwrap(repo.dose1Time)
            let review = try repo.historySnapshot(sessionDate: token.sessionDate)
            let plan = NightDoseEditPlan(dose1: .taken(at: first, approximate: false, amountMg: 3750),
                                         dose2: .unrecorded, reason: "Corrected amount only")
            let result = await app.doseCoordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight_editor", source: "test")
            XCTAssertEqual(repo.dose1Time, first)
            XCTAssertTrue(repo.checkedActiveDoseEvents.contains { $0.id == token.eventID })
            if offset > 600 {
                guard case .attentionRequired = result else { return XCTFail("Expected expired alarm warning") }
                for service in [alarm, makeService(client: client, environment: app.clock, defaults: defaults)] {
                    service.checkForDueAlarm(now: app.clock.now, repository: repo)
                    _ = await service.reconcileSession(repo, reason: .appActive)
                    XCTAssertTrue(wakeNotificationDeadlines(client).isEmpty)
                    assertWindowWarnings(client, first: first)
                }
                continue
            }
            guard case .success = result else { return XCTFail("Edit failed \(result)") }
            if disabled {
                _ = await alarm.reconcileSession(repo, reason: .appActive)
                XCTAssertTrue(client.requestsByIdentifier.isEmpty)
                XCTAssertTrue(alarm.dose2RemindersDisabled(sessionId: token.sessionId))
            } else {
                try await checkEditedAlarm(app, client: client, defaults: defaults, first: first,
                                           deadline: original.addingTimeInterval(600), count: 1)
            }
        }
    }

    func testSnoozeUndoAfterTimeCorrectionKeepsPriorDepthAndRejectsReplacedSnooze() async throws {
        for depth in [1, 2] {
            let defaults = makeDefaults()
            let (app, client, original, token) = try await snoozedFixture(defaults)
            let repo = app.sessionRepository, alarm = app.alarmService
            if depth == 2 {
                guard case .success = await app.doseCoordinator.snooze() else { return XCTFail("Expected second snooze") }
            }
            let first = try XCTUnwrap(repo.dose1Time).addingTimeInterval(300)
            let review = try repo.historySnapshot(sessionDate: token.sessionDate)
            let plan = NightDoseEditPlan(dose1: .taken(at: first, approximate: false, amountMg: nil),
                                         dose2: .unrecorded, reason: "Corrected first time")
            let result = await app.doseCoordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight_editor", source: "test")
            guard case .success = result else { return XCTFail("Edit failed \(result)") }
            let deadline = original.addingTimeInterval(300)
            XCTAssertEqual(alarm.targetWakeTime, deadline)
            XCTAssertFalse(alarm.canOfferSnoozeUndo)
            app.clock.now = original
            for _ in 0..<2 {
                guard case .success = await app.doseCoordinator.snooze() else { return XCTFail("Expected snooze after correction") }
                XCTAssertEqual(alarm.targetWakeTime, deadline.addingTimeInterval(600))
                XCTAssertEqual(repo.snoozeCount, depth + 1)
                guard case .success = await app.undoState.performUndoResult() else { return XCTFail("Expected snooze Undo") }
                XCTAssertNil(app.undoState.failureBannerMessage)
                try await checkEditedAlarm(app, client: client, defaults: defaults, first: first, deadline: deadline, count: depth)
            }
            XCTAssertEqual(sqlite3_exec(repo.storage.db, """
                UPDATE dose_events SET id='replacement' WHERE rowid=(SELECT MIN(rowid) FROM dose_events WHERE event_type='snooze')
                """, nil, nil, nil), SQLITE_OK)
            repo.reload()
            alarm.checkForDueAlarm(now: app.clock.now, repository: repo)
            XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        }
    }

    func testWakeScheduleVerificationDoesNotBreakSnoozeUndo() async throws {
        let (app, client, original, _) = try await snoozedFixture(makeDefaults())
        let report = await app.alarmService.reconcileSession(app.sessionRepository, reason: .timeZoneChange)
        XCTAssertNil(report.wakeResult.failure)
        guard case .success = await app.undoState.performUndoResult() else { return XCTFail("Undo lost during verification") }
        XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], original.timeIntervalSince1970)
    }

    func testSnoozeUndoOSFailureRetainsCorrectedAlarmForRetry() async throws {
        let defaults = makeDefaults()
        let (app, client, original, token) = try await snoozedFixture(defaults)
        let repo = app.sessionRepository
        client.authorization = .denied
        _ = await app.undoState.performUndoResult()
        XCTAssertFalse(repo.fetchDoseEventsForActiveSession().contains { $0.id == token.eventID })
        XCTAssertEqual(repo.snoozeCount, 0)
        XCTAssertEqual(app.alarmService.snoozeCount, 0)
        XCTAssertNotNil(app.alarmService.lastSchedulingError)
        XCTAssertFalse(app.alarmService.alarmScheduled)
        XCTAssertNotNil(app.undoState.failureBannerMessage)
        client.authorization = .authorized
        let environment = TestEnvironment(now: original.addingTimeInterval(-1800), timeZone: .current)
        let fresh = makeService(client: client, environment: environment, defaults: defaults)
        let report = await fresh.reconcileSession(repo, reason: .manualRetry)
        XCTAssertNil(report.wakeResult.failure)
        XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], original.timeIntervalSince1970)
        XCTAssertEqual(fresh.snoozeCount, 0)
        XCTAssertEqual(repo.storage.loadCurrentSessionState().snoozeCount, 0)
    }

    func testSnoozeUndoDoesNotRearmAfterConcurrentSessionDeletion() async throws {
        let defaults = makeDefaults()
        let (app, client, _, _) = try await snoozedFixture(defaults)
        let repo = app.sessionRepository
        let date = try XCTUnwrap(repo.activeSessionDate)
        client.onPendingRead = {
            XCTAssertTrue(repo.deleteSession(sessionDate: date))
            app.alarmService.cancelAllAlarms()
            app.alarmService.clearDose2AlarmState()
        }
        _ = await app.undoState.performUndoResult()
        XCTAssertNil(repo.dose1Time)
        XCTAssertNil(app.alarmService.targetWakeTime)
        XCTAssertTrue(wakeNotificationDeadlines(client).isEmpty)
        XCTAssertNil(makeService(client: client, environment: makeEnvironment(), defaults: defaults).targetWakeTime)
    }

    private struct UndoFixture {
        let sessionRepository: SessionRepository
        let undoState: UndoStateManager
        let doseCoordinator: DoseActionCoordinator
        let alarmService: AlarmService
        let clock: TestEnvironment
    }

    private struct UndoClock: DateProviding {
        let environment: TestEnvironment
        func now() -> Date { MainActor.assumeIsolated { environment.now } }
    }

    private func makeUndoFixture(storage: EventStorage? = nil, defaults: UserDefaults? = nil) throws -> (UndoFixture, FakeNotificationCenter, Date) {
        let settings = UserSettingsManager.shared
        let prior = (settings.undoWindowSeconds, settings.prepTimeMinutes, settings.wakeTimeMinutes, settings.soundEnabled)
        addTeardownBlock { @MainActor in
            (settings.undoWindowSeconds, settings.prepTimeMinutes, settings.wakeTimeMinutes, settings.soundEnabled) = prior
        }
        settings.undoWindowSeconds = 10
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        settings.soundEnabled = false
        let now = try XCTUnwrap(Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 23, minute: 0, second: 0),
            matchingPolicy: .nextTime))
        let env = TestEnvironment(now: now, timeZone: .current)
        let client = FakeNotificationCenter()
        let alarm = makeService(client: client, environment: env, defaults: defaults)
        let repo = SessionRepository(storage: storage ?? .inMemory(),
            notificationScheduler: SystemNotificationScheduler(alarmService: alarm),
            clock: { env.now }, timeZoneProvider: { .current })
        env.repository = repo
        let core = DoseTapCore(), undo = UndoStateManager()
        core.setSessionRepository(repo)
        let coordinator = DoseActionCoordinator(core: core, alarmService: alarm, dateProvider: UndoClock(environment: env),
                                                undoState: undo, sessionRepo: repo)
        AppContainer.setupUndoCallbacks(for: coordinator)
        let app = UndoFixture(sessionRepository: repo, undoState: undo, doseCoordinator: coordinator, alarmService: alarm, clock: env)
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-165 * 60),
            metadata: #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":195}"#).isCommitted)
        return (app, client, now)
    }

    func test_alarmActionExplicitlyRequiresOpeningAppToLogDose2() throws {
        let client = FakeNotificationCenter()
        _ = makeService(client: client, environment: makeEnvironment())

        let category = try XCTUnwrap(client.categories.first {
            $0.identifier == "dosetap_alarm"
        })
        let openAction = try XCTUnwrap(category.actions.first {
            $0.identifier == "dosetap_alarm_stop"
        })

        XCTAssertEqual(openAction.title, "Open DoseTap to Log Dose 2")
    }

    func test_permissionDeniedFailsClosedAndRetainsRetryMetadata() async throws {
        let client = FakeNotificationCenter()
        client.authorization = .denied
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let dose1 = environment.now
        let target = dose1.addingTimeInterval(165 * 60)

        let result = await service.scheduleDose2Alarm(at: target, dose1Time: dose1)

        XCTAssertEqual(result.failure?.code, .authorizationDenied)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertEqual(service.targetWakeTime, target, "The absolute intent must remain available for an explicit retry")
        XCTAssertNotNil(service.lastSchedulingError)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
    }

    func test_cancellationDuringAuthorizationCannotRecreateEitherReminderGroup() async {
        for wake in [true, false] {
            let client = FakeNotificationCenter(), environment = makeEnvironment()
            let service = makeService(client: client, environment: environment)
            client.onAuthorization = {
                service.cancelAllAlarms()
                service.clearDose2AlarmState()
            }
            let result = wake
                ? await service.scheduleDose2Alarm(at: environment.now.addingTimeInterval(195 * 60), dose1Time: environment.now)
                : await service.scheduleDose2Reminders(dose1Time: environment.now)
            XCTAssertEqual(result.failure?.code, .cancelled)
            XCTAssertTrue(client.requestsByIdentifier.isEmpty, "Completion during authorization must not recreate either group")
            XCTAssertFalse(service.alarmScheduled)
            XCTAssertFalse(service.reminderScheduled)
            XCTAssertNil(service.targetWakeTime, "Cancelled intent must not be restored after the await")
        }
    }

    func test_doseOneCommitSurfacesAlarmFailureAsAttentionRequired() async throws {
        let client = FakeNotificationCenter()
        client.authorization = .denied
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let storage = EventStorage.inMemory()
        let repository = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { environment.now },
            timeZoneProvider: { environment.timeZone }
        )
        let core = DoseTapCore()
        core.setSessionRepository(repository)
        let coordinator = DoseActionCoordinator(
            core: core,
            alarmService: service,
            dateProvider: FixedDateProvider(date: environment.now),
            sessionRepo: repository
        )

        let result = await coordinator.confirmDose1(try XCTUnwrap(coordinator.prepareDose1Review()), targetMinutes: 195)

        guard case .attentionRequired(let message) = result else {
            return XCTFail("Dose 1 should commit while the alarm failure remains visible")
        }
        XCTAssertEqual(try XCTUnwrap(repository.dose1Time).timeIntervalSince(environment.now), 0, accuracy: 0.001)
        XCTAssertTrue(message.contains("Dose 1 was logged"))
        XCTAssertTrue(message.contains("Notification permission is denied"))
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertFalse(service.reminderScheduled)
        client.authorization = .authorized
        let session = try XCTUnwrap(repository.activeSessionId)
        let retry = await coordinator.retryDose1Alarm(sessionId: session, dose1: environment.now, targetMinutes: 195)
        guard case .success = retry else { return XCTFail("Alarm-only retry should succeed after permission is restored: \(retry)") }
        XCTAssertTrue(service.alarmScheduled)
        XCTAssertTrue(service.reminderScheduled)
        XCTAssertEqual(service.targetWakeTime, environment.now.addingTimeInterval(195 * 60))
        let events = storage.fetchDoseEvents(sessionId: session, sessionDate: try XCTUnwrap(repository.activeSessionDate))
        XCTAssertEqual(events.filter { $0.eventType == "dose1" }.count, 1, "Alarm retry must not repeat medication persistence")
        client.failingIdentifiers = [AlarmService.NotificationID.secondDose]
        let partial = await coordinator.retryDose1Alarm(sessionId: session, dose1: environment.now, targetMinutes: 195)
        guard case .attentionRequired = partial else { return XCTFail("Reminder-only failure must still require retry") }
        XCTAssertTrue(service.alarmScheduled, "A verified wake alarm can coexist with failed window reminders")
        XCTAssertFalse(service.reminderScheduled)
        client.failingIdentifiers = []
        guard case .success = await coordinator.retryDose1Alarm(sessionId: session, dose1: environment.now, targetMinutes: 195) else { return XCTFail("Window reminder retry should recover") }
        XCTAssertTrue(service.reminderScheduled)
    }

    func test_noAlarmChoiceSavesDoseWithoutAuthorizationAndSurvivesReconciliation() async throws {
        let client = FakeNotificationCenter()
        client.authorization = .denied
        let environment = makeEnvironment()
        let defaults = makeDefaults()
        let service = makeService(client: client, environment: environment, defaults: defaults)
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
            clock: { environment.now }, timeZoneProvider: { environment.timeZone })
        let core = DoseTapCore(); core.setSessionRepository(repo)
        let coordinator = DoseActionCoordinator(core: core, alarmService: service,
            dateProvider: FixedDateProvider(date: environment.now), sessionRepo: repo)
        let previous = UserSettingsManager.shared.dose2ReminderEnabled
        defer { UserSettingsManager.shared.dose2ReminderEnabled = previous }
        let previousInterval = UserSettingsManager.shared.targetIntervalMinutes
        storage.medicationFaultInjector = { $0 == .insert ? MedicationStorageInjectedFailure(code: .diskFull, sqliteCode: 13, detail: "Injected") : nil }
        let failedToken = try XCTUnwrap(coordinator.prepareDose1Review())
        guard case .retryRequired = await coordinator.confirmDose1(failedToken, targetMinutes: 195, reminderEnabled: false, remember: true) else { return XCTFail("Injected write failure") }
        XCTAssertEqual(UserSettingsManager.shared.dose2ReminderEnabled, previous)
        XCTAssertEqual(UserSettingsManager.shared.targetIntervalMinutes, previousInterval)
        XCTAssertNil(repo.dose1Time)
        storage.medicationFaultInjector = nil
        let token = try XCTUnwrap(coordinator.prepareDose1Review())
        guard case .success = await coordinator.confirmDose1(token, targetMinutes: 195, reminderEnabled: false, remember: true) else {
            return XCTFail("No alarm must not require notification permission")
        }
        let session = try XCTUnwrap(repo.activeSessionId)
        XCTAssertFalse(UserSettingsManager.shared.dose2ReminderEnabled)
        XCTAssertTrue(service.dose2RemindersDisabled(sessionId: session))
        XCTAssertNil(service.targetWakeTime)
        let restored = makeService(client: client, environment: environment, defaults: defaults)
        XCTAssertTrue(restored.dose2RemindersDisabled(sessionId: session))
        _ = await restored.scheduleDose2Reminders(dose1Time: environment.now)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        _ = await service.reconcilePendingRequests(reason: .manualRetry, dose1Time: environment.now, forceReschedule: true)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        let events = storage.fetchDoseEvents(sessionId: session, sessionDate: try XCTUnwrap(repo.activeSessionDate))
        XCTAssertEqual(events.filter { $0.eventType == "dose1" }.count, 1)
        let metadata = try XCTUnwrap(events.first { $0.eventType == "dose1" }?.metadata)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(metadata.utf8)) as? [String: Any])
        XCTAssertEqual(object["dose2_reminder_enabled"] as? Bool, false)
        XCTAssertNil(object["reminder_interval_minutes"], "No alarm is not a zero or invented interval")
        client.authorization = .authorized
        guard case .success = await coordinator.retryDose1Alarm(sessionId: session, dose1: environment.now, targetMinutes: 225) else { return XCTFail("Explicit enable") }
        XCTAssertFalse(service.dose2RemindersDisabled(sessionId: session))
        XCTAssertTrue(service.alarmScheduled)
        guard case .success = await coordinator.retryDose1Alarm(sessionId: session, dose1: environment.now, targetMinutes: 225, reminderEnabled: false) else { return XCTFail("Explicit disable") }
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertEqual(storage.fetchDoseEvents(sessionId: session, sessionDate: repo.activeSessionDate!).count, events.count)
    }

    func test_noAlarmWinsAuthorizationRaceAndPreservesUnrelatedNotifications() async {
        let client = FakeNotificationCenter(), environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        client.requestsByIdentifier["morning-wake"] = UNNotificationRequest(identifier: "morning-wake",
            content: UNMutableNotificationContent(), trigger: nil)
        client.onAuthorization = {
            let result = await service.disableDose2Reminders(sessionId: "night", activeSessionId: { "night" })
            XCTAssertEqual(result, .cancelled)
        }
        let result = await service.scheduleDose2Alarm(at: environment.now.addingTimeInterval(195 * 60), dose1Time: environment.now)
        XCTAssertEqual(result.failure?.code, .cancelled)
        _ = await service.scheduleDose2Reminders(dose1Time: environment.now)
        XCTAssertEqual(Set(client.requestsByIdentifier.keys), ["morning-wake"])
        XCTAssertNil(service.targetWakeTime)
    }

    func testNoAlarmAppliesOnlyToTheActiveSessionAndClearsOnItsReset() async {
        let client = FakeNotificationCenter(), environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let first = environment.now, target = first.addingTimeInterval(195 * 60)
        environment.activeSessionID = "old"
        _ = await service.disableDose2Reminders(sessionId: "old", activeSessionId: { environment.activeSessionID })
        _ = await service.scheduleDose2Alarm(at: target, dose1Time: first)
        _ = await service.scheduleDose2Reminders(dose1Time: first)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        environment.activeSessionID = "new"
        _ = await service.scheduleDose2Alarm(at: target, dose1Time: first)
        _ = await service.scheduleDose2Reminders(dose1Time: first)
        XCTAssertTrue(service.alarmScheduled)
        XCTAssertTrue(service.reminderScheduled)
        _ = await service.reconcilePendingRequests(reason: .manualRetry, forceReschedule: true)
        XCTAssertTrue(service.alarmScheduled)
        XCTAssertTrue(service.reminderScheduled)
        _ = await service.disableDose2Reminders(sessionId: "new", activeSessionId: { environment.activeSessionID })
        service.resetForNewSession(closingSessionId: "old")
        XCTAssertTrue(service.dose2RemindersDisabled(sessionId: "new"))
        service.resetForNewSession(closingSessionId: "new")
        XCTAssertFalse(service.dose2RemindersDisabled(sessionId: "new"))
    }

    func testNotificationSwitchOffRemovesOnlyDoseRequestsImmediatelyAndVerifiesRetry() async {
        let client = FakeNotificationCenter(), env = makeEnvironment()
        let alarms = makeService(client: client, environment: env)
        let first = env.now, target = first.addingTimeInterval(180 * 60)
        _ = await alarms.scheduleDose2Alarm(at: target, dose1Time: first)
        _ = await alarms.scheduleDose2Reminders(dose1Time: first)
        XCTAssertTrue(alarms.alarmScheduled && alarms.reminderScheduled)
        let unrelated = SupplyReminderService.requestID
        client.requestsByIdentifier[unrelated] = UNNotificationRequest(identifier: unrelated,
            content: UNMutableNotificationContent(), trigger: nil)

        env.notificationsEnabled = false
        client.onAuthorization = { XCTFail("Switching off must not request permission") }
        client.ignoresRemoval = true
        let failed = await alarms.disableDoseNotifications()
        XCTAssertEqual(failed, .unverified)
        XCTAssertNotNil(alarms.lastSchedulingError)
        XCTAssertFalse(alarms.alarmScheduled)
        XCTAssertFalse(alarms.reminderScheduled)
        client.ignoresRemoval = false
        let retry = await alarms.disableDoseNotifications()
        XCTAssertEqual(retry, .cancelled)
        XCTAssertNil(alarms.lastSchedulingError)
        XCTAssertEqual(Array(client.requestsByIdentifier.keys), [unrelated])
        XCTAssertEqual(alarms.targetWakeTime, target, "Disabling notifications must preserve the chosen deadline")
    }

    func testNotificationSwitchOffInvalidatesSuspendedNotificationWrites() async {
        for wake in [true, false] {
            let client = FakeNotificationCenter(), env = makeEnvironment()
            let alarms = makeService(client: client, environment: env)
            client.onAuthorization = {
                env.notificationsEnabled = false
                _ = await alarms.disableDoseNotifications()
            }
            let result = wake
                ? await alarms.scheduleDose2Alarm(at: env.now.addingTimeInterval(180 * 60), dose1Time: env.now)
                : await alarms.scheduleDose2Reminders(dose1Time: env.now)
            XCTAssertEqual(result.failure?.code, .cancelled)
            XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        }
    }

    func testNotificationOnlyWakeAndWindowRemindersStopWhenDisabledEvenWithMatchingRequests() async {
        let client = FakeNotificationCenter(), environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let first = environment.now.addingTimeInterval(-160 * 60)
        _ = await service.scheduleDose2Alarm(at: first.addingTimeInterval(180 * 60), dose1Time: first)
        _ = await service.scheduleDose2Reminders(dose1Time: first)
        XCTAssertTrue(service.alarmScheduled)
        XCTAssertTrue(service.reminderScheduled)
        environment.notificationsEnabled = false
        client.onAuthorization = { XCTFail("Disabled notifications should not prompt or query authorization") }
        let result = await service.reconcilePendingRequests(reason: .appActive)
        XCTAssertEqual(result.wakeResult, .notNeeded(reason: "Notifications disabled"))
        XCTAssertEqual(result.reminderResult, .notNeeded(reason: "Notifications disabled"))
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertFalse(service.reminderScheduled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        let snooze = await service.snoozeAlarm(dose1Time: first)
        XCTAssertNil(snooze)
        XCTAssertEqual(service.snoozeCount, 0)
    }

    func testMatchingNotificationRequestsCannotVerifyRevokedPermission() async {
        let client = FakeNotificationCenter(), environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let first = environment.now
        _ = await service.scheduleDose2Alarm(at: first.addingTimeInterval(180 * 60), dose1Time: first)
        _ = await service.scheduleDose2Reminders(dose1Time: first)
        client.authorization = .denied
        let result = await service.reconcilePendingRequests(reason: .appActive)
        XCTAssertEqual(result.wakeResult.failure?.code, .authorizationDenied)
        XCTAssertEqual(result.reminderResult.failure?.code, .authorizationDenied)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertFalse(service.reminderScheduled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
    }

    func test_noAlarmFailedCancellationRemainsVisibleAndReconciliationRetriesIt() async {
        let client = FakeNotificationCenter(), environment = makeEnvironment()
        environment.activeSessionID = "night"
        let service = makeService(client: client, environment: environment)
        _ = await service.scheduleDose2Alarm(at: environment.now.addingTimeInterval(195 * 60), dose1Time: environment.now)
        client.ignoresRemoval = true
        let result = await service.disableDose2Reminders(sessionId: "night", activeSessionId: { "night" })
        XCTAssertEqual(result, .unverified)
        XCTAssertNotNil(service.lastSchedulingError)
        XCTAssertFalse(client.requestsByIdentifier.isEmpty)
        client.ignoresRemoval = false
        _ = await service.reconcilePendingRequests(reason: .manualRetry, dose1Time: environment.now)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(service.lastSchedulingError)
        XCTAssertTrue(service.dose2RemindersDisabled(sessionId: "night"))
    }

    func test_partialAddFailureRollsBackWholeWakeGroup() async throws {
        let client = FakeNotificationCenter()
        client.failingIdentifiers = [AlarmService.NotificationID.dose2PreAlarm]
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let dose1 = environment.now

        let result = await service.scheduleDose2Alarm(
            at: environment.now.addingTimeInterval(165 * 60),
            dose1Time: dose1
        )

        XCTAssertEqual(result.failure?.code, .addFailed)
        XCTAssertEqual(result.failure?.failedIdentifier, AlarmService.NotificationID.dose2PreAlarm)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty, "A partial wake group must never survive")
    }

    func test_firstAddErrorLeavesNoScheduledWakeState() async throws {
        let client = FakeNotificationCenter()
        client.failingIdentifiers = [AlarmService.NotificationID.dose2Alarm]
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)

        let result = await service.scheduleDose2Alarm(
            at: environment.now.addingTimeInterval(165 * 60),
            dose1Time: environment.now
        )

        XCTAssertEqual(result.failure?.code, .addFailed)
        XCTAssertEqual(result.failure?.failedIdentifier, AlarmService.NotificationID.dose2Alarm)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
    }

    func test_rescheduleFailureRestoresPreviouslyVerifiedWakeGroup() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let dose1 = environment.now
        let originalTarget = environment.now.addingTimeInterval(165 * 60)
        let replacementTarget = originalTarget.addingTimeInterval(10 * 60)

        guard case .scheduled = await service.scheduleDose2Alarm(
            at: originalTarget,
            dose1Time: dose1
        ) else {
            return XCTFail("Expected original wake group to verify")
        }
        let originalDeadlines = wakeNotificationDeadlines(client)
        client.remainingFailureCounts[AlarmService.NotificationID.dose2PreAlarm] = 1

        let result = await service.scheduleDose2Alarm(
            at: replacementTarget,
            dose1Time: dose1
        )

        XCTAssertEqual(result.failure?.code, .addFailed)
        XCTAssertTrue(result.failure?.previousScheduleRestored == true)
        XCTAssertTrue(service.alarmScheduled)
        XCTAssertEqual(service.targetWakeTime, originalTarget)
        XCTAssertEqual(wakeNotificationDeadlines(client), originalDeadlines)
        XCTAssertNotNil(service.lastSchedulingError, "The restored fallback must not hide the failed replacement")
    }

    func test_failedRollbackRemovesEveryPartialWakeRequest() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let originalTarget = environment.now.addingTimeInterval(165 * 60)

        guard case .scheduled = await service.scheduleDose2Alarm(
            at: originalTarget,
            dose1Time: environment.now
        ) else {
            return XCTFail("Expected original wake group to verify")
        }
        client.failingIdentifiers = [AlarmService.NotificationID.dose2PreAlarm]

        let result = await service.scheduleDose2Alarm(
            at: originalTarget.addingTimeInterval(10 * 60),
            dose1Time: environment.now
        )

        XCTAssertEqual(result.failure?.code, .addFailed)
        XCTAssertFalse(result.failure?.previousScheduleRestored == true)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty, "A failed rollback must itself fail closed")
    }

    func test_silentNotificationDropFailsVerificationAndRollsBack() async throws {
        let client = FakeNotificationCenter()
        client.silentlyDroppedIdentifiers = [AlarmService.NotificationID.dose2PreAlarm]
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)

        let result = await service.scheduleDose2Alarm(
            at: environment.now.addingTimeInterval(165 * 60),
            dose1Time: environment.now
        )

        XCTAssertEqual(result.failure?.code, .verificationFailed)
        XCTAssertEqual(result.failure?.failedIdentifier, AlarmService.NotificationID.dose2PreAlarm)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
    }

    func test_cancellationDuringRollbackCannotRestoreCompletedAlarm() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let target = environment.now.addingTimeInterval(165 * 60)
        _ = await service.scheduleDose2Alarm(at: target, dose1Time: environment.now)
        client.remainingFailureCounts[AlarmService.NotificationID.dose2PreAlarm] = 1
        var failureStarted = false
        client.onAdd = { request in
            if failureStarted {
                client.onAdd = nil
                service.cancelAllAlarms()
                service.clearDose2AlarmState()
            } else if request.identifier == AlarmService.NotificationID.dose2PreAlarm {
                failureStarted = true
            }
        }
        let result = await service.scheduleDose2Alarm(at: target.addingTimeInterval(600), dose1Time: environment.now)
        XCTAssertEqual(result.failure?.code, .cancelled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertNil(service.targetWakeTime)
    }

    func test_reminderUpdatesSerializeUntilCancelledTransactionReturns() async {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        client.onAuthorization = {
            service.cancelAllAlarms()
            service.clearDose2AlarmState()
            let overlapping = await service.scheduleDose2Reminders(dose1Time: environment.now)
            XCTAssertEqual(overlapping.failure?.code, .cancelled)
        }
        let cancelled = await service.scheduleDose2Reminders(dose1Time: environment.now)
        XCTAssertEqual(cancelled.failure?.code, .cancelled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        let next = await service.scheduleDose2Reminders(dose1Time: environment.now)
        XCTAssertNil(next.failure)
        XCTAssertTrue(service.reminderScheduled)
    }

    func test_cancelDuringAddInvalidatesSchedulingGeneration() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        client.onAdd = { _ in
            client.onAdd = nil
            service.cancelWakeAlarms()
        }

        let result = await service.scheduleDose2Alarm(
            at: environment.now.addingTimeInterval(165 * 60),
            dose1Time: environment.now
        )

        XCTAssertEqual(result.failure?.code, .cancelled)
        XCTAssertFalse(service.alarmScheduled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty, "Cancellation must win even when an add is in flight")
    }

    func testRestartRecoversReviewedDoseAfterCommitBeforeAlarmSetup() async throws {
        let env = makeEnvironment()
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, clock: { env.now }, timeZoneProvider: { env.timeZone })
        let choice = #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":195}"#
        XCTAssertTrue(repo.setDose1Time(env.now, metadata: choice, reviewedAlarmChoice: true).isCommitted)
        let session = try XCTUnwrap(repo.activeSessionId)
        let originalEvents = repo.fetchDoseEventsForActiveSession()
        let restarted = SessionRepository(storage: storage, clock: { env.now }, timeZoneProvider: { env.timeZone })
        let client = FakeNotificationCenter()
        let defaults = makeDefaults()
        let alarms = makeService(client: client, environment: env, defaults: defaults)
        let report = await alarms.reconcileSession(restarted, reason: .appActive)
        XCTAssertNil(report.wakeResult.failure)
        XCTAssertTrue(alarms.alarmScheduled)
        XCTAssertEqual(try XCTUnwrap(alarms.targetWakeTime).timeIntervalSince(env.now), 195 * 60, accuracy: 0.001)
        XCTAssertTrue(alarms.reminderScheduled)
        XCTAssertNil(try storage.pendingAlarmHandoff(sessionID: session))
        XCTAssertEqual(restarted.fetchDoseEventsForActiveSession(), originalEvents)

        alarms.acknowledgeAlarm()
        let afterAcknowledgement = makeService(client: client, environment: env, defaults: defaults)
        _ = await afterAcknowledgement.reconcileSession(restarted, reason: .appActive)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(afterAcknowledgement.targetWakeTime)
    }

    func testInterruptedNoAlarmChoiceCancelsPreviousScheduleAndSurvivesRestart() async throws {
        let env = makeEnvironment()
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, clock: { env.now }, timeZoneProvider: { env.timeZone })
        let client = FakeNotificationCenter()
        let defaults = makeDefaults()
        let old = makeService(client: client, environment: env, defaults: defaults)
        _ = await old.scheduleDose2Alarm(at: env.now.addingTimeInterval(3600), dose1Time: env.now)
        XCTAssertTrue(repo.setDose1Time(env.now, metadata: #"{"dose2_reminder_enabled":false}"#, reviewedAlarmChoice: true).isCommitted)
        let session = try XCTUnwrap(repo.activeSessionId)
        let restarted = makeService(client: client, environment: env, defaults: defaults)
        let report = await restarted.reconcileSession(repo, reason: .appActive)
        XCTAssertNil(report.wakeResult.failure)
        XCTAssertTrue(restarted.dose2RemindersDisabled(sessionId: session))
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(try storage.pendingAlarmHandoff(sessionID: session))
        XCTAssertNotNil(repo.dose1Time)
    }

    func testLegacyDoseWithoutPendingChoiceDoesNotInventReminder() async {
        let env = makeEnvironment()
        let repo = SessionRepository(storage: .inMemory(), clock: { env.now }, timeZoneProvider: { env.timeZone })
        XCTAssertTrue(repo.setDose1Time(env.now).isCommitted)
        let client = FakeNotificationCenter()
        let alarms = makeService(client: client, environment: env)
        _ = await alarms.reconcileSession(repo, reason: .appActive)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(alarms.targetWakeTime)
    }

    func testEditedAlarmSurvivesRestartBeforeHandoffRetires() async throws {
        let env = makeEnvironment()
        let repo = SessionRepository(storage: .inMemory(), clock: { env.now }, timeZoneProvider: { env.timeZone })
        let choice = #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":165}"#
        XCTAssertTrue(repo.setDose1Time(env.now, metadata: choice, reviewedAlarmChoice: true).isCommitted)
        let defaults = makeDefaults()
        let client = FakeNotificationCenter()
        let original = makeService(client: client, environment: env, defaults: defaults)
        XCTAssertNotNil(try original.adoptReviewedAlarmChoice(from: repo))
        let edited = env.now.addingTimeInterval(195 * 60)
        _ = await original.scheduleDose2Alarm(at: edited, dose1Time: env.now)
        let restarted = makeService(client: client, environment: env, defaults: defaults)
        let report = await restarted.reconcileSession(repo, reason: .appActive)
        XCTAssertNil(report.wakeResult.failure)
        XCTAssertEqual(try XCTUnwrap(restarted.targetWakeTime).timeIntervalSince(edited), 0, accuracy: 0.001)
    }

    func testLegacyNightCannotRecreateAnotherNightsAlarm() async throws {
        let env = makeEnvironment()
        let repo = SessionRepository(storage: .inMemory(), clock: { env.now }, timeZoneProvider: { env.timeZone })
        let client = FakeNotificationCenter()
        let service = makeService(client: client, environment: env)
        _ = await service.scheduleDose2Alarm(at: env.now.addingTimeInterval(3600),
                                             dose1Time: env.now.addingTimeInterval(-7200))
        XCTAssertTrue(repo.setDose1Time(env.now).isCommitted)
        let report = await service.reconcileSession(repo, reason: .appActive)
        XCTAssertEqual(report.wakeResult.failure?.code, .missingReconstructionMetadata)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(service.targetWakeTime)
    }

    func testRolledBackDoseCannotPublishAnAlarmHandoff() async throws {
        let env = makeEnvironment()
        let storage = EventStorage.inMemory()
        storage.medicationFaultInjector = { $0 == .commit ? MedicationStorageInjectedFailure(code: .diskFull, detail: "Injected") : nil }
        let choice = #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":195}"#
        XCTAssertFalse(storage.saveDose1(timestamp: env.now, sessionId: "rollback", metadata: choice, reviewedAlarmChoice: true).isCommitted)
        XCTAssertNil(try storage.pendingAlarmHandoff(sessionID: "rollback"))
        XCTAssertNil(storage.loadCurrentSessionState().dose1Time)
    }

    func testCompletedDoseCannotRecoverInterruptedWakeOrReminders() async throws {
        let settings = UserSettingsManager.shared
        let previousSchedule = (prep: settings.prepTimeMinutes, wake: settings.wakeTimeMinutes)
        defer {
            settings.prepTimeMinutes = previousSchedule.prep
            settings.wakeTimeMinutes = previousSchedule.wake
        }
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        // Both doses fall after prep, and the calendar trigger remains in the future on any test day.
        let calendar = Calendar.current
        let tonight = try XCTUnwrap(calendar.nextDate(after: Date(), matching: DateComponents(hour: 23, minute: 0, second: 0),
            matchingPolicy: .nextTime))
        let env = TestEnvironment(now: tonight, timeZone: calendar.timeZone)
        let repo = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { env.now }, timeZoneProvider: { env.timeZone })
        let client = FakeNotificationCenter()
        let alarms = makeService(client: client, environment: env)
        let dose1 = env.now.addingTimeInterval(-165 * 60)
        let choice = #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":195}"#
        XCTAssertTrue(repo.setDose1Time(dose1, metadata: choice, reviewedAlarmChoice: true).isCommitted)
        guard case .scheduled = await alarms.scheduleDose2Alarm(at: env.now.addingTimeInterval(1800), dose1Time: dose1) else {
            return XCTFail("Expected a verified pending alarm before completing Dose 2")
        }
        XCTAssertTrue(repo.setDose2Time(env.now).isCommitted)
        _ = await alarms.reconcileSession(repo, reason: .appActive)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(alarms.targetWakeTime)
        XCTAssertNotNil(repo.dose2Time)
    }

    func testFinalWakeRelaunchSurfacesResidualNotificationAndRetryCannotRearm() async throws {
        let storage = EventStorage.inMemory(), defaults = makeDefaults()
        let (app, client, now) = try makeUndoFixture(storage: storage, defaults: defaults)
        let repo = app.sessionRepository
        let first = try XCTUnwrap(repo.dose1Time)
        _ = await app.alarmService.scheduleDose2Alarm(at: first.addingTimeInterval(195 * 60), dose1Time: first)
        XCTAssertFalse(client.requestsByIdentifier.isEmpty)
        XCTAssertTrue(repo.setWakeFinalTime(now))
        let events = repo.fetchDoseEventsForActiveSession()
        client.ignoresRemoval = true
        client.onAdd = { _ in XCTFail("A saved wake can only cancel reminders") }
        let restarted = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { .current })
        let env = app.clock
        env.repository = restarted
        let alarms = makeService(client: client, environment: env, defaults: defaults)
        XCTAssertFalse(alarms.finalWakeCancellationVerified(in: restarted))
        XCTAssertNotNil(alarms.finalWakeCancellationForRetry(in: restarted))
        let report = await alarms.reconcileSession(restarted, reason: .appActive)
        XCTAssertEqual(report.wakeResult.failure?.code, .verificationFailed)
        let notice = try XCTUnwrap(alarms.finalWakeCancellationNotice)
        XCTAssertFalse(client.requestsByIdentifier.isEmpty)
        client.ignoresRemoval = false
        restarted.sleepEventSaveError = "Unrelated event failed"
        let retry = await alarms.retryFinalWakeCancellation(notice, in: restarted)
        XCTAssertEqual(retry, .cancelled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(alarms.finalWakeCancellationNotice)
        XCTAssertNil(alarms.finalWakeCancellationForRetry(in: restarted))
        XCTAssertTrue(alarms.finalWakeCancellationVerified(in: restarted))
        XCTAssertNil(alarms.targetWakeTime)
        XCTAssertEqual(restarted.sleepEventSaveError, "Unrelated event failed")
        XCTAssertEqual(restarted.fetchDoseEventsForActiveSession(), events)
        XCTAssertEqual(restarted.finalWakeForDose1, now)
        let removals = client.removedIdentifiers
        let duplicate = await alarms.retryFinalWakeCancellation(notice, in: restarted)
        XCTAssertEqual(duplicate, .notApplicable)
        XCTAssertEqual(client.removedIdentifiers, removals)
    }

    func testFinalWakeStopsNotificationAlarmBeforeCheckInAndBlocksSnoozeAndRetry() async throws {
        let (app, client, now) = try makeUndoFixture()
        let repo = app.sessionRepository, alarms = app.alarmService
        let session = try XCTUnwrap(repo.activeSessionId), first = try XCTUnwrap(repo.dose1Time)
        let target = first.addingTimeInterval(195 * 60)
        _ = await alarms.scheduleDose2Alarm(at: target, dose1Time: first)
        _ = await alarms.scheduleDose2Reminders(dose1Time: first)
        XCTAssertTrue(alarms.canStartSnooze(in: repo))
        XCTAssertTrue(repo.logSleepEvent(eventType: "wake_temp", timestamp: now))
        let ignored = await alarms.completeFinalWake(in: repo, sessionId: session, wakeTime: now)
        XCTAssertEqual(ignored, .notApplicable)
        XCTAssertTrue(alarms.alarmScheduled && alarms.reminderScheduled)
        let events = repo.fetchDoseEventsForActiveSession()
        XCTAssertTrue(repo.setWakeFinalTime(now))
        XCTAssertFalse(alarms.canStartSnooze(in: repo))
        let snoozed = await alarms.snoozeAlarm(dose1Time: first)
        XCTAssertNil(snoozed)
        alarms.checkForDueAlarm(now: target, repository: repo)
        XCTAssertFalse(alarms.isAlarmRinging)
        let result = await alarms.completeFinalWake(in: repo, sessionId: session, wakeTime: now)
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(alarms.targetWakeTime)
        guard case .blocked = await app.doseCoordinator.retryDose1Alarm(sessionId: session, dose1: first,
            targetMinutes: 195) else { return XCTFail("A stale alarm action must not restart this night") }
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertFalse(repo.checkInCompleted)
        XCTAssertEqual(repo.fetchDoseEventsForActiveSession(), events)
        XCTAssertNil(repo.dose2Time)
        XCTAssertFalse(repo.dose2Skipped)
    }

    func testCompletionDuringPendingReadSupersedesReconciliation() async {
        let client = FakeNotificationCenter()
        let env = makeEnvironment()
        let service = makeService(client: client, environment: env)
        _ = await service.scheduleDose2Alarm(at: env.now.addingTimeInterval(165 * 60), dose1Time: env.now)
        client.onPendingRead = {
            let completion = await service.completeDose2Reminders(sessionId: "night", activeSessionId: { "night" })
            XCTAssertEqual(completion, .cancelled)
        }
        let report = await service.reconcilePendingRequests(reason: .appActive, forceReschedule: true)
        XCTAssertEqual(report.wakeResult.failure?.code, .cancelled)
        XCTAssertTrue(report.repairedIdentifiers.isEmpty)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(service.targetWakeTime)
        XCTAssertFalse(service.alarmScheduled)
    }

    func testCancellationDuringWakeRepairCannotRestartWindowReminders() async {
        let client = FakeNotificationCenter()
        let env = makeEnvironment()
        let service = makeService(client: client, environment: env)
        _ = await service.scheduleDose2Alarm(at: env.now.addingTimeInterval(165 * 60), dose1Time: env.now)
        client.onAuthorization = {
            service.cancelAllAlarms()
            service.clearDose2AlarmState()
        }
        let report = await service.reconcilePendingRequests(reason: .appActive, forceReschedule: true)
        XCTAssertEqual(report.reminderResult.failure?.code, .cancelled)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertNil(service.targetWakeTime)
        XCTAssertFalse(service.reminderScheduled)
    }

    func test_restartRequiresAndThenCompletesPendingRequestReconciliation() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let defaults = makeDefaults()
        let first = makeService(client: client, environment: environment, defaults: defaults)
        let dose1 = environment.now
        let target = dose1.addingTimeInterval(165 * 60)

        guard case .scheduled = await first.scheduleDose2Alarm(at: target, dose1Time: dose1) else {
            return XCTFail("Expected the initial wake schedule to verify")
        }
        guard case .scheduled = await first.scheduleDose2Reminders(dose1Time: dose1) else {
            return XCTFail("Expected the initial reminder schedule to verify")
        }

        let restarted = makeService(client: client, environment: environment, defaults: defaults)
        XCTAssertFalse(restarted.alarmScheduled, "Persisted flags are not runtime proof")
        XCTAssertFalse(restarted.reminderScheduled, "Persisted flags are not runtime proof")
        XCTAssertEqual(
            try XCTUnwrap(restarted.targetWakeTime).timeIntervalSince1970,
            target.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertNotNil(restarted.lastSchedulingError)

        let report = await restarted.reconcilePendingRequests(reason: .appActive)

        guard case .scheduled = report.wakeResult else {
            return XCTFail("Restart reconciliation should verify the wake group")
        }
        guard case .scheduled = report.reminderResult else {
            return XCTFail("Restart reconciliation should verify the reminder group")
        }
        XCTAssertTrue(restarted.alarmScheduled)
        XCTAssertTrue(restarted.reminderScheduled)
        XCTAssertNil(restarted.lastSchedulingError)
        XCTAssertEqual(restarted.reconciledTimeZoneIdentifier, environment.timeZone.identifier)
    }

    func test_reconciliationRepairsAnOmittedPendingRequest() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let target = environment.now.addingTimeInterval(165 * 60)

        guard case .scheduled = await service.scheduleDose2Alarm(
            at: target,
            dose1Time: environment.now
        ) else {
            return XCTFail("Expected initial scheduling to verify")
        }
        client.removePending(identifier: AlarmService.NotificationID.dose2PreAlarm)

        let report = await service.reconcilePendingRequests(reason: .appActive)

        XCTAssertTrue(report.detectedMissingIdentifiers.contains(AlarmService.NotificationID.dose2PreAlarm))
        XCTAssertTrue(report.repairedIdentifiers.contains(AlarmService.NotificationID.dose2PreAlarm))
        XCTAssertTrue(service.alarmScheduled)
        XCTAssertEqual(
            Set(client.requestsByIdentifier.keys).intersection(AlarmService.wakeNotificationIdentifiers),
            Set(AlarmService.wakeNotificationIdentifiers)
        )
    }

    func testProtectedAlarmChoiceMigratesAndRetainsReviewedOptOutAfterRestart() async throws {
        let env = makeEnvironment(), client = FakeNotificationCenter(), defaults = makeDefaults()
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, clock: { env.now }, timeZoneProvider: { env.timeZone })
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = "alarmService_no_alarm_session_v1", handoff = "alarmService_adoptedDose1Event"
        defaults.set("old-session", forKey: key)
        defaults.set("old-event", forKey: handoff)
        let preferences = DiaryPreferences(defaults: defaults, directory: folder)
        preferences.protectLegacyData()
        let service = makeService(client: client, environment: env, defaults: defaults, alarmPreferences: preferences)
        XCTAssertTrue(service.dose2RemindersDisabled(sessionId: "old-session"))
        XCTAssertEqual(preferences.string(forKey: handoff), "old-event")
        XCTAssertTrue(repo.setDose1Time(env.now, metadata: #"{"dose2_reminder_enabled":false}"#, reviewedAlarmChoice: true).isCommitted)
        let id = try XCTUnwrap(repo.activeSessionId)
        let expected = try XCTUnwrap(storage.pendingAlarmHandoff(sessionID: id)).eventID
        env.activeSessionID = id
        let result = await service.reconcileSession(repo, reason: .appActive)
        XCTAssertNil(result.wakeResult.failure)
        XCTAssertNil(try storage.pendingAlarmHandoff(sessionID: id))
        for k in [key, handoff] {
            XCTAssertNil(defaults.object(forKey: k))
            let file = folder.appendingPathComponent(k)
            XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
        let next = makeService(client: client, environment: env, defaults: defaults, alarmPreferences: preferences)
        XCTAssertEqual(preferences.string(forKey: handoff), expected)
        XCTAssertTrue(next.dose2RemindersDisabled(sessionId: id))
        _ = await next.scheduleDose2Alarm(at: env.now.addingTimeInterval(3600), dose1Time: env.now)
        _ = await next.scheduleDose2Reminders(dose1Time: env.now)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        XCTAssertTrue(next.allowDose2Reminders())
        XCTAssertNil(try preferences.readData(forKey: key))
    }

    func testUnreadableOptOutBlocksNewSchedulingAndFailedStorageRequiresRetry() async throws {
        let env = makeEnvironment(), client = FakeNotificationCenter(), defaults = makeDefaults()
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = "alarmService_no_alarm_session_v1"
        let blocked = folder.appendingPathComponent(key)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let preferences = DiaryPreferences(defaults: defaults, directory: folder)
        let service = makeService(client: client, environment: env, defaults: defaults, alarmPreferences: preferences)
        env.activeSessionID = "current"
        let wake = await service.scheduleDose2Alarm(at: env.now.addingTimeInterval(3600), dose1Time: env.now)
        let window = await service.scheduleDose2Reminders(dose1Time: env.now)
        XCTAssertNotNil(wake.failure)
        XCTAssertNotNil(window.failure)
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
        let result = await service.disableDose2Reminders(sessionId: "current", activeSessionId: { env.activeSessionID })
        XCTAssertEqual(result, .unverified)
        XCTAssertTrue(service.dose2RemindersDisabled(sessionId: "current"))
        XCTAssertNil(defaults.object(forKey: key))
        try FileManager.default.removeItem(at: blocked)
        let retry = await service.reconcilePendingRequests(reason: .manualRetry)
        XCTAssertNil(retry.wakeResult.failure)
        XCTAssertEqual(preferences.string(forKey: key), "current")
        XCTAssertTrue(client.requestsByIdentifier.isEmpty)
    }

    func testProtectedAlarmScheduleMigratesReconcilesAcrossTravelAndClears() async throws {
        let client = FakeNotificationCenter()
        let clock = makeEnvironment(timeZoneID: "America/New_York")
        let defaults = makeDefaults()
        let legacy = makeService(client: client, environment: clock, defaults: defaults)
        let target = clock.now.addingTimeInterval(165 * 60)
        guard case .scheduled = await legacy.scheduleDose2Alarm(at: target, dose1Time: clock.now) else {
            return XCTFail("Expected the existing device schedule to verify")
        }
        let key = "alarmService_schedule_v1"
        let stored = try XCTUnwrap(defaults.data(forKey: key))
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = DiaryPreferences(defaults: defaults, directory: folder)
        let next = makeService(client: client, environment: clock, defaults: defaults, alarmPreferences: preferences)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(stored, preferences.data(forKey: key))
        XCTAssertEqual(try XCTUnwrap(next.targetWakeTime).timeIntervalSince(target), 0, accuracy: 0.001)
        XCTAssertFalse(next.alarmScheduled)
        let file = folder.appendingPathComponent(key)
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        clock.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let report = await next.reconcilePendingRequests(reason: .timeZoneChange)
        guard case .scheduled = report.wakeResult else { return XCTFail("Wake must reverify after travel") }
        XCTAssertEqual(try XCTUnwrap(next.targetWakeTime).timeIntervalSince(target), 0, accuracy: 0.001)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let reopened = makeService(client: client, environment: clock, defaults: defaults, alarmPreferences: preferences)
        XCTAssertEqual(try XCTUnwrap(reopened.targetWakeTime).timeIntervalSince(target), 0, accuracy: 0.001)
        // Cancelling pending notifications alone retains the plan for retries.
        reopened.prepareAlarmsForDataReset()
        XCTAssertNil(reopened.targetWakeTime)
        XCTAssertNil(preferences.data(forKey: key))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testProtectedLegacyWakeAndSleepPlansSurviveOnlyInExcludedFiles() throws {
        let defaults = makeDefaults()
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = DiaryPreferences(defaults: defaults, directory: folder)
        let instant = Date().timeIntervalSince1970 + 500
        let legacy = "alarmService_targetWakeTime"
        defaults.set(instant, forKey: legacy)
        XCTAssertEqual(preferences.legacyWakeTime(forKey: legacy), instant)
        XCTAssertNil(defaults.object(forKey: legacy))
        for key in ["sleepPlan.schedule.v1", "sleepPlan.settings.v1", "sleepPlan.tonightOverrides.v1"] {
            let initial = Data("fictional".utf8)
            defaults.set(initial, forKey: key)
            XCTAssertEqual(preferences.data(forKey: key), initial)
            XCTAssertNil(defaults.object(forKey: key))
            XCTAssertTrue(preferences.set(Data("revised".utf8), forKey: key))
            let file = folder.appendingPathComponent(key)
            XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
        try preferences.clearPrivateFiles()
        XCTAssertNil(preferences.legacyWakeTime(forKey: legacy))
    }

    func test_timezoneChangePreservesAbsoluteDeadlinesAndRebuildsCalendarZone() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment(timeZoneID: "America/New_York")
        let service = makeService(client: client, environment: environment)
        let target = environment.now.addingTimeInterval(165 * 60)

        guard case .scheduled = await service.scheduleDose2Alarm(
            at: target,
            dose1Time: environment.now
        ) else {
            return XCTFail("Expected initial scheduling to verify")
        }
        let originalDeadlines = wakeNotificationDeadlines(client)
        environment.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))

        let report = await service.reconcilePendingRequests(reason: .timeZoneChange)

        guard case .scheduled = report.wakeResult else {
            return XCTFail("Timezone reconciliation should reschedule the wake group")
        }
        XCTAssertEqual(service.targetWakeTime, target)
        XCTAssertEqual(wakeNotificationDeadlines(client), originalDeadlines)
        for identifier in AlarmService.wakeNotificationIdentifiers {
            guard let request = client.requestsByIdentifier[identifier],
                  let trigger = request.trigger as? UNCalendarNotificationTrigger else {
                return XCTFail("Missing rebuilt request \(identifier)")
            }
            XCTAssertEqual(
                request.content.userInfo["dosetap_schedule_timezone"] as? String,
                "America/Los_Angeles"
            )
            let absoluteDeadline = try XCTUnwrap(originalDeadlines[identifier])
            let nextDate = try XCTUnwrap(trigger.nextTriggerDate())
            XCTAssertEqual(nextDate.timeIntervalSince1970, absoluteDeadline, accuracy: 1)
            XCTAssertEqual(
                trigger.dateComponents.timeZone?.secondsFromGMT(for: nextDate),
                environment.timeZone.secondsFromGMT(for: nextDate)
            )
        }
    }

    func test_absoluteComponentsRoundTripAcrossDstZones() throws {
        let formatter = ISO8601DateFormatter()
        let instants = try [
            "2026-03-08T06:59:30Z",
            "2026-03-08T07:01:30Z",
            "2026-10-25T00:59:30Z",
            "2026-10-25T01:01:30Z",
        ].map { try XCTUnwrap(formatter.date(from: $0)) }
        let zones = try [
            "America/New_York",
            "Europe/Berlin",
            "Pacific/Auckland",
        ].map { try XCTUnwrap(TimeZone(identifier: $0)) }

        for zone in zones {
            for instant in instants {
                let components = AlarmService.absoluteDateComponents(for: instant, in: zone)
                let rebuilt = try XCTUnwrap(components.date)
                XCTAssertEqual(rebuilt.timeIntervalSince1970, instant.timeIntervalSince1970, accuracy: 1)
                XCTAssertEqual(
                    components.timeZone?.secondsFromGMT(for: instant),
                    zone.secondsFromGMT(for: instant)
                )
            }
        }
    }

    func testBackgroundSnoozeFinishesAfterTheAsynchronousActionExactlyOnce() async {
        for accepted in [false, true] {
            let service = makeService(client: FakeNotificationCenter(), environment: makeEnvironment())
            var order: [String] = []
            service.configureNotificationSnoozeHandler {
                order.append("began")
                await Task.yield()
                order.append("finished")
                return accepted
            }
            await service.respondToAlarmNotification(
                notificationId: AlarmService.NotificationID.dose2Alarm,
                category: "dosetap_alarm", actionId: "dosetap_alarm_snooze"
            ) { order.append("completed") }
            XCTAssertEqual(order, ["began", "finished", "completed"])
        }
    }

    func testLateFollowupSnoozesFromActionTimeWithinFinalBoundary() async throws {
        for minutes in [5, 10] {
            let client = FakeNotificationCenter(), env = makeEnvironment()
            let alarm = makeService(client: client, environment: env, snoozeMinutes: minutes)
            let first = env.now.addingTimeInterval(-160 * 60)
            let target = first.addingTimeInterval(165 * 60)
            guard case .scheduled = await alarm.scheduleDose2Alarm(at: target, dose1Time: first) else {
                return XCTFail("Initial alarm")
            }
            env.now = target.addingTimeInterval(Double(minutes + 1) * 60)
            let desired = env.now.addingTimeInterval(Double(minutes) * 60)
            let actual = await alarm.snoozeAlarm(dose1Time: first)
            XCTAssertEqual(actual, desired)
            XCTAssertEqual(alarm.snoozeCount, 1)
            XCTAssertEqual(wakeNotificationDeadlines(client)[AlarmService.NotificationID.dose2Alarm], desired.timeIntervalSince1970)
            env.now = first.addingTimeInterval(225 * 60 - Double(minutes) * 60 + 1)
            let overBoundary = await alarm.snoozeAlarm(dose1Time: first)
            XCTAssertNil(overBoundary)
            XCTAssertEqual(alarm.snoozeCount, 1)
            XCTAssertEqual(alarm.targetWakeTime, desired)
        }
    }

    func test_repeatedSnoozeReplacesWakeOnlyAndPreservesSafetyReminders() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let dose1 = environment.now.addingTimeInterval(-160 * 60)
        let initialTarget = environment.now.addingTimeInterval(10 * 60)

        guard case .scheduled = await service.scheduleDose2Alarm(
            at: initialTarget,
            dose1Time: dose1
        ) else {
            return XCTFail("Expected initial wake scheduling to verify")
        }
        guard case .scheduled = await service.scheduleDose2Reminders(dose1Time: dose1) else {
            return XCTFail("Expected reminder scheduling to verify")
        }

        let expectedReminderIDs: Set<String> = [
            AlarmService.NotificationID.windowWarning15,
            AlarmService.NotificationID.windowWarning5,
        ]
        XCTAssertEqual(pendingReminderIDs(client), expectedReminderIDs)

        let firstTarget = await service.snoozeAlarm(dose1Time: dose1)
        XCTAssertEqual(firstTarget, initialTarget.addingTimeInterval(10 * 60))
        XCTAssertEqual(service.snoozeCount, 1)
        XCTAssertEqual(pendingReminderIDs(client), expectedReminderIDs)

        let secondTarget = await service.snoozeAlarm(dose1Time: dose1)
        XCTAssertEqual(secondTarget, initialTarget.addingTimeInterval(20 * 60))
        XCTAssertEqual(service.snoozeCount, 2)
        XCTAssertEqual(pendingReminderIDs(client), expectedReminderIDs)
        XCTAssertEqual(
            Set(client.requestsByIdentifier.keys).intersection(AlarmService.wakeNotificationIdentifiers),
            Set(AlarmService.wakeNotificationIdentifiers)
        )
    }

    func test_snoozePrunesOnlyTheNowExpiredWindowOpenReminder() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let dose1 = environment.now.addingTimeInterval(-140 * 60)
        let initialTarget = environment.now.addingTimeInterval(25 * 60)

        guard case .scheduled = await service.scheduleDose2Alarm(
            at: initialTarget,
            dose1Time: dose1
        ) else {
            return XCTFail("Expected initial wake scheduling to verify")
        }
        guard case .scheduled = await service.scheduleDose2Reminders(dose1Time: dose1) else {
            return XCTFail("Expected reminder scheduling to verify")
        }
        XCTAssertEqual(
            pendingReminderIDs(client),
            Set(AlarmService.reminderNotificationIdentifiers)
        )

        // Move just into the active window. Window-open is now stale, while the
        // late safety warnings must survive a wake-target snooze.
        environment.now = environment.now.addingTimeInterval(11 * 60)
        let snoozedTarget = await service.snoozeAlarm(dose1Time: dose1)

        XCTAssertEqual(snoozedTarget, initialTarget.addingTimeInterval(10 * 60))
        XCTAssertEqual(
            pendingReminderIDs(client),
            [
                AlarmService.NotificationID.windowWarning15,
                AlarmService.NotificationID.windowWarning5,
            ]
        )
    }

    func test_snoozePolicyBlocksNoDose1BeforeWindowNearCloseAndClosed() async throws {
        let noDoseClient = FakeNotificationCenter()
        let noDoseEnvironment = makeEnvironment()
        let noDoseService = makeService(client: noDoseClient, environment: noDoseEnvironment)
        let noDoseResult = await noDoseService.snoozeAlarm(dose1Time: nil)
        XCTAssertNil(noDoseResult)
        XCTAssertTrue(noDoseClient.requestsByIdentifier.isEmpty)

        await assertSnoozeBlocked(
            elapsedMinutes: 140,
            expectedPhase: .beforeWindow,
            expectedReminderIDs: Set(AlarmService.reminderNotificationIdentifiers)
        )
        await assertSnoozeBlocked(
            elapsedMinutes: 230,
            expectedPhase: .nearClose,
            expectedReminderIDs: [AlarmService.NotificationID.windowWarning5]
        )
        await assertSnoozeBlocked(
            elapsedMinutes: 245,
            expectedPhase: .closed,
            expectedReminderIDs: []
        )
    }

    func test_reconcileWithNoPersistedIntentIsCleanNoOp() async throws {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)

        let report = await service.reconcilePendingRequests(reason: .appActive)

        guard case .notNeeded(let wakeReason) = report.wakeResult,
              case .notNeeded(let reminderReason) = report.reminderResult else {
            return XCTFail("No active session should reconcile as a no-op")
        }
        XCTAssertEqual(wakeReason, "No persisted alarm schedule")
        XCTAssertEqual(reminderReason, "No persisted alarm schedule")
        XCTAssertNil(service.lastSchedulingError)
    }

    private func assertSnoozeBlocked(
        elapsedMinutes: Int,
        expectedPhase: DoseWindowPhase,
        expectedReminderIDs: Set<String>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let client = FakeNotificationCenter()
        let environment = makeEnvironment()
        let service = makeService(client: client, environment: environment)
        let dose1 = environment.now.addingTimeInterval(-Double(elapsedMinutes) * 60)
        let initialTarget = environment.now.addingTimeInterval(10 * 60)
        let phase = DoseWindowCalculator(now: { environment.now }).context(
            dose1At: dose1,
            dose2TakenAt: nil,
            dose2Skipped: false,
            snoozeCount: 0
        ).phase
        XCTAssertEqual(phase, expectedPhase, file: file, line: line)

        guard case .scheduled = await service.scheduleDose2Alarm(
            at: initialTarget,
            dose1Time: dose1
        ) else {
            return XCTFail("Expected test precondition schedule to verify", file: file, line: line)
        }
        _ = await service.scheduleDose2Reminders(dose1Time: dose1)
        XCTAssertEqual(
            pendingReminderIDs(client),
            expectedReminderIDs,
            file: file,
            line: line
        )
        let before = notificationDeadlines(client.requestsByIdentifier)

        let result = await service.snoozeAlarm(dose1Time: dose1)

        XCTAssertNil(result, file: file, line: line)
        XCTAssertEqual(service.targetWakeTime, initialTarget, file: file, line: line)
        XCTAssertEqual(service.snoozeCount, 0, file: file, line: line)
        XCTAssertEqual(notificationDeadlines(client.requestsByIdentifier), before, file: file, line: line)
        XCTAssertEqual(
            pendingReminderIDs(client),
            expectedReminderIDs,
            file: file,
            line: line
        )
    }

    private func makeEnvironment(
        timeZoneID: String = "America/New_York"
    ) -> TestEnvironment {
        TestEnvironment(
            now: Date().addingTimeInterval(5),
            timeZone: TimeZone(identifier: timeZoneID)!
        )
    }

    private func makeDefaults() -> UserDefaults {
        let domain = "AlarmSchedulingTests.\(UUID().uuidString)"
        defaultsDomains.append(domain)
        let defaults = UserDefaults(suiteName: domain)!
        defaults.removePersistentDomain(forName: domain)
        return defaults
    }

    private func makeService(
        client: FakeNotificationCenter,
        environment: TestEnvironment,
        defaults: UserDefaults? = nil,
        snoozeMinutes: Int = 10,
        alarmPreferences: DiaryPreferences? = nil
    ) -> AlarmService {
        let configuration = AlarmConfiguration(
            notificationsEnabled: true,
            windowOpenAlert: true,
            fifteenMinWarning: true,
            fiveMinWarning: true,
            soundEnabled: false,
            criticalAlertsEnabled: false,
            snoozeDurationMinutes: snoozeMinutes,
            maxSnoozes: 3
        )
        return AlarmService(
            notificationClient: client,
            defaults: defaults ?? makeDefaults(),
            nowProvider: { environment.now },
            timeZoneProvider: { environment.timeZone },
            configurationProvider: {
                var current = configuration
                current.notificationsEnabled = environment.notificationsEnabled
                return current
            },
            alarmPreferences: alarmPreferences,
            activeSessionIDProvider: { environment.activeSessionID },
            repositoryProvider: { environment.repository }
        )
    }

    private func pendingReminderIDs(_ client: FakeNotificationCenter) -> Set<String> {
        Set(client.requestsByIdentifier.keys).intersection(AlarmService.reminderNotificationIdentifiers)
    }

    private func wakeNotificationDeadlines(
        _ client: FakeNotificationCenter
    ) -> [String: TimeInterval] {
        notificationDeadlines(
            client.requestsByIdentifier.filter {
                AlarmService.wakeNotificationIdentifiers.contains($0.key)
            }
        )
    }

    private func notificationDeadlines(
        _ requests: [String: UNNotificationRequest]
    ) -> [String: TimeInterval] {
        Dictionary(uniqueKeysWithValues: requests.compactMap { identifier, request in
            guard let number = request.content.userInfo["dosetap_absolute_deadline"] as? NSNumber else {
                return nil
            }
            return (identifier, number.doubleValue)
        })
    }
}

// MARK: - Timeline Filtering Tests

@MainActor
final class TimelineFilteringTests: XCTestCase {
    func test_eventStorageFiltersDeletedSessionDates() async throws {
        let storage = EventStorage.shared
        storage.clearAllData()
        
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler())
        repo.setDose1Time(Date())
        let sessionDate = repo.currentSessionDateString()
        
        XCTAssertTrue(storage.filterExistingSessionDates([sessionDate]).contains(sessionDate))
        
        repo.deleteSession(sessionDate: sessionDate)
        XCTAssertFalse(storage.filterExistingSessionDates([sessionDate]).contains(sessionDate))
    }
}

// MARK: - Timeline Dual-Storage Integration Tests (DISABLED - SQLiteStorage is unavailable)

#if false
@MainActor
final class TimelineDualStorageIntegrationTests: XCTestCase {
    private let eventStorage = EventStorage.shared
    private let sqlStorage = SQLiteStorage.shared
    
    override func setUp() async throws {
        eventStorage.clearAllData()
        sqlStorage.clearAllData()
    }
    
    override func tearDown() async throws {
        eventStorage.clearAllData()
        sqlStorage.clearAllData()
    }
    
    func test_timelineDropsSessionsMissingFromEventStorage() async throws {
        let repo = SessionRepository(storage: eventStorage, notificationScheduler: FakeNotificationScheduler())
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        
        let now = Date()
        repo.setDose1Time(now)
        let realSessionDate = repo.currentSessionDateString()
        sqlStorage.logEvent(sessionDate: realSessionDate, type: "dose1", timestamp: now)
        
        let ghostDate = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let ghostSessionDate = formatter.string(from: ghostDate)
        sqlStorage.logEvent(sessionDate: ghostSessionDate, type: "dose1", timestamp: ghostDate)
        
        let viewModel = TimelineViewModel()
        await viewModel.load()
        
        let visibleDates = Set(viewModel.groupedSessions.keys.map { formatter.string(from: $0) })
        XCTAssertTrue(visibleDates.contains(realSessionDate), "Timeline should include sessions present in EventStorage + SQLiteStorage")
        XCTAssertFalse(visibleDates.contains(ghostSessionDate), "Timeline should drop sessions missing from EventStorage (soft-deleted)")
    }
}
#endif
