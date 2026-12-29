//
//  DataIntegrityTests.swift
//  DoseTapTests
//
//  SleepPlanStore template tests and data integrity / cascade tests.
//  Extracted from DoseTapTests.swift for maintainability.
//

import XCTest
import Combine
import SQLite3
@testable import DoseTap
import DoseCore

// MARK: - Sleep Plan Store Template Tests

@MainActor
final class SleepPlanStoreTemplateTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: SleepPlanStore!

    override func setUp() async throws {
        suiteName = "SleepPlanStoreTemplateTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        store = SleepPlanStore(userDefaults: defaults)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func test_nightlyWakeOverridePreservesTypicalWeekAndRestoresItWhenCleared() async throws {
        let key = "2026-09-04"
        let nextKey = "2026-09-05"
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let scheduleBefore = try encoder.encode(store.schedule)
        let usualWake = try XCTUnwrap(store.wakeByDate(for: key, tz: zone))
        let nextWake = store.wakeByDate(for: nextKey, tz: zone)
        let changedWake = usualWake.addingTimeInterval(3600)
        store.setTonightOverride(sessionKey: key, wakeBy: changedWake)
        XCTAssertEqual(store.wakeByDate(for: key, tz: zone), changedWake)
        XCTAssertEqual(store.wakeByDate(for: nextKey, tz: zone), nextWake)
        XCTAssertEqual(try encoder.encode(store.schedule), scheduleBefore)
        let restored = SleepPlanStore(userDefaults: defaults)
        XCTAssertEqual(restored.overrideForSession(key), changedWake)
        restored.setTonightOverride(sessionKey: key, wakeBy: nil)
        XCTAssertEqual(restored.wakeByDate(for: key, tz: zone), usualWake)
    }

    func testDisabledDayEditorUsesNextWakeDateWithoutCreatingDeadlineAndExportHonorsOverride() throws {
        store.updateEntry(weekday: 6, wakeTime: makeTime(hour: 7, minute: 0), enabled: false)
        let zone = TimeZone(identifier: "America/New_York")!
        let key = "2026-09-24"
        let suggestion = try XCTUnwrap(store.wakeEditorDate(for: key, tz: zone))
        XCTAssertEqual(suggestion, ISO8601DateFormatter().date(from: "2026-09-25T11:00:00Z"))
        XCTAssertNil(store.wakeByDate(for: key, tz: zone))
        XCTAssertNil(store.wakeExportContext(for: key, tz: zone))
        store.setTonightOverride(sessionKey: key, wakeBy: suggestion.addingTimeInterval(3600))
        let context = try XCTUnwrap(store.wakeExportContext(for: key, tz: zone))
        XCTAssertEqual(context.wakeDate, suggestion.addingTimeInterval(3600))
        XCTAssertEqual(context.minutesAfterMidnight, 480)
        XCTAssertEqual(context.dayType, "one_night_override")
        store.updateEntry(weekday: 6, wakeTime: makeTime(hour: 5, minute: 0), enabled: true)
        XCTAssertEqual(store.wakeExportContext(for: key, tz: zone)?.minutesAfterMidnight, 480)
    }

    func testTimezoneOnlyCanonicalChangePublishesAndChangesDeadline() throws {
        let storage = EventStorage.inMemory()
        let repository = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler())
        var plan = try repository.workWakeSchedule()
        plan.timeZoneIdentifier = "UTC"; plan.weeklySchedule = TypicalWeekSchedule()
        XCTAssertTrue(repository.saveWorkWakeSchedule(plan).isCommitted)
        let projection = SleepPlanStore(userDefaults: defaults, repository: repository)
        let first = projection.wakeByDate(for: "2026-09-24")
        var publications = 0
        let subscription = projection.objectWillChange.sink { publications += 1 }
        plan = try repository.workWakeSchedule(); plan.timeZoneIdentifier = "America/New_York"
        XCTAssertTrue(repository.saveWorkWakeSchedule(plan).isCommitted)
        XCTAssertGreaterThan(publications, 0)
        XCTAssertEqual(projection.wakeByDate(for: "2026-09-24")?.timeIntervalSince(first!), 4 * 3600)
        subscription.cancel()
    }

    func testCanonicalWeeklySaveReopensAndOverridesLegacyPreferencesWithoutChangingMedication() throws {
        let storage = EventStorage.inMemory()
        let repository = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler())
        let canonical = SleepPlanStore(userDefaults: defaults, repository: repository)
        var plan = try repository.workWakeSchedule()
        plan.timeZoneIdentifier = "America/New_York"
        plan.workingWeekdays = [3, 5, 7]
        plan.weeklySchedule = TypicalWeekSchedule(entries: (1...7).map {
            TypicalWeekEntry(weekdayIndex: $0, wakeByHour: 5, wakeByMinute: 45, enabled: $0 != 6)
        })
        plan.exceptions["2026-09-26"] = WorkWakeException(isWorking: false, wakeMinutes: nil)
        XCTAssertTrue(repository.saveWorkWakeSchedule(plan).isCommitted)
        XCTAssertEqual(canonical.schedule, plan.weeklySchedule)
        let reopened = SleepPlanStore(userDefaults: defaults, repository: repository)
        XCTAssertEqual(reopened.schedule, plan.weeklySchedule)
        XCTAssertEqual(try repository.workWakeSchedule().workingWeekdays, [3, 5, 7])
        XCTAssertNil(reopened.wakeByDate(for: "2026-09-24"))
        XCTAssertNil(reopened.plan(for: "2026-09-24"))
        XCTAssertEqual(reopened.wakeByDate(for: "2026-09-25", tz: TimeZone(secondsFromGMT: 0)!),
                       ISO8601DateFormatter().date(from: "2026-09-26T09:45:00Z"))
        let override = Date(timeIntervalSince1970: 1_800_000_000)
        reopened.setTonightOverride(sessionKey: "2026-09-24", wakeBy: override)
        XCTAssertEqual(reopened.wakeByDate(for: "2026-09-24"), override)
        reopened.setTonightOverride(sessionKey: "2026-09-24", wakeBy: nil)
        XCTAssertNil(reopened.wakeByDate(for: "2026-09-24"))
        XCTAssertTrue(storage.fetchDoseEvents(sessionId: nil, sessionDate: "2026-09-24").isEmpty)
        XCTAssertEqual(try repository.workWakeSchedule().exceptions, plan.exceptions)
    }

    func testFailedUnifiedSaveKeepsAllPreviousScheduleFieldsAndProjection() throws {
        let storage = EventStorage.inMemory()
        let repository = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler())
        let canonical = SleepPlanStore(userDefaults: defaults, repository: repository)
        var first = try repository.workWakeSchedule()
        first.weeklySchedule = TypicalWeekSchedule()
        first.workingWeekdays = [3, 5]
        XCTAssertTrue(repository.saveWorkWakeSchedule(first).isCommitted)
        let saved = try repository.workWakeSchedule()
        var draft = saved
        draft.weeklySchedule?.entries[0].enabled = false
        draft.workingWeekdays = [7]
        storage.medicationFaultInjector = { $0 == .commit ? MedicationStorageInjectedFailure(code: .io, detail: "synthetic failure") : nil }
        XCTAssertFalse(repository.saveWorkWakeSchedule(draft).isCommitted)
        XCTAssertEqual(try repository.workWakeSchedule(), saved)
        XCTAssertEqual(canonical.schedule, saved.weeklySchedule)
        storage.medicationFaultInjector = nil
        XCTAssertTrue(repository.saveWorkWakeSchedule(draft).isCommitted)
        XCTAssertEqual(canonical.schedule, draft.weeklySchedule)
        XCTAssertFalse(repository.saveWorkWakeSchedule(saved).isCommitted)
        XCTAssertEqual(canonical.schedule, draft.weeklySchedule)
    }

    func test_applyWorkWeekTemplate_assignsWorkdaysAndOffdays() async {
        let workWake = makeTime(hour: 5, minute: 45)
        let offWake = makeTime(hour: 8, minute: 30)
        let workdays: Set<Int> = [2, 4, 6] // Mon/Wed/Fri

        store.applyWorkWeekTemplate(
            workdays: workdays,
            workdayWake: workWake,
            offdayWake: offWake,
            offdaysEnabled: true
        )

        for weekday in 1...7 {
            let entry = store.schedule.entry(for: weekday)
            if workdays.contains(weekday) {
                XCTAssertEqual(entry.wakeByHour, 5)
                XCTAssertEqual(entry.wakeByMinute, 45)
                XCTAssertTrue(entry.enabled)
            } else {
                XCTAssertEqual(entry.wakeByHour, 8)
                XCTAssertEqual(entry.wakeByMinute, 30)
                XCTAssertTrue(entry.enabled)
            }
        }
    }

    func test_applyWorkWeekTemplate_respectsOffdayEnabledFlag() async {
        let workWake = makeTime(hour: 6, minute: 0)
        let offWake = makeTime(hour: 9, minute: 0)

        store.applyWorkWeekTemplate(
            workdays: [2, 3, 4],
            workdayWake: workWake,
            offdayWake: offWake,
            offdaysEnabled: false
        )

        XCTAssertTrue(store.schedule.entry(for: 2).enabled)
        XCTAssertTrue(store.schedule.entry(for: 3).enabled)
        XCTAssertTrue(store.schedule.entry(for: 4).enabled)
        XCTAssertFalse(store.schedule.entry(for: 1).enabled)
        XCTAssertFalse(store.schedule.entry(for: 5).enabled)
        XCTAssertFalse(store.schedule.entry(for: 6).enabled)
        XCTAssertFalse(store.schedule.entry(for: 7).enabled)
    }

    private func makeTime(hour: Int, minute: Int) -> Date {
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        components.second = 0
        return Calendar.current.date(from: components) ?? Date()
    }
}

// List both supply reminders explicitly so omitting one from the service's
// cancellation list still fails the reset tests.
@MainActor
private var expectedResetNotificationIDs: Set<String> {
    Set(SessionRepository.sessionNotificationIdentifiers + [
        SupplyReminderService.requestID, SupplyReminderService.followUpRequestID
    ])
}

@MainActor
final class StorageResetFailureTests: XCTestCase {
    private func fixture(path: String = ":memory:") throws -> (EventStorage, SessionRepository, FakeNotificationScheduler) {
        let storage = EventStorage(dbPath: path)
        let scheduler = FakeNotificationScheduler()
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-10T22:00:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let repository = SessionRepository(storage: storage, notificationScheduler: scheduler,
            clock: { now }, timeZoneProvider: { zone })
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        let observation = try DaytimeCheckIn(assessedAt: now, recordedAt: now,
            timeZoneIdentifier: "UTC", response: 4)
        try repository.saveDaytimeCheckIn(observation)
        var prompts = DaytimePromptLedger()
        try prompts.configure(hour: 14, minute: 0, timeZone: "UTC", enabled: true, at: now)
        try repository.saveDaytimePrompts(prompts)
        scheduler.reset()
        return (storage, repository, scheduler)
    }

    func test_failedClearMustPreserveSessionDaytimeRecordsAndNotifications() throws {
        let (storage, repository, scheduler) = try fixture()
        let observations = try repository.daytimeCheckIns().revisions
        let prompts = try repository.daytimePrompts()
        let doseTime = repository.dose1Time
        let sessionID = try XCTUnwrap(repository.activeSessionId)
        let sessionDate = try XCTUnwrap(repository.activeSessionDate)
        XCTAssertEqual(sqlite3_exec(storage.db,
            "CREATE TRIGGER reject_reset_dose_delete BEFORE DELETE ON dose_events BEGIN SELECT RAISE(ABORT, 'synthetic reset failure'); END",
            nil, nil, nil), SQLITE_OK)
        scheduler.reset()
        var publications = 0
        let subscription = repository.sessionDidChange.sink { publications += 1 }
        XCTAssertFalse(repository.clearAllData())
        XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: sessionDate), 1)
        XCTAssertEqual(storage.fetchRowCount(table: "current_session", sessionDate: sessionDate), 1,
            "A failed reset must preserve the active session row")
        XCTAssertEqual(try repository.daytimeCheckIns().revisions, observations,
            "A later failed deletion must roll back the earlier daytime deletion")
        XCTAssertEqual(try repository.daytimePrompts(), prompts)
        XCTAssertEqual(repository.activeSessionId, sessionID)
        XCTAssertEqual(repository.dose1Time, doseTime)
        XCTAssertEqual(repository.dataResetGeneration, 0)
        XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty,
            "A failed reset must preserve the retained session's reminders")
        XCTAssertEqual(publications, 0)
        subscription.cancel()
    }

    func test_beginDeleteAndCommitFailuresPreserveSessionAndDaytimeStateUntilRetry() throws {
        for point: MedicationStorageFaultPoint in [.begin, .delete, .commit] {
            let (storage, repository, scheduler) = try fixture()
            let sessionID = repository.activeSessionId
            let date = try XCTUnwrap(repository.activeSessionDate)
            let observations = try repository.daytimeCheckIns().revisions
            let prompts = try repository.daytimePrompts()
            var publications = 0
            let subscription = repository.sessionDidChange.sink { publications += 1 }
            storage.medicationFaultInjector = { candidate in
                candidate == point ? .init(code: .io, sqliteCode: SQLITE_IOERR, detail: "Synthetic reset failure") : nil
            }
            XCTAssertFalse(repository.clearAllData())
            XCTAssertEqual(repository.lastDataResetFailure?.stage, String(describing: point))
            XCTAssertFalse(try XCTUnwrap(repository.lastDataResetFailure).rollbackFailed)
            XCTAssertEqual(repository.activeSessionId, sessionID)
            XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: date), 1)
            XCTAssertEqual(storage.fetchRowCount(table: "current_session", sessionDate: date), 1)
            XCTAssertEqual(try repository.daytimeCheckIns().revisions, observations)
            XCTAssertEqual(try repository.daytimePrompts(), prompts)
            XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty)
            XCTAssertEqual(publications, 0)
            XCTAssertEqual(repository.dataResetGeneration, 0)
            storage.medicationFaultInjector = nil
            XCTAssertTrue(repository.clearAllData(), "A failed reset remains explicitly retryable")
            XCTAssertEqual(publications, 1)
            XCTAssertEqual(repository.dataResetGeneration, 1)
            subscription.cancel()
        }
    }

    func test_rollbackFailureDisablesWritesAndReopenRetainsCommittedRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("reset.sqlite").path
        let (storage, repository, scheduler) = try fixture(path: path)
        let date = try XCTUnwrap(repository.activeSessionDate)
        let observations = try repository.daytimeCheckIns().revisions
        let prompts = try repository.daytimePrompts()
        let sessionID = repository.activeSessionId
        storage.medicationFaultInjector = { point in
            [.commit, .rollback].contains(point) ? .init(code: .io, sqliteCode: SQLITE_IOERR, detail: "Synthetic reset failure") : nil
        }
        XCTAssertFalse(repository.clearAllData())
        XCTAssertTrue(try XCTUnwrap(repository.lastDataResetFailure).rollbackFailed)
        let fatalFailure = try XCTUnwrap(repository.lastDataResetFailure)
        XCTAssertFalse(repository.clearAllData(), "Retry cannot recover a disabled database handle")
        XCTAssertEqual(repository.lastDataResetFailure, fatalFailure)
        XCTAssertTrue(try XCTUnwrap(repository.lastDataResetFailure).rollbackFailed)
        XCTAssertTrue(try XCTUnwrap(repository.lastDataResetFailure).localizedDescription.contains("Restart DoseTap"))
        XCTAssertEqual(repository.activeSessionId, sessionID)
        XCTAssertNil(storage.db)
        XCTAssertNotNil(storage.databaseInitializationFailure)
        XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty)
        XCTAssertEqual(repository.dataResetGeneration, 0)
        XCTAssertFalse(repository.setDose1Time(try XCTUnwrap(observations.first).recordedAt).isCommitted)
        let reopened = EventStorage(dbPath: path)
        XCTAssertNil(reopened.databaseInitializationFailure)
        XCTAssertEqual(reopened.fetchRowCount(table: "dose_events", sessionDate: date), 1)
        let restored = SessionRepository(storage: reopened)
        XCTAssertEqual(try restored.daytimeCheckIns().revisions, observations)
        XCTAssertEqual(try restored.daytimePrompts(), prompts)
    }

    func test_successfulResetClearsNewLedgersPublishesOnceAndRetainsSchemaVersion() throws {
        let (storage, repository, scheduler) = try fixture()
        let date = try XCTUnwrap(repository.activeSessionDate), version = storage.getSchemaVersion()
        var publications = 0
        let subscription = repository.sessionDidChange.sink { publications += 1 }
        XCTAssertTrue(repository.clearAllData())
        XCTAssertNil(repository.lastDataResetFailure)
        XCTAssertNil(repository.activeSessionId)
        XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: date), 0)
        XCTAssertEqual(storage.fetchRowCount(table: "current_session", sessionDate: date), 0)
        XCTAssertTrue(try repository.daytimeCheckIns().revisions.isEmpty)
        XCTAssertEqual(try repository.daytimePrompts(), DaytimePromptLedger())
        XCTAssertEqual(storage.getSchemaVersion(), version)
        XCTAssertEqual(publications, 1)
        XCTAssertEqual(repository.dataResetGeneration, 1)
        XCTAssertEqual(Set(scheduler.cancelledIdentifiers), expectedResetNotificationIDs)
        subscription.cancel()
    }

    func test_nestedTransactionAndUnavailableHandleRejectResetWithoutSideEffects() throws {
        let (storage, repository, scheduler) = try fixture()
        let sessionID = repository.activeSessionId
        XCTAssertEqual(sqlite3_exec(storage.db, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(repository.clearAllData())
        XCTAssertEqual(repository.lastDataResetFailure?.stage, "preflight")
        XCTAssertEqual(sqlite3_get_autocommit(storage.db), 0, "Reset must not finish its caller's transaction")
        XCTAssertEqual(sqlite3_exec(storage.db, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close_v2(storage.db), SQLITE_OK)
        storage.db = nil
        XCTAssertFalse(repository.clearAllData())
        XCTAssertEqual(repository.lastDataResetFailure?.stage, "preflight")
        XCTAssertEqual(repository.activeSessionId, sessionID)
        XCTAssertEqual(repository.dataResetGeneration, 0)
        XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty)
    }

    func test_cleanupWarningPersistsForIndependentFailuresAndIsAbsentOnSuccess() async throws {
        for (newSession, daytimeVerified, alarmsVerified, expectsWarning) in [
            (true, false, true, true), (true, true, true, false), (false, true, false, true), (false, true, true, false)
        ] {
            let suite = "StorageResetFailureTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let (_, repository, _) = try fixture()
            let doseAt = try XCTUnwrap(repository.dose1Time)
            XCTAssertTrue(repository.clearAllData())
            let generation = repository.dataResetGeneration
            if newSession { XCTAssertTrue(repository.setDose1Time(doseAt).isCommitted) }
            var alarmChecks = 0
            await DataResetPresentation.finishCleanup(repository: repository, generation: generation,
                daytimeCleanup: Task { daytimeVerified }, verifyAlarms: {
                    alarmChecks += 1
                    return alarmsVerified
                }, defaults: defaults)
            let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(reopened.string(forKey: DataResetPresentation.warningKey),
                expectsWarning ? DataResetPresentation.cleanupWarning : nil)
            XCTAssertEqual(alarmChecks, newSession ? 0 : 1)
        }
    }

    func test_laterResetSuppressesObsoleteCleanupWarningsAtBothAwaitBoundaries() async throws {
        for resetDuringDaytime in [true, false] {
            let suite = "StorageResetFailureTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let (_, repository, _) = try fixture()
            XCTAssertTrue(repository.clearAllData())
            let generation = repository.dataResetGeneration
            let daytime = Task { @MainActor in
                if resetDuringDaytime { XCTAssertTrue(repository.clearAllData()) }
                return !resetDuringDaytime
            }
            var alarmChecks = 0
            await DataResetPresentation.finishCleanup(repository: repository, generation: generation,
                daytimeCleanup: daytime, verifyAlarms: {
                    alarmChecks += 1
                    XCTAssertTrue(repository.clearAllData())
                    return false
                }, defaults: defaults)
            XCTAssertEqual(repository.dataResetGeneration, generation + 1)
            XCTAssertNil(defaults.string(forKey: DataResetPresentation.warningKey))
            XCTAssertEqual(alarmChecks, resetDuringDaytime ? 0 : 1)
        }
    }
}

// MARK: - Data Integrity Tests

/// Data integrity tests that verify cascade behaviors and notification lifecycle.
/// These tests protect against P0 bugs: ghost doses, orphan notifications, data corruption.
///
/// Uses a deterministic clock (23:00 UTC) to avoid flaky failures when CI runs
/// near the 18:00 session rollover boundary.
@MainActor
final class DataIntegrityTests: XCTestCase {
    
    private var storage: EventStorage!
    private var repo: SessionRepository!
    private var fakeScheduler: FakeNotificationScheduler!
    private var previousPrepTimeMinutes: Int!
    /// Fixed reference time: 23:00 UTC — 5 hours past rollover, so offsets up to -300 min stay in-session.
    private var fixedNow: Date!
    
    override func setUp() async throws {
        previousPrepTimeMinutes = UserSettingsManager.shared.prepTimeMinutes
        UserSettingsManager.shared.prepTimeMinutes = 18 * 60
        fixedNow = ISO8601DateFormatter().date(from: "2026-01-15T23:00:00Z")!
        let now = fixedNow!
        storage = EventStorage.shared
        fakeScheduler = FakeNotificationScheduler()
        repo = SessionRepository(
            storage: storage,
            notificationScheduler: fakeScheduler,
            clock: { now },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        storage.clearAllData()
        repo.reload()
    }
    
    override func tearDown() async throws {
        storage.clearAllData()
        UserSettingsManager.shared.prepTimeMinutes = previousPrepTimeMinutes
    }
    
    // MARK: - SQLite Configuration Tests
    
    func test_sqlite_foreignKeysEnabled() async throws {
        let fkEnabled = storage.isForeignKeysEnabled()
        XCTAssertTrue(fkEnabled, 
            "PRAGMA foreign_keys must be ON for cascade delete to work. " +
            "Without FK enforcement, tests can pass accidentally.")
    }
    
    func test_schemaUsesManualCascade_documented() async throws {
        let tablesRequiringManualCascade = [
            "sleep_events",
            "dose_events",
            "pre_sleep_logs",
            "morning_checkins",
            "checkin_submissions",
            "medication_events",
            "symptom_events",
            "symptom_command_log",
            "symptom_summaries"
        ]
        
        XCTAssertEqual(tablesRequiringManualCascade.count, 9,
            "If you added a new table, add it to manual cascade in deleteSession()")
    }
    
    // MARK: - Cascade Delete Tests
    
    func test_sessionDelete_cascadesToDoseEvents() async throws {
        let now = fixedNow!
        let dose1Time = now.addingTimeInterval(-120 * 60)
        repo.setDose1Time(dose1Time)
        
        let sessionDate = repo.currentSessionDateString()
        XCTAssertNotNil(repo.dose1Time, "Dose 1 should exist before delete")
        
        repo.deleteSession(sessionDate: sessionDate)
        
        XCTAssertNil(repo.dose1Time, "Dose 1 should be nil after cascade delete")
        XCTAssertNil(repo.dose2Time, "Dose 2 should be nil after cascade delete")
        XCTAssertNil(repo.activeSessionDate, "Session should be nil after delete")
        
        repo.reload()
        XCTAssertNil(repo.dose1Time, "Dose 1 should remain nil after reload - cascade persisted")
    }
    
    func test_sessionDelete_cascadesBothDoses() async throws {
        let now = fixedNow!
        let dose1Time = now.addingTimeInterval(-180 * 60)
        let dose2Time = now.addingTimeInterval(-15 * 60)
        
        repo.setDose1Time(dose1Time)
        repo.setDose2Time(dose2Time)
        
        let sessionDate = repo.currentSessionDateString()
        
        XCTAssertNotNil(repo.dose1Time, "Dose 1 should exist")
        XCTAssertNotNil(repo.dose2Time, "Dose 2 should exist")
        
        repo.deleteSession(sessionDate: sessionDate)
        
        XCTAssertNil(repo.dose1Time, "Dose 1 should cascade delete")
        XCTAssertNil(repo.dose2Time, "Dose 2 should cascade delete")
        
        repo.reload()
        XCTAssertNil(repo.dose1Time, "No ghost dose1 in storage")
        XCTAssertNil(repo.dose2Time, "No ghost dose2 in storage")
    }
    
    func test_sessionDelete_resetsEphemeralState() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        repo.incrementSnooze()
        repo.incrementSnooze()
        repo.skipDose2()
        
        let sessionDate = repo.currentSessionDateString()
        
        XCTAssertEqual(repo.snoozeCount, 2, "Snooze count should be 2")
        XCTAssertTrue(repo.dose2Skipped, "Dose 2 should be skipped")
        
        repo.deleteSession(sessionDate: sessionDate)
        
        XCTAssertEqual(repo.snoozeCount, 0, "Snooze count should reset to 0")
        XCTAssertFalse(repo.dose2Skipped, "Skip state should reset to false")
    }
    
    // MARK: - Notification Cancellation Tests
    
    func test_deleteActiveSession_cancelsExactNotificationIdentifiers() async throws {
        let dose1Time = fixedNow.addingTimeInterval(-150 * 60)
        repo.setDose1Time(dose1Time)
        
        let sessionDate = repo.currentSessionDateString()
        XCTAssertNotNil(repo.activeSessionDate, "Session should exist")
        
        fakeScheduler.reset()
        repo.deleteSession(sessionDate: sessionDate)
        
        let cancelledSet = Set(fakeScheduler.cancelledIdentifiers)
        let expectedSet = Set(SessionRepository.sessionNotificationIdentifiers)
        
        XCTAssertEqual(cancelledSet, expectedSet,
            "Cancelled identifiers should exactly match SessionRepository.sessionNotificationIdentifiers")
        XCTAssertEqual(fakeScheduler.cancelledIdentifiers.count, 
                       SessionRepository.sessionNotificationIdentifiers.count,
            "Should cancel exactly \(SessionRepository.sessionNotificationIdentifiers.count) identifiers")
    }
    
    func test_deleteInactiveSession_doesNotCancelNotifications() async throws {
        repo.setDose1Time(fixedNow)
        XCTAssertNotNil(repo.activeSessionDate)
        
        fakeScheduler.reset()
        
        let pastSessionDate = "2024-01-01"
        repo.deleteSession(sessionDate: pastSessionDate)
        
        XCTAssertTrue(fakeScheduler.cancelledIdentifiers.isEmpty,
            "Deleting inactive session should NOT cancel notifications for active session")
    }
    
    func test_sessionNotificationIdentifiers_containsAllExpected() {
        let ids = SessionRepository.sessionNotificationIdentifiers
        
        XCTAssertTrue(ids.contains("dosetap_dose2_alarm"), "Missing dosetap_dose2_alarm")
        XCTAssertTrue(ids.contains("dosetap_dose2_pre_alarm"), "Missing dosetap_dose2_pre_alarm")
        XCTAssertTrue(ids.contains("dosetap_followup_1"), "Missing dosetap_followup_1")
        XCTAssertTrue(ids.contains("dosetap_followup_2"), "Missing dosetap_followup_2")
        XCTAssertTrue(ids.contains("dosetap_followup_3"), "Missing dosetap_followup_3")
        XCTAssertTrue(ids.contains("dosetap_second_dose"), "Missing dosetap_second_dose")
        XCTAssertTrue(ids.contains("dosetap_window_15min"), "Missing dosetap_window_15min")
        XCTAssertTrue(ids.contains("dosetap_window_5min"), "Missing dosetap_window_5min")
    }
    
    // MARK: - Database Cascade Assertions
    
    func test_sessionDelete_cascadesAllDependentTables() async throws {
        let sessionDate = storage.currentSessionDate()
        
        repo.setDose1Time(fixedNow.addingTimeInterval(-180 * 60))
        repo.setDose2Time(fixedNow.addingTimeInterval(-15 * 60))
        
        storage.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "bathroom",
            timestamp: fixedNow,
            colorHex: nil
        )
        storage.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "lights_out",
            timestamp: fixedNow,
            colorHex: nil
        )
        
        XCTAssertGreaterThan(storage.fetchRowCount(table: "sleep_events", sessionDate: sessionDate), 0,
            "Should have sleep events before delete")
        
        repo.deleteSession(sessionDate: sessionDate)
        
        XCTAssertEqual(storage.fetchRowCount(table: "sleep_events", sessionDate: sessionDate), 0,
            "sleep_events should have 0 rows after cascade delete")
        XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: sessionDate), 0,
            "dose_events should have 0 rows after cascade delete")
        XCTAssertEqual(storage.fetchRowCount(table: "medication_events", sessionDate: sessionDate), 0,
            "medication_events should have 0 rows after cascade delete")
        XCTAssertEqual(storage.fetchRowCount(table: "morning_checkins", sessionDate: sessionDate), 0,
            "morning_checkins should have 0 rows after cascade delete")
        XCTAssertEqual(storage.fetchRowCount(table: "pre_sleep_logs", sessionDate: sessionDate), 0,
            "pre_sleep_logs should have 0 rows after cascade delete")
        XCTAssertEqual(storage.fetchRowCount(table: "symptom_events", sessionDate: sessionDate), 0,
            "symptom_events should have 0 rows after cascade delete")
        
        XCTAssertNil(repo.dose1Time, "Repo dose1Time should be nil")
        XCTAssertNil(repo.dose2Time, "Repo dose2Time should be nil")
        XCTAssertNil(repo.activeSessionDate, "Repo activeSessionDate should be nil")
    }
    
    func test_sessionDelete_clearsCurrentSessionTable() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        repo.incrementSnooze()
        
        let sessionDate = repo.currentSessionDateString()
        
        repo.deleteSession(sessionDate: sessionDate)
        
        repo.reload()
        XCTAssertNil(repo.dose1Time, "dose1Time should be nil after reload")
        XCTAssertEqual(repo.snoozeCount, 0, "snoozeCount should be 0 after reload")
    }
    
    // MARK: - Legacy Tests (kept for backward compatibility)

    func test_clearTonight_managedNotificationState() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        repo.setDose2Time(fixedNow)
        let sessionDate = repo.currentSessionDateString()
        
        XCTAssertNotNil(repo.dose1Time)
        XCTAssertNotNil(repo.dose2Time)
        XCTAssertNotNil(repo.activeSessionId)
        XCTAssertNotNil(repo.activeSessionStart)
        
        fakeScheduler.reset()
        repo.clearTonight()
        
        XCTAssertNil(repo.dose1Time, "Dose 1 cleared")
        XCTAssertNil(repo.dose2Time, "Dose 2 cleared")
        XCTAssertNil(repo.activeSessionDate, "Session cleared")
        XCTAssertNil(repo.activeSessionId, "Session id cleared")
        XCTAssertNil(repo.activeSessionStart, "Session start cleared")
        XCTAssertNil(repo.activeSessionEnd, "Session end cleared")
        XCTAssertEqual(repo.currentSessionKey, sessionDate, "Current session key should remain on today's bucket after clear")

        let cancelledSet = Set(fakeScheduler.cancelledIdentifiers)
        let expectedSet = Set(SessionRepository.sessionNotificationIdentifiers)
        XCTAssertEqual(cancelledSet, expectedSet, "clearTonight should cancel canonical session notifications")
    }

    func test_clearAllData_clearsIdentityAndCancelsNotifications() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-150 * 60))
        repo.incrementSnooze()
        XCTAssertNotNil(repo.activeSessionId, "Session id should exist before clearAllData")
        XCTAssertNotNil(repo.activeSessionStart, "Session start should exist before clearAllData")

        fakeScheduler.reset()
        repo.clearAllData()

        XCTAssertNil(repo.activeSessionDate, "Session date should clear on clearAllData")
        XCTAssertNil(repo.activeSessionId, "Session id should clear on clearAllData")
        XCTAssertNil(repo.activeSessionStart, "Session start should clear on clearAllData")
        XCTAssertNil(repo.activeSessionEnd, "Session end should clear on clearAllData")
        XCTAssertNil(repo.dose1Time, "Dose1 should clear on clearAllData")
        XCTAssertNil(repo.dose2Time, "Dose2 should clear on clearAllData")
        XCTAssertEqual(repo.snoozeCount, 0, "Snooze should reset on clearAllData")
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "Context should return to noDose1 after clearAllData")

        let cancelledSet = Set(fakeScheduler.cancelledIdentifiers)
        XCTAssertEqual(cancelledSet, expectedResetNotificationIDs, "clearAllData should cancel every managed notification")
    }
    
    // MARK: - Data Consistency Tests
    
    func test_contextConsistency_throughStateTransitions() async throws {
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "Start with noDose1")
        
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        XCTAssertNotEqual(repo.currentContext.phase, .noDose1, "Phase changes after dose1")
        
        let sessionDate = repo.currentSessionDateString()
        repo.deleteSession(sessionDate: sessionDate)
        
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "Returns to noDose1 after delete")
        XCTAssertEqual(repo.currentContext.snoozeCount, 0, "Snooze count is 0")
    }
}

@MainActor
final class StorageResetCompatibilityTests: XCTestCase {
    private func fixture(path: String = ":memory:") throws -> (EventStorage, SessionRepository, FakeNotificationScheduler) {
        let storage = EventStorage(dbPath: path)
        let scheduler = FakeNotificationScheduler()
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-29T22:00:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let repository = SessionRepository(storage: storage, notificationScheduler: scheduler,
            clock: { now }, timeZoneProvider: { zone })
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        scheduler.reset()
        return (storage, repository, scheduler)
    }

    func testSameVersionWithAdditionalCollectionRefusesPartialReset() throws {
        let (storage, repository, scheduler) = try fixture()
        let date = try XCTUnwrap(repository.activeSessionDate)
        let session = try XCTUnwrap(repository.activeSessionId)
        // A newer build could add a collection under the same schema version.
        XCTAssertEqual(sqlite3_exec(storage.db, """
            CREATE TABLE future_diary (id INTEGER PRIMARY KEY CHECK (id = 1), payload TEXT NOT NULL);
            INSERT INTO future_diary VALUES (1, 'synthetic future record');
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(repository.clearAllData())
        XCTAssertEqual(repository.lastDataResetFailure?.stage, "unsupportedSchema")
        XCTAssertEqual(repository.activeSessionId, session)
        XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: date), 1)
        XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty)
        let payloads = try storage.readExportRows("SELECT payload FROM future_diary") { String(cString: sqlite3_column_text($0, 0)) }
        XCTAssertEqual(payloads, ["synthetic future record"])
    }

    func test_beginDeleteAndCommitFailuresLeaveSessionAndNotificationsUntouched() throws {
        for point: MedicationStorageFaultPoint in [.begin, .delete, .commit] {
            let (storage, repository, scheduler) = try fixture()
            let sessionID = repository.activeSessionId
            let date = try XCTUnwrap(repository.activeSessionDate)
            var publications = 0
            let subscription = repository.sessionDidChange.sink { publications += 1 }
            storage.medicationFaultInjector = { candidate in
                candidate == point ? .init(code: .io, sqliteCode: SQLITE_IOERR, detail: "Synthetic reset failure") : nil
            }
            XCTAssertFalse(repository.clearAllData())
            XCTAssertEqual(repository.lastDataResetFailure?.stage, String(describing: point))
            XCTAssertFalse(try XCTUnwrap(repository.lastDataResetFailure).rollbackFailed)
            XCTAssertEqual(repository.activeSessionId, sessionID)
            XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: date), 1)
            XCTAssertEqual(storage.fetchRowCount(table: "current_session", sessionDate: date), 1)
            XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty)
            XCTAssertEqual(publications, 0)
            subscription.cancel()
            storage.medicationFaultInjector = nil
            XCTAssertTrue(repository.clearAllData(), "A failed reset remains explicitly retryable")
        }
    }

    func test_rollbackFailureDisablesWritesAndReopenRetainsCommittedDose() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("reset.sqlite").path
        let (storage, repository, scheduler) = try fixture(path: path)
        let date = try XCTUnwrap(repository.activeSessionDate)
        storage.medicationFaultInjector = { point in
            [.commit, .rollback].contains(point) ? .init(code: .io, sqliteCode: SQLITE_IOERR, detail: "Synthetic reset failure") : nil
        }
        XCTAssertFalse(repository.clearAllData())
        XCTAssertTrue(try XCTUnwrap(repository.lastDataResetFailure).rollbackFailed)
        let initialFailure = repository.lastDataResetFailure
        XCTAssertFalse(repository.clearAllData(), "An unavailable handle cannot be reset again")
        XCTAssertEqual(repository.lastDataResetFailure, initialFailure,
            "Repeated attempts must retain the unresolved rollback failure and restart guidance")
        XCTAssertTrue(repository.lastDataResetFailure?.localizedDescription.contains("Restart") == true)
        XCTAssertNil(storage.db)
        XCTAssertNotNil(storage.databaseInitializationFailure)
        XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty)
        XCTAssertFalse(repository.setDose1Time(Date()).isCommitted)
        let reopened = EventStorage(dbPath: path)
        XCTAssertNil(reopened.databaseInitializationFailure)
        XCTAssertEqual(reopened.fetchRowCount(table: "dose_events", sessionDate: date), 1)
    }

    func testOfflineResetErasesOldDeletionIdentifiersWithoutBreakingSyncEditions() throws {
        for sync in [false, true] {
            let db = EventStorage(dbPath: ":memory:", medicationFaultInjector: nil, keepsCloudDeletionQueue: sync)
            let handle = try XCTUnwrap(db.db)
            // A database inherited from a previous version can contain deletion records.
            XCTAssertEqual(sqlite3_exec(handle, """
                INSERT INTO cloudkit_tombstones (key,record_type,record_name,created_at)
                VALUES ('test:legacy','test','legacy','2026-08-01T00:00:00Z')
                """, nil, nil, nil), SQLITE_OK)
            try db.enqueueCloudKitTombstoneOrThrow(recordType: "test", recordName: "new")
            XCTAssertEqual(db.fetchCloudKitTombstones().count, sync ? 2 : 1)
            let version = db.getSchemaVersion()
            XCTAssertTrue(db.clearAllData())
            XCTAssertEqual(db.fetchCloudKitTombstones().count, sync ? 2 : 0)
            XCTAssertEqual(db.getSchemaVersion(), version)
        }
    }

    func testOfflineResetCannotCommitIfLegacyDeletionIdentifiersRemain() throws {
        let db = EventStorage(dbPath: ":memory:", medicationFaultInjector: nil, keepsCloudDeletionQueue: false)
        let handle = try XCTUnwrap(db.db)
        XCTAssertEqual(sqlite3_exec(handle, """
            INSERT INTO cloudkit_tombstones (key,record_type,record_name,created_at)
            VALUES ('test:legacy','test','legacy','2026-08-01T00:00:00Z');
            CREATE TRIGGER block_queue_cleanup BEFORE DELETE ON cloudkit_tombstones
            BEGIN SELECT RAISE(ABORT, 'test cleanup error'); END;
            """, nil, nil, nil), SQLITE_OK)
        let repo = SessionRepository(storage: db, notificationScheduler: FakeNotificationScheduler())
        XCTAssertTrue(repo.setDose1Time(Date()).isCommitted)
        let date = try XCTUnwrap(repo.activeSessionDate)
        XCTAssertFalse(db.clearAllData())
        XCTAssertEqual(db.fetchCloudKitTombstones().count, 1)
        XCTAssertEqual(db.fetchRowCount(table: "dose_events", sessionDate: date), 1)
    }

    func test_successfulResetPublishesOnceAndRetainsMigrationMetadata() throws {
        let (storage, repository, scheduler) = try fixture()
        let date = try XCTUnwrap(repository.activeSessionDate)
        let version = storage.getSchemaVersion()
        var publications = 0
        let subscription = repository.sessionDidChange.sink { publications += 1 }
        XCTAssertTrue(repository.clearAllData())
        XCTAssertNil(repository.lastDataResetFailure)
        XCTAssertNil(repository.activeSessionId)
        XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: date), 0)
        XCTAssertEqual(storage.fetchRowCount(table: "current_session", sessionDate: date), 0)
        XCTAssertEqual(storage.getSchemaVersion(), version)
        XCTAssertEqual(publications, 1)
        XCTAssertEqual(Set(scheduler.cancelledIdentifiers), expectedResetNotificationIDs)
        subscription.cancel()
    }

    func test_cleanupWarningIgnoresSupersededResetAndNewSession() async throws {
        let domain = "ResetWarningTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let (_, repository, _) = try fixture()
        XCTAssertTrue(repository.clearAllData())
        let firstGeneration = repository.dataResetGeneration
        await DataResetPresentation.finishCleanup(repository: repository, generation: firstGeneration,
            daytimeCleanup: Task { true },
            verifyAlarms: { XCTAssertTrue(repository.clearAllData()); return false }, defaults: defaults)
        XCTAssertNil(defaults.string(forKey: DataResetPresentation.warningKey))
        let secondGeneration = repository.dataResetGeneration
        await DataResetPresentation.finishCleanup(repository: repository, generation: secondGeneration,
            daytimeCleanup: Task { true },
            verifyAlarms: { false }, defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: DataResetPresentation.warningKey), DataResetPresentation.cleanupWarning)
        defaults.removeObject(forKey: DataResetPresentation.warningKey)
        await DataResetPresentation.finishCleanup(repository: repository, generation: secondGeneration,
            daytimeCleanup: Task { true },
            verifyAlarms: {
                XCTAssertTrue(repository.setDose1Time(repository.clock()).isCommitted)
                return false
            }, defaults: defaults)
        XCTAssertNil(defaults.string(forKey: DataResetPresentation.warningKey))
    }

    func test_failedClearMustPreserveSessionAndNotifications() throws {
        let storage = EventStorage.inMemory()
        let scheduler = FakeNotificationScheduler()
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-29T02:00:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let repository = SessionRepository(storage: storage, notificationScheduler: scheduler,
            clock: { now }, timeZoneProvider: { zone })
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        let originalSession = try XCTUnwrap(repository.activeSessionId)
        let sessionDate = try XCTUnwrap(repository.activeSessionDate)
        let doseRows = storage.fetchRowCount(table: "dose_events", sessionDate: sessionDate)
        XCTAssertGreaterThan(doseRows, 0)
        XCTAssertEqual(sqlite3_exec(storage.db,
            "CREATE TRIGGER audit_reject_dose_delete BEFORE DELETE ON dose_events BEGIN SELECT RAISE(ABORT, 'audit delete failure'); END",
            nil, nil, nil), SQLITE_OK)
        scheduler.reset()
        repository.clearAllData()
        XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: sessionDate), doseRows,
            "The deliberately rejected dose deletion must leave its rows present")
        XCTAssertEqual(storage.fetchRowCount(table: "current_session", sessionDate: sessionDate), 1,
            "Failed reset must roll back deletion of the active session")
        XCTAssertEqual(repository.activeSessionId, originalSession,
            "Failed reset must retain the in-memory medication session")
        XCTAssertTrue(scheduler.cancelledIdentifiers.isEmpty,
            "Failed reset must not cancel the retained medication session's reminders")
    }

}


@MainActor
final class TonightEventClearTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_768_518_000)
    private var storage: EventStorage!
    private var repo: SessionRepository!
    private var fakeScheduler: FakeNotificationScheduler!

    override func setUp() async throws {
        let now = fixedNow
        storage = EventStorage.inMemory()
        fakeScheduler = FakeNotificationScheduler()
        repo = SessionRepository(storage: storage, notificationScheduler: fakeScheduler,
                                 clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
    }

    func testClearTonightSleepEventsPreservesDoseAndSiblingSession() throws {
        repo.setDose1Time(fixedNow)
        let sessionID = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        for (id, type, owner) in [("remove", "Brief Wake", sessionID),
                                  ("dose", "Dose2 (early)", sessionID),
                                  ("unknown", "legacy-custom", sessionID),
                                  ("sibling", "water", "another-session")] {
            XCTAssertTrue(storage.insertSleepEvent(id: id, eventType: type, timestamp: fixedNow,
                                                   sessionDate: date, sessionId: owner))
        }
        let doses = storage.fetchDoseEvents(sessionKey: date)
        XCTAssertFalse(doses.isEmpty)
        fakeScheduler.reset()
        var publications = 0
        let observer = repo.sessionDidChange.sink { publications += 1 }
        defer { observer.cancel() }

        XCTAssertTrue(repo.clearTonightsEvents())
        XCTAssertEqual(publications, 1)
        XCTAssertEqual(Set(storage.fetchSleepEvents(forSession: date).map(\.id)), ["sibling", "unknown", "dose"])
        XCTAssertEqual(storage.fetchCloudKitTombstones().map(\.recordName), ["remove"])
        XCTAssertEqual(storage.fetchDoseEvents(sessionKey: date).map(\.id), doses.map(\.id))
        XCTAssertTrue(fakeScheduler.cancelledIdentifiers.isEmpty)
        repo.reload()
        XCTAssertEqual(repo.activeSessionId, sessionID)
        XCTAssertEqual(repo.dose1Time, fixedNow)
    }

    func testClearTonightSleepEventsRollsBackWhenDeleteFails() throws {
        repo.setDose1Time(fixedNow)
        let sessionID = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        XCTAssertTrue(storage.insertSleepEvent(id: "retain", eventType: "water", timestamp: fixedNow,
                                               sessionDate: date, sessionId: sessionID))
        XCTAssertEqual(sqlite3_exec(storage.db, """
            CREATE TEMP TRIGGER fail_sleep_clear BEFORE DELETE ON sleep_events
            BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END
            """, nil, nil, nil), SQLITE_OK)
        defer { sqlite3_exec(storage.db, "DROP TRIGGER fail_sleep_clear", nil, nil, nil) }
        fakeScheduler.reset()
        var publications = 0
        let observer = repo.sessionDidChange.sink { publications += 1 }
        defer { observer.cancel() }

        XCTAssertFalse(repo.clearTonightsEvents())
        XCTAssertEqual(publications, 0)
        XCTAssertEqual(repo.fetchTonightSleepEvents().map(\.id), ["retain"])
        XCTAssertTrue(storage.fetchCloudKitTombstones().isEmpty)
        XCTAssertEqual(repo.activeSessionId, sessionID)
        XCTAssertEqual(repo.dose1Time, fixedNow)
        XCTAssertTrue(fakeScheduler.cancelledIdentifiers.isEmpty)
    }

    func testClearTonightSleepEventsWithDateOnlyPreservesIdentifiedSessions() {
        let date = repo.currentSessionKey
        for (id, owner) in [("legacy", date), ("sibling", "another-session")] {
            XCTAssertTrue(storage.insertSleepEvent(id: id, eventType: "water", timestamp: fixedNow,
                                                   sessionDate: date, sessionId: owner))
        }
        XCTAssertNil(repo.activeSessionId)
        XCTAssertTrue(repo.clearTonightsEvents())
        XCTAssertEqual(storage.fetchSleepEvents(forSession: date).map(\.id), ["sibling"])
        XCTAssertEqual(storage.fetchCloudKitTombstones().map(\.recordName), ["legacy"])
    }
}
