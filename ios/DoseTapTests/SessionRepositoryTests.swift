import XCTest
import AppIntents
import SwiftUI
import SQLite3
@testable import DoseTap
import Combine
import DoseCore

final class TestClock {
    var now: Date
    let timeZone: TimeZone

    init(now: Date, timeZone: TimeZone) {
        self.now = now
        self.timeZone = timeZone
    }
    
    func advance(hours: Double) {
        now = now.addingTimeInterval(hours * 3600)
    }
}

/// Tests for SessionRepository - the single source of truth for session state.
/// These tests verify that delete operations properly broadcast state changes.
@MainActor
final class SessionRepositoryTests: XCTestCase {
    func testShortcutsRequireAuthenticationAndShareCooldownAndFinalWakeConfirmation() async throws {
        XCTAssertEqual(CheckDoseStatusIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(LogSleepEventIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        let previous = UserSettingsManager.shared.cooldownWakeUp
        defer { UserSettingsManager.shared.cooldownWakeUp = previous }
        UserSettingsManager.shared.cooldownWakeUp = 600
        let now = Date()
        let repo = SessionRepository(storage: .inMemory(), clock: { now })
        let logger = EventLogger(sessionRepo: repo, clock: { now })
        XCTAssertTrue(logger.logEvent(name: "Brief Wake", color: .gray, cooldownSeconds: 60))
        let duplicate = try await LogSleepEventIntent.record(.briefWake, in: repo, logger: logger) {
            XCTFail("A brief wake should never present a final wake confirmation")
        }
        XCTAssertFalse(duplicate)
        do {
            _ = try await LogSleepEventIntent.record(.wakeFinal, in: repo, logger: logger) { throw CancellationError() }
            XCTFail("Cancelled confirmation returned normally")
        } catch is CancellationError { }
        XCTAssertNil(repo.wakeFinalTime)
        var confirmations = 0, cleanups = 0
        let saved = try await LogSleepEventIntent.record(.wakeFinal, in: repo, logger: logger, finalWakeCommitted: { id, time in
            cleanups += 1
            XCTAssertEqual(confirmations, 1)
            XCTAssertEqual(id, repo.activeSessionId)
            XCTAssertEqual(time, repo.wakeFinalTime)
            XCTAssertNotNil(time)
        }) { confirmations += 1 }
        XCTAssertTrue(saved)
        XCTAssertEqual(confirmations, 1)
        XCTAssertEqual(cleanups, 1)
        XCTAssertNotNil(repo.wakeFinalTime)
        XCTAssertTrue(logger.isOnCooldown("Wake Up"))
        XCTAssertEqual(logger.cooldownEnd(for: "Wake Up"), now.addingTimeInterval(600))
        XCTAssertNil(repo.dose1Time)
        XCTAssertNil(repo.dose2Time)
    }

    func testFinalWakeShortcutRefreshesBeforeReviewAndRejectsAChangedNight() async throws {
        let store = EventStorage.inMemory()
        var now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-24T17:59:00Z"))
        let repo = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { .gmt })
        let logger = EventLogger(sessionRepo: repo, clock: { now })
        let priorDay = repo.currentSessionIdString()
        now = now.addingTimeInterval(120)
        var prompts = 0
        let saved = try await LogSleepEventIntent.record(.wakeFinal, in: repo, logger: logger) {
            prompts += 1
            XCTAssertNotEqual(repo.currentSessionIdString(), priorDay)
            now = now.addingTimeInterval(86400)
        }
        XCTAssertEqual(prompts, 1)
        XCTAssertFalse(saved)
        XCTAssertNil(repo.wakeFinalTime)
        XCTAssertTrue(repo.fetchTonightSleepEvents().isEmpty)
        XCTAssertFalse(logger.isOnCooldown("Wake Up"))
    }

    func testFinalWakeShortcutDoesNotPromptWhenMedicationRecordsAreUnreadable() async throws {
        let store = EventStorage.inMemory()
        let now = Date()
        let repo = SessionRepository(storage: store, clock: { now })
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-60)).isCommitted)
        let logger = EventLogger(sessionRepo: repo, clock: { now })
        XCTAssertEqual(sqlite3_exec(store.db, "ALTER TABLE dose_events RENAME TO unavailable", nil, nil, nil), SQLITE_OK)
        let saved = try await LogSleepEventIntent.record(.wakeFinal, in: repo, logger: logger) {
            XCTFail("A failed read cannot authorize a wake confirmation")
        }
        XCTAssertFalse(saved)
        XCTAssertTrue(repo.lastStorageReadFailed)
        XCTAssertNil(repo.wakeFinalTime)
        XCTAssertFalse(logger.isOnCooldown("Wake Up"))
    }

    func test_quickLogsBeforeDose1AndBeforeDose2WindowKeepMedicationSeparate() {
        let store = EventStorage.inMemory()
        var now = ISO8601DateFormatter().date(from: "2026-09-24T23:00:00Z")!
        let repository = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let events = EventLogger(sessionRepo: repository, clock: { now })
        XCTAssertTrue(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 30))
        XCTAssertNil(repository.dose1Time)
        XCTAssertTrue(repository.fetchDoseEvents(forSessionDate: "2026-09-24").isEmpty)
        XCTAssertFalse(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 30))
        XCTAssertTrue(events.logEvent(name: "Water", color: .blue, cooldownSeconds: 30))
        now = now.addingTimeInterval(30)
        XCTAssertFalse(events.isOnCooldown("Bathroom"))
        XCTAssertTrue(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 30))
        let dose1 = now
        XCTAssertTrue(repository.setDose1Time(dose1).isCommitted)
        now = dose1.addingTimeInterval(149 * 60)
        XCTAssertTrue(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 30))
        XCTAssertTrue(events.logEvent(name: "Water", color: .blue, cooldownSeconds: 30))
        XCTAssertEqual(repository.dose1Time, dose1)
        XCTAssertNil(repository.dose2Time)
        XCTAssertEqual(repository.fetchDoseEvents(forSessionDate: "2026-09-24").map(\.eventType), ["dose1"])
        XCTAssertEqual(store.fetchSleepEvents(forSession: "2026-09-24").count, 5)
    }

    func testFailedFinalWakeCannotCommitThroughGenericRetryAfterStorageRecovers() async throws {
        let store = EventStorage.inMemory(), now = Date()
        let repo = SessionRepository(storage: store, clock: { now })
        let logger = EventLogger(sessionRepo: repo, clock: { now })
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-1800)).isCommitted)
        XCTAssertEqual(sqlite3_exec(store.db, "CREATE TRIGGER reject_wake BEFORE INSERT ON sleep_events BEGIN SELECT RAISE(ABORT,'test'); END", nil, nil, nil), SQLITE_OK)
        let saved = try await LogSleepEventIntent.record(.wakeFinal, in: repo, logger: logger, finalWakeCommitted: { _, _ in
            XCTFail("A failed write must leave the alarm alone")
        }) {}
        XCTAssertFalse(saved)
        XCTAssertFalse(logger.canRetryFailedEvent)
        XCTAssertTrue(logger.saveError?.contains("Confirm Wake Up") == true)
        XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER reject_wake", nil, nil, nil), SQLITE_OK)
        logger.retryFailedEvent()
        XCTAssertNil(repo.wakeFinalTime)
        XCTAssertFalse(logger.isOnCooldown("Wake Up"))
        let confirmed = try await LogSleepEventIntent.record(.wakeFinal, in: repo, logger: logger) {}
        XCTAssertTrue(confirmed)
        XCTAssertNotNil(repo.wakeFinalTime)
        XCTAssertNil(logger.saveError)
    }

    func test_quickLogFailureRollsBackNewSessionAndRetryPersistsExactlyOnce() throws {
        let store = EventStorage.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-11T23:00:00Z")!
        let repository = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let events = EventLogger(sessionRepo: repository, clock: { now })
        XCTAssertEqual(sqlite3_exec(store.db, "CREATE TRIGGER reject_log BEFORE INSERT ON sleep_events BEGIN SELECT RAISE(ABORT,'test'); END", nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 60))
        XCTAssertTrue(events.events.isEmpty)
        XCTAssertTrue(events.cooldowns.isEmpty)
        XCTAssertNil(repository.activeSessionId)
        XCTAssertNil(store.loadCurrentSessionState().sessionId)
        XCTAssertTrue(store.getAllSessionDates().isEmpty)
        XCTAssertNotNil(events.saveError)
        XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER reject_log", nil, nil, nil), SQLITE_OK)
        events.retryFailedEvent()
        XCTAssertNil(events.saveError)
        XCTAssertEqual(events.events.count, 1)
        XCTAssertEqual(events.events.first?.time, now)
        XCTAssertEqual(store.fetchSleepEvents(forSession: "2026-09-11").count, 1)
        XCTAssertFalse(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 60))
        XCTAssertEqual(store.fetchSleepEvents(forSession: "2026-09-11").count, 1)
    }

    func test_failedQuickLogCannotRetryIntoAnotherActiveSession() {
        let store = EventStorage.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-11T23:00:00Z")!
        let repository = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let events = EventLogger(sessionRepo: repository, clock: { now })
        XCTAssertEqual(sqlite3_exec(store.db, "CREATE TRIGGER reject_log BEFORE INSERT ON sleep_events BEGIN SELECT RAISE(ABORT,'test'); END", nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 60))
        XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER reject_log", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        events.retryFailedEvent()
        XCTAssertTrue(store.fetchSleepEvents(forSession: "2026-09-11").isEmpty)
        XCTAssertNotNil(events.saveError)
        XCTAssertFalse(events.canRetryFailedEvent)
        XCTAssertTrue(events.logEvent(name: "Bathroom", color: .blue, cooldownSeconds: 60))
    }

    func test_quickLogCommitRejectionLeavesNoEventOrSession() {
        let store = EventStorage.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-11T23:00:00Z")!
        let repository = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        sqlite3_commit_hook(store.db, { _ in 1 }, nil)
        XCTAssertFalse(repository.logSleepEvent(eventType: "bathroom", timestamp: now))
        XCTAssertNil(repository.activeSessionId)
        XCTAssertTrue(store.getAllSessionDates().isEmpty)
        sqlite3_commit_hook(store.db, nil, nil)
        XCTAssertTrue(repository.logSleepEvent(eventType: "bathroom", timestamp: now))
    }

    func testEarlierWakeRemainsInHistoryButCannotEndLaterDoseSessionOnRelaunch() throws {
        let store = EventStorage.inMemory()
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T23:00:00Z"))
        let clock = { first.addingTimeInterval(120) }
        let zone = { TimeZone(secondsFromGMT: 0)! }
        let repo = SessionRepository(storage: store, clock: clock, timeZoneProvider: zone)
        let prior = first.addingTimeInterval(-60)
        XCTAssertTrue(repo.setWakeFinalTime(prior))
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        XCTAssertNil(repo.wakeFinalTime)
        XCTAssertNil(repo.awaitingRolloverMessage)
        let reopened = SessionRepository(storage: store, clock: clock, timeZoneProvider: zone)
        XCTAssertEqual(reopened.activeSessionId, repo.activeSessionId)
        XCTAssertEqual(reopened.dose1Time, first)
        XCTAssertNil(reopened.wakeFinalTime)
        XCTAssertNil(reopened.awaitingRolloverMessage)
        XCTAssertEqual(reopened.currentContext.phase, .beforeWindow)
        XCTAssertEqual(reopened.fetchTonightSleepEvents().map(\.timestamp), [prior])
        XCTAssertTrue(reopened.setWakeFinalTime(clock()))
        let ended = SessionRepository(storage: store, clock: clock, timeZoneProvider: zone)
        XCTAssertEqual(ended.wakeFinalTime, clock())
        XCTAssertEqual(ended.currentContext.phase, .finalizing)
        let latest = try XCTUnwrap(ended.fetchTonightSleepEvents().first { $0.timestamp == clock() })
        ended.deleteSleepEvent(id: latest.id)
        XCTAssertNil(ended.wakeFinalTime)
        XCTAssertNil(ended.awaitingRolloverMessage)
        XCTAssertNil(store.loadCurrentSessionState().terminalState)
        XCTAssertEqual(ended.fetchTonightSleepEvents().map(\.timestamp), [prior])
        XCTAssertEqual(ended.currentContext.phase, .beforeWindow)
    }

    func testClearingWakeDoesNotClearMedicationOrRetainFinalizingState() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T23:15:00Z"))
        for all in [false, true] {
            let store = EventStorage.inMemory()
            let repo = SessionRepository(storage: store, clock: { now })
            let first = now.addingTimeInterval(-900)
            XCTAssertTrue(repo.setDose1Time(first).isCommitted)
            let id = repo.activeSessionId
            XCTAssertTrue(repo.setWakeFinalTime(now))
            XCTAssertEqual(repo.currentContext.phase, .finalizing)
            XCTAssertTrue(all ? repo.clearAllSleepEvents() : repo.clearTonightsEvents())
            XCTAssertNil(repo.wakeFinalTime)
            XCTAssertNil(repo.awaitingRolloverMessage)
            XCTAssertNil(store.loadCurrentSessionState().terminalState)
            XCTAssertEqual(repo.activeSessionId, id)
            XCTAssertEqual(repo.currentContext.phase, .beforeWindow)
            XCTAssertEqual(repo.dose1Time, first)
            XCTAssertNil(repo.dose2Time)
            let reopened = SessionRepository(storage: store, clock: { now })
            XCTAssertEqual(reopened.currentContext.phase, .beforeWindow)
            XCTAssertEqual(reopened.activeSessionId, id)
        }
    }

    func testDoseTwoUndoUsesLocalDeletionWhenCloudDisabledAndRequiresActualQueueWriteWhenEnabled() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-12T03:15:00Z"))
        for sync in [false, true] {
            let store = EventStorage(dbPath: ":memory:", medicationFaultInjector: nil, keepsCloudDeletionQueue: sync)
            let repo = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
            let first = now.addingTimeInterval(-10_800)
            XCTAssertTrue(repo.setDose1Time(first).isCommitted)
            XCTAssertTrue(repo.setDose2Time(now, wakeMethod: .natural).isCommitted)
            let receipt = try XCTUnwrap(repo.medicationUndo)
            // Force the last statement count to be zero. No other write can stand in for an enqueue.
            XCTAssertEqual(sqlite3_exec(store.db, "DELETE FROM cloudkit_tombstones WHERE 0", nil, nil, nil), SQLITE_OK)
            if sync {
                XCTAssertEqual(sqlite3_exec(store.db, """
                    CREATE TRIGGER ignore_enqueue BEFORE INSERT ON cloudkit_tombstones
                    BEGIN SELECT RAISE(IGNORE); END
                    """, nil, nil, nil), SQLITE_OK)
                XCTAssertFalse(repo.undoMedication(receipt).isCommitted)
                XCTAssertEqual(store.loadCurrentSessionState().dose2Time, now)
                XCTAssertTrue(store.fetchCloudKitTombstones().isEmpty)
                XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER ignore_enqueue", nil, nil, nil), SQLITE_OK)
            }
            XCTAssertTrue(repo.undoMedication(receipt).isCommitted)
            XCTAssertEqual(store.loadCurrentSessionState().dose1Time, first)
            XCTAssertNil(store.loadCurrentSessionState().dose2Time)
            XCTAssertEqual(store.fetchCloudKitTombstones().filter { $0.recordName == receipt.eventID }.count, sync ? 1 : 0)
            XCTAssertFalse(repo.undoMedication(receipt).isCommitted)
        }
    }

    func testRejectedWakeDeletionRollsBackObservationAndBothSessionMarkers() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T23:15:00Z"))
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, clock: { now })
        let first = now.addingTimeInterval(-900)
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        XCTAssertTrue(repo.setWakeFinalTime(now))
        let wake = try XCTUnwrap(repo.fetchTonightSleepEvents().first)
        let reject = """
            CREATE TRIGGER reject_wake_clear BEFORE UPDATE OF terminal_state ON sleep_sessions
            WHEN OLD.terminal_state = 'finalizing_wake' AND NEW.terminal_state IS NULL
            BEGIN SELECT RAISE(ABORT, 'test'); END
            """
        XCTAssertEqual(sqlite3_exec(store.db, reject, nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(repo.deleteSleepEvent(id: wake.id))
        XCTAssertNotNil(repo.sleepEventSaveError)
        XCTAssertFalse(repo.clearTonightsEvents())
        XCTAssertFalse(repo.clearAllSleepEvents())
        XCTAssertEqual(store.loadCurrentSessionState().terminalState, "finalizing_wake")
        XCTAssertEqual(repo.fetchTonightSleepEvents().map(\.id), [wake.id])
        XCTAssertEqual(repo.wakeFinalTime, now)
        XCTAssertEqual(SessionRepository(storage: store, clock: { now }).currentContext.phase, .finalizing)
        XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER reject_wake_clear", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(repo.deleteSleepEvent(id: wake.id))
        XCTAssertNil(repo.sleepEventSaveError)
        XCTAssertEqual(repo.dose1Time, first)
        XCTAssertEqual(repo.currentContext.phase, .beforeWindow)
    }

    func testDeletingLatestWakeKeepsEarlierEligibleWakeAcrossRelaunch() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T23:15:00Z"))
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, clock: { now })
        let earlier = now.addingTimeInterval(-60)
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-900)).isCommitted)
        XCTAssertTrue(repo.setWakeFinalTime(earlier))
        XCTAssertTrue(repo.setWakeFinalTime(now))
        let latest = try XCTUnwrap(repo.fetchTonightSleepEvents().first { $0.timestamp == now })
        XCTAssertTrue(repo.deleteSleepEvent(id: latest.id))
        XCTAssertEqual(repo.wakeFinalTime, earlier)
        XCTAssertEqual(store.loadCurrentSessionState().terminalState, "finalizing_wake")
        let restored = SessionRepository(storage: store, clock: { now })
        XCTAssertEqual(restored.wakeFinalTime, earlier)
        XCTAssertEqual(restored.currentContext.phase, .finalizing)
    }

    func testHistoryWakeRemovalAndRetypingReflectOnTonightAndAfterRestart() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T23:15:00Z"))
        for remove in [true, false] {
            let store = EventStorage.inMemory()
            let repo = SessionRepository(storage: store, clock: { now })
            let first = now.addingTimeInterval(-900)
            XCTAssertTrue(repo.setDose1Time(first).isCommitted)
            XCTAssertTrue(repo.setWakeFinalTime(now))
            let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
            let wake = try XCTUnwrap(repo.fetchTonightSleepEvents().first)
            let result = repo.applyHistorySleepEvent(id: wake.id, eventType: remove ? "wake_final" : "bathroom",
                timestamp: now, notes: "Incorrect event", review: review, original: wake, remove: remove, confirmed: true)
            XCTAssertTrue(result.isCommitted)
            XCTAssertNil(store.loadCurrentSessionState().terminalState)
            XCTAssertNil(repo.wakeFinalTime)
            XCTAssertNil(repo.awaitingRolloverMessage)
            XCTAssertEqual(repo.currentContext.phase, .beforeWindow)
            XCTAssertEqual(repo.fetchTonightSleepEvents().map(\.eventType), remove ? [] : ["bathroom"])
            let reopened = SessionRepository(storage: store, clock: { now })
            XCTAssertEqual(reopened.dose1Time, first)
            XCTAssertEqual(reopened.activeSessionId, review.sessionId)
            XCTAssertEqual(reopened.currentContext.phase, .beforeWindow)
        }
    }

    func testHistoryWakeTimestampCorrectionReevaluatesOnlyTheCurrentNight() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T23:15:00Z"))
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, clock: { now })
        let first = now.addingTimeInterval(-900)
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let date = try XCTUnwrap(repo.activeSessionDate)
        for seconds in [-300, -60, -1200, -120] {
            let original = repo.fetchTonightSleepEvents().first
            let review = try repo.historySnapshot(sessionDate: date)
            let time = now.addingTimeInterval(TimeInterval(seconds))
            let result = repo.applyHistorySleepEvent(id: original?.id ?? UUID().uuidString, eventType: "wake_final",
                timestamp: time, notes: "Correct time", review: review, original: original, remove: false, confirmed: true)
            XCTAssertTrue(result.isCommitted)
            XCTAssertEqual(repo.wakeFinalTime, time >= first ? time : nil)
            XCTAssertEqual(store.loadCurrentSessionState().terminalState, time >= first ? "finalizing_wake" : nil)
            XCTAssertEqual(repo.currentContext.phase, time >= first ? .finalizing : .beforeWindow)
            XCTAssertEqual(repo.activeSessionId, review.sessionId)
            XCTAssertEqual(repo.fetchTonightSleepEvents().count, 1)
        }
        let old = try repo.historySnapshot(sessionDate: "2026-09-10")
        let result = repo.applyHistorySleepEvent(id: UUID().uuidString, eventType: "wake_final",
            timestamp: now.addingTimeInterval(-86400), notes: "Previous night", review: old,
            original: nil, remove: false, confirmed: true)
        XCTAssertTrue(result.isCommitted)
        XCTAssertEqual(repo.wakeFinalTime, now.addingTimeInterval(-120))
        XCTAssertEqual(repo.activeSessionDate, date)
        XCTAssertEqual(repo.dose1Time, first)
    }

    func testHistoryWakeCorrectionFailureRetainsTheOriginalAndBothMarkers() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T23:15:00Z"))
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, clock: { now })
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-900)).isCommitted)
        XCTAssertTrue(repo.setWakeFinalTime(now))
        let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
        let original = try XCTUnwrap(repo.fetchTonightSleepEvents().first)
        let reject = """
            CREATE TRIGGER reject_history_wake BEFORE UPDATE OF terminal_state ON sleep_sessions
            BEGIN SELECT RAISE(ABORT, 'test'); END
            """
        XCTAssertEqual(sqlite3_exec(store.db, reject, nil, nil, nil), SQLITE_OK)
        let result = repo.applyHistorySleepEvent(id: original.id, eventType: "bathroom", timestamp: now,
            notes: "Correction", review: review, original: original, remove: false, confirmed: true)
        XCTAssertFalse(result.isCommitted)
        XCTAssertEqual(repo.fetchTonightSleepEvents().map(\.id), [original.id])
        XCTAssertEqual(repo.wakeFinalTime, now)
        XCTAssertEqual(store.loadCurrentSessionState().terminalState, "finalizing_wake")
        XCTAssertEqual(SessionRepository(storage: store, clock: { now }).currentContext.phase, .finalizing)
    }

    func testFinalWakeBeforeUnknownDoseOneAnchorPublishesAndSurvivesReload() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T23:00:00Z"))
        let wake = now.addingTimeInterval(-7200)
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(wake.addingTimeInterval(-1800)).isCommitted)
        let review = try repo.historySnapshot(sessionDate: XCTUnwrap(repo.activeSessionDate))
        let plan = NightDoseEditPlan(dose1: .takenUnknownTime(amountMg: nil), dose2: .unrecorded, reason: "Unknown time")
        XCTAssertTrue(repo.saveNightDoseEditPlan(plan, review: review, surface: "history", source: "test").isCommitted)
        XCTAssertGreaterThan(try XCTUnwrap(repo.dose1Time), wake)
        XCTAssertNil(repo.dose1TimeForReminders)
        XCTAssertTrue(repo.setWakeFinalTime(wake))
        XCTAssertEqual(repo.wakeFinalTime, wake)
        XCTAssertEqual(repo.finalWakeForDose1, wake)
        XCTAssertEqual(store.loadCurrentSessionState().terminalState, "finalizing_wake")
        XCTAssertEqual(repo.currentContext.phase, .finalizing)
        repo.reload()
        XCTAssertEqual(repo.finalWakeForDose1, wake)
        XCTAssertEqual(repo.currentContext.phase, .finalizing)
        XCTAssertNil(repo.dose1TimeForReminders)
        XCTAssertEqual(store.fetchSleepEvents(forSession: review.sessionDate).filter { $0.eventType == "wake_final" }.count, 1)
    }

    func testEarlierWakeDoesNotFinalizeAKnownLaterFirstDose() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T23:00:00Z"))
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        let first = now.addingTimeInterval(-3600)
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        XCTAssertTrue(repo.setWakeFinalTime(now.addingTimeInterval(-7200)))
        XCTAssertNil(repo.wakeFinalTime)
        XCTAssertNotEqual(store.loadCurrentSessionState().terminalState, "finalizing_wake")
        repo.reload()
        XCTAssertNil(repo.finalWakeForDose1)
        XCTAssertEqual(repo.dose1TimeForReminders, first)
        XCTAssertNotEqual(repo.currentContext.phase, .finalizing)
    }

    func test_alternateWakeLogCommitsFinalizingStateAndRollsBackOnFailure() {
        let store = EventStorage.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-11T23:00:00Z")!
        let repository = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertEqual(sqlite3_exec(store.db, "CREATE TRIGGER reject_wake BEFORE UPDATE OF terminal_state ON sleep_sessions BEGIN SELECT RAISE(ABORT,'test'); END", nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(repository.logSleepEvent(eventType: "wake_final", timestamp: now, source: "siri"))
        XCTAssertNil(repository.wakeFinalTime)
        XCTAssertNil(repository.activeSessionId)
        XCTAssertTrue(store.getAllSessionDates().isEmpty)
        XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER reject_wake", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(repository.logSleepEvent(eventType: "wake_final", timestamp: now, source: "flic"))
        XCTAssertEqual(repository.wakeFinalTime, now)
        XCTAssertEqual(repository.currentContext.phase, .finalizing)
        XCTAssertEqual(store.fetchSleepEvents(forSession: "2026-09-11").count, 1)
        XCTAssertTrue(repository.fetchDoseEvents(forSessionDate: "2026-09-11").isEmpty)
    }

    func test_finalWakeProjectionFailureRollsBackEventAndPreservesDose() {
        let store = EventStorage.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-11T23:00:00Z")!
        let repository = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        XCTAssertEqual(sqlite3_exec(store.db, "CREATE TRIGGER reject_wake BEFORE UPDATE OF terminal_state ON sleep_sessions BEGIN SELECT RAISE(ABORT,'test'); END", nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(repository.setWakeFinalTime(now))
        XCTAssertNil(repository.wakeFinalTime)
        XCTAssertEqual(repository.dose1Time, now)
        XCTAssertTrue(store.fetchSleepEvents(forSession: "2026-09-11").isEmpty)
        XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER reject_wake", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(repository.setWakeFinalTime(now))
        XCTAssertEqual(store.fetchSleepEvents(forSession: "2026-09-11").count, 1)
        XCTAssertEqual(repository.wakeFinalTime, now)
    }

    func test_generalMedicationWriteFailureThrowsAndConfirmedDuplicateSurvivesRetry() throws {
        let store = EventStorage.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-11T23:00:00Z")!
        let repository = SessionRepository(storage: store, clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        _ = try repository.logMedicationEntry(medicationId: "adderall_ir", doseMg: 10, takenAt: now)
        let reviewed = try repository.medicationDuplicateReview(medicationId: "adderall_ir", takenAt: now).tokens
        XCTAssertEqual(sqlite3_exec(store.db, "CREATE TRIGGER reject_med BEFORE INSERT ON medication_events BEGIN SELECT RAISE(ABORT,'test'); END", nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try repository.logMedicationEntry(medicationId: "adderall_ir", doseMg: 10, takenAt: now, confirmedDuplicate: true, reviewedDuplicateTokens: reviewed))
        XCTAssertEqual(repository.listMedicationEntries(for: "2026-09-11").count, 1)
        XCTAssertEqual(sqlite3_exec(store.db, "DROP TRIGGER reject_med", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(try repository.logMedicationEntry(medicationId: "adderall_ir", doseMg: 10, takenAt: now).isDuplicate)
        XCTAssertFalse(try repository.logMedicationEntry(medicationId: "adderall_ir", doseMg: 10, takenAt: now, confirmedDuplicate: true, reviewedDuplicateTokens: reviewed).isDuplicate)
        XCTAssertEqual(repository.listMedicationEntries(for: "2026-09-11").count, 2)
        XCTAssertTrue(repository.listMedicationEntries(for: "2026-09-11").contains { $0.confirmedDuplicate })
        XCTAssertNil(repository.dose1Time)
    }

    func test_caffeineUnitsRoundTripAndInvalidEditLeavesOriginalIntact() throws {
        let date = "2026-01-14", identity = "caffeine-units"
        storage.closeHistoricalSession(sessionId: identity, sessionDate: date, end: fixedNow, terminalState: "incomplete_missed_checkin")
        var answers = PreSleepLogAnswers(stimulants: .coffee, caffeineLastAmountMg: 95, caffeineDailyTotalMg: 12)
        var amounts = CaffeineAmounts()
        amounts.lastVolumeUSFlOz = 12.5
        amounts.dailyVolumeUSFlOz = 20.25
        amounts.lastCaffeineMg = 0
        amounts.dailyCaffeineMg = 95.5
        amounts.source = .labelReported
        answers.caffeineAmounts = amounts
        let saved = try storage.savePreSleepLogOrThrow(sessionId: identity, answers: answers, now: fixedNow)
        let reopened = try XCTUnwrap(storage.fetchMostRecentPreSleepLog(sessionId: identity)?.answers)
        XCTAssertEqual(reopened.caffeineAmounts, amounts)
        XCTAssertEqual(reopened.caffeineLastAmountMg, 95)
        XCTAssertEqual(reopened.caffeineDailyTotalMg, 12, "Legacy amounts must not be silently changed or assigned units")
        XCTAssertNil(reopened.caffeineLastIntakeAt)
        let response = storage.preSleepResponsesByQuestionID(reopened)
        let normalized = try XCTUnwrap(response["pre.substances.caffeine.amounts"] as? [String: Any])
        XCTAssertEqual(normalized["lastVolumeUSFlOz"] as? Double, 12.5)
        XCTAssertEqual(normalized["lastCaffeineMg"] as? Double, 0)
        XCTAssertEqual(response["pre.substances.caffeine.legacy.unit"] as? String, "unverified")
        XCTAssertNil(response["pre.substances.caffeine.last_amount_mg"])
        let bundle = try JSONSerialization.jsonObject(with: StudioBundleExporter().buildStudioInsightsBundleDataForTesting(using: repo, sessionDates: [date])) as? [String: Any]
        let exported = try XCTUnwrap((bundle?["dateGroups"] as? [[String: Any]])?.first?["preSleep"] as? [String: Any])
        XCTAssertEqual((exported["caffeineAmounts"] as? [String: Any])?["dailyCaffeineMg"] as? Double, 95.5)
        XCTAssertEqual(exported["caffeineLegacyLastAmount"] as? Int, 95)
        XCTAssertNil(exported["caffeineLastAmountMg"])
        answers.caffeineAmounts?.dailyVolumeUSFlOz = 1
        XCTAssertThrowsError(try storage.savePreSleepLogOrThrow(sessionId: identity, answers: answers, now: fixedNow, existingLog: saved))
        XCTAssertEqual(storage.fetchMostRecentPreSleepLog(sessionId: identity)?.answers?.caffeineAmounts, amounts)
        answers.caffeineAmounts?.version = 2
        XCTAssertThrowsError(try storage.savePreSleepLogOrThrow(sessionId: identity, answers: answers, now: fixedNow, existingLog: saved))
        XCTAssertTrue(repo.fetchDoseEvents(forSessionDate: date).isEmpty)
    }

    func test_morningPatternObservationRetriesReopensAndExportsWithoutChangingPreferencesOrBedtime() async throws {
        let suite = "morning-pattern-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let patterns = SavedPainPatternStore(defaults: defaults)
        let back = PreSleepLogAnswers.PainEntry(area: .midBack, side: .both, intensity: 7, sensations: [.tightness])
        let feet = PreSleepLogAnswers.PainEntry(area: .ankleFoot, side: .both, intensity: 5, sensations: [.numbness], notes: "Bedtime note")
        try patterns.remember(back); try patterns.remember(feet)
        let preferenceBytes = defaults.data(forKey: SavedPainPatternStore.key)
        let date = "2026-01-14", identity = "morning-pattern-night"
        storage.closeHistoricalSession(sessionId: identity, sessionDate: date, end: fixedNow, terminalState: "incomplete_missed_checkin")
        var bedtime = DoseTap.PreSleepLogAnswers(); bedtime.bodyPain = .moderate; bedtime.painEntries = [back, feet]
        _ = try storage.savePreSleepLogOrThrow(sessionId: identity, answers: bedtime, now: fixedNow)
        let savedBedtime = try XCTUnwrap(storage.fetchMostRecentPreSleepLog(sessionId: identity))
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        XCTAssertTrue(model.painEntries.isEmpty)
        model.hasPhysicalSymptoms = true
        var confirmed = feet; confirmed.intensity = 0; confirmed.notes = nil
        model.upsertPainEntries([confirmed], replacingEntryKey: nil)
        XCTAssertEqual(model.painEntries, [confirmed])
        let recordID = model.toStoredCheckIn().id
        XCTAssertEqual(sqlite3_exec(storage.db, "CREATE TEMP TRIGGER reject_pattern BEFORE INSERT ON checkin_submissions BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END", nil, nil, nil), SQLITE_OK)
        defer { sqlite3_exec(storage.db, "DROP TRIGGER IF EXISTS reject_pattern", nil, nil, nil) }
        let failed = await model.submit(using: repo)
        XCTAssertFalse(failed)
        XCTAssertEqual(model.painEntries, [confirmed])
        XCTAssertNotNil(model.submissionErrorMessage)
        XCTAssertNil(repo.fetchMorningCheckIn(for: date))
        XCTAssertTrue(storage.fetchSymptomEvents(sessionDate: date).filter { $0.sourceRecordId == recordID }.isEmpty)
        XCTAssertEqual(sqlite3_exec(storage.db, "DROP TRIGGER reject_pattern", nil, nil, nil), SQLITE_OK)
        let retried = await model.submit(using: repo)
        XCTAssertTrue(retried)
        repo.reload()
        let stored = try XCTUnwrap(repo.fetchMorningCheckIn(for: date))
        XCTAssertEqual(stored.id, recordID)
        let reopened = MorningCheckInViewModel(sessionId: identity, sessionDate: date, existing: stored)
        XCTAssertEqual(reopened.painEntries, [confirmed])
        let response = storage.morningResponsesByQuestionID(stored)
        let normalized = try XCTUnwrap(response["pain.entries"] as? [[String: Any]])
        XCTAssertEqual(normalized.count, 1)
        XCTAssertEqual(normalized.first?["intensity"] as? Int, 0)
        let symptoms = storage.fetchSymptomEvents(sessionDate: date).filter { $0.sourceRecordId == recordID }
        XCTAssertEqual(symptoms.count, 1)
        XCTAssertEqual(symptoms.first?.severity0to10, 0)
        let bundle = try JSONSerialization.jsonObject(with: StudioBundleExporter().buildStudioInsightsBundleDataForTesting(using: repo, sessionDates: [date])) as? [String: Any]
        let exported = try XCTUnwrap((bundle?["dateGroups"] as? [[String: Any]])?.first?["morning"] as? [String: Any])
        XCTAssertEqual(exported["rawPhysicalSymptomsJson"] as? String, stored.physicalSymptomsJson)
        XCTAssertEqual(storage.fetchCheckInSubmissionCount(sessionDate: date, checkInType: .morning), 1)
        XCTAssertEqual(storage.fetchMostRecentPreSleepLog(sessionId: identity)?.answers?.painEntries, savedBedtime.answers?.painEntries)
        XCTAssertEqual(defaults.data(forKey: SavedPainPatternStore.key), preferenceBytes)
        XCTAssertEqual(Set(SavedPainPatternStore(defaults: defaults).entries), Set([back, feet]))
        XCTAssertTrue(repo.fetchDoseEvents(forSessionDate: date).isEmpty)
        reopened.removePainEntry(confirmed.entryKey)
        XCTAssertTrue(repo.saveMorningCheckIn(reopened.toStoredCheckIn(), sessionDateOverride: date))
        XCTAssertTrue(storage.fetchSymptomEvents(sessionDate: date).filter { $0.sourceRecordId == recordID }.isEmpty)
        XCTAssertTrue(MorningCheckInViewModel(sessionId: identity, sessionDate: date,
            existing: try XCTUnwrap(repo.fetchMorningCheckIn(for: date))).painEntries.isEmpty)
        XCTAssertEqual(defaults.data(forKey: SavedPainPatternStore.key), preferenceBytes)
        XCTAssertEqual(storage.fetchMostRecentPreSleepLog(sessionId: identity)?.answers?.painEntries, savedBedtime.answers?.painEntries)
    }

    func test_nonLocalizedMorningSymptomsSaveWithoutPainEntries() async throws {
        for (index, symptom) in ["headache", "reflux", "urgency", "stiffness", "soreness", "restlessness"].enumerated() {
            let date = String(format: "2026-01-%02d", 8 + index)
            let model = MorningCheckInViewModel(sessionId: "symptom-\(symptom)", sessionDate: date, loadRememberedSettings: false)
            storage.closeHistoricalSession(sessionId: model.sessionId, sessionDate: date, end: fixedNow, terminalState: "incomplete_missed_checkin")
            model.hasPhysicalSymptoms = true
            switch symptom {
            case "headache": model.hasHeadache = true
            case "reflux": model.refluxBurden = .moderate
            case "urgency": model.bathroomUrgencyBurden = .moderate
            case "stiffness": model.muscleStiffness = .moderate
            case "soreness": model.muscleSoreness = .moderate
            default: model.restlessLegsBurden = .moderate
            }
            let saved = await model.submit(using: repo)
            XCTAssertTrue(saved, symptom)
            let stored = try XCTUnwrap(repo.fetchMorningCheckIn(for: date))
            let physical = decodeJSONDictionary(try XCTUnwrap(stored.physicalSymptomsJson))
            XCTAssertTrue((physical["painEntries"] as? [[String: Any]])?.isEmpty == true)
            XCTAssertNil(physical["painType"])
            XCTAssertNil(physical["painSeverity"])
            let reopened = MorningCheckInViewModel(sessionId: model.sessionId, sessionDate: date, existing: stored)
            XCTAssertTrue(reopened.hasPhysicalSymptoms)
            XCTAssertTrue(reopened.painEntries.isEmpty)
            XCTAssertEqual(reopened.hasHeadache, model.hasHeadache)
            XCTAssertEqual(reopened.refluxBurden, model.refluxBurden)
            XCTAssertEqual(reopened.bathroomUrgencyBurden, model.bathroomUrgencyBurden)
            XCTAssertEqual(reopened.muscleStiffness, model.muscleStiffness)
            XCTAssertEqual(reopened.muscleSoreness, model.muscleSoreness)
            XCTAssertEqual(reopened.restlessLegsBurden, model.restlessLegsBurden)
            XCTAssertTrue(repo.fetchDoseEvents(forSessionDate: date).isEmpty)
        }
        XCTAssertTrue(repo.fetchDoseEvents(forSessionDate: "2026-01-14").isEmpty)
    }

    func test_deselectedHeadacheCannotAffectCurrentPayloadOrBurden() throws {
        let model = MorningCheckInViewModel(sessionId: "headache-review", sessionDate: "2026-01-14", loadRememberedSettings: false)
        model.hasPhysicalSymptoms = true
        model.painEntries = [.init(area: .lowerBack, side: .both, intensity: 2, sensations: [.aching])]
        model.hasHeadache = true
        model.headacheSeverity = .migraine
        model.isMigraine = true
        XCTAssertEqual(model.derivedPainBurden, .extreme)
        model.hasHeadache = false
        XCTAssertEqual(model.derivedPainBurden, .mild)
        let physical = decodeJSONDictionary(try XCTUnwrap(model.toStoredCheckIn().physicalSymptomsJson))
        XCTAssertEqual(physical["hasHeadache"] as? Bool, false)
        for key in ["headacheSeverity", "headacheLocation", "isMigraine"] { XCTAssertNil(physical[key], key) }
        XCTAssertEqual(physical["painBurden"] as? String, "mild")
        XCTAssertEqual((physical["painEntries"] as? [[String: Any]])?.first?["intensity"] as? Int, 2)
        model.hasPhysicalSymptoms = false
        XCTAssertEqual(model.derivedPainBurden, .none)
        XCTAssertNil(model.toStoredCheckIn().physicalSymptomsJson)
    }

    func test_morningEditRemovesInactiveHeadacheDetailsFromSavedAndNormalizedAnswers() throws {
        let date = "2026-01-14"
        let model = MorningCheckInViewModel(sessionId: "edit-headache", sessionDate: date, loadRememberedSettings: false)
        storage.closeHistoricalSession(sessionId: model.sessionId, sessionDate: date, end: fixedNow, terminalState: "incomplete_missed_checkin")
        model.hasPhysicalSymptoms = true
        model.hasHeadache = true
        model.headacheSeverity = .migraine
        model.isMigraine = true
        model.refluxBurden = .moderate
        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: date))
        let original = try XCTUnwrap(repo.fetchMorningCheckIn(for: date))
        let edit = MorningCheckInViewModel(sessionId: model.sessionId, sessionDate: date, existing: original)
        edit.hasHeadache = false
        XCTAssertTrue(repo.saveMorningCheckIn(edit.toStoredCheckIn(), sessionDateOverride: date))
        let saved = try XCTUnwrap(repo.fetchMorningCheckIn(for: date))
        let physical = decodeJSONDictionary(try XCTUnwrap(saved.physicalSymptomsJson))
        XCTAssertNil(physical["isMigraine"])
        XCTAssertNil(physical["headacheSeverity"])
        XCTAssertEqual(physical["refluxBurden"] as? String, "moderate")
        let responses = storage.morningResponsesByQuestionID(saved)
        XCTAssertEqual(responses["headache.any"] as? Bool, false)
        XCTAssertNil(responses["headache.severity"])
        XCTAssertNil(responses["headache.location"])
        XCTAssertEqual(responses["sleep.reflux_burden"] as? String, "moderate")
        let bundle = try JSONSerialization.jsonObject(with: StudioBundleExporter().buildStudioInsightsBundleDataForTesting(using: repo, sessionDates: [date])) as? [String: Any]
        let exported = try XCTUnwrap((bundle?["dateGroups"] as? [[String: Any]])?.first?["morning"] as? [String: Any])
        XCTAssertEqual(exported["rawPhysicalSymptomsJson"] as? String, saved.physicalSymptomsJson)
        XCTAssertEqual(exported["painBurden"] as? String, "none")
        XCTAssertEqual(decodeJSONDictionary(try XCTUnwrap(original.physicalSymptomsJson))["isMigraine"] as? Bool, true)
    }

    func test_morningDefaultsLeaveBothMissingDosesUnrecorded() async throws {
        let date = "2026-01-14"
        storage.closeHistoricalSession(sessionId: "undosed-night", sessionDate: date,
            end: fixedNow, terminalState: "incomplete_missed_checkin")
        let model = MorningCheckInViewModel(sessionId: "undosed-night", sessionDate: date, loadRememberedSettings: false)
        XCTAssertFalse(model.reconcileDose1Taken)
        XCTAssertEqual(model.dose2Reconciliation, .leaveAsIs)
        XCTAssertNil(model.effectiveDose2Status)
        let saved = await model.submit(using: repo)
        XCTAssertTrue(saved)
        XCTAssertTrue(repo.fetchDoseEvents(forSessionDate: date).isEmpty)
        XCTAssertNotNil(repo.fetchMorningCheckIn(for: date))
    }

    func test_morningDefaultSavePreservesDose1WithoutInferringDose2() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600))
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let before = repo.fetchDoseEvents(forSessionDate: date)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        XCTAssertEqual(model.dose2Reconciliation, .leaveAsIs)
        let saved = await model.submit(using: repo)
        XCTAssertTrue(saved)
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), before)
    }

    func test_morningDefaultSavePreservesExistingTakenOrSkippedEvidence() async throws {
        for skipped in [false, true] {
            storage.clearAllData()
            repo.reload()
            repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600))
            let identity = try XCTUnwrap(repo.activeSessionId)
            let date = try XCTUnwrap(repo.activeSessionDate)
            let result = skipped
                ? repo.reconcileDose2Skipped(sessionDate: date, timestamp: fixedNow.addingTimeInterval(-3600), reason: "unsure", reasonNotes: "Original skip evidence")
                : repo.reconcileDose2(sessionDate: date, takenAt: fixedNow.addingTimeInterval(-3600), amountMg: 4500, reason: "unsure", reasonNotes: "Original taken evidence")
            XCTAssertTrue(result.isCommitted)
            let before = repo.fetchDoseEvents(forSessionDate: date)
            let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
            XCTAssertFalse(model.reconcileDose1Taken)
            XCTAssertEqual(model.dose2Reconciliation, .leaveAsIs)
            XCTAssertEqual(model.effectiveDose2Status, skipped ? .skipped : .taken)
            let saved = await model.submit(using: repo)
            XCTAssertTrue(saved)
            XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), before, "Saving answers must not replace medication identities, times, amounts or reason metadata")
        }
    }

    func test_morningTakenWithoutEstimatedTimeSavesAnswersWithoutDose() async throws {
        XCTAssertTrue(repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600)).isCommitted)
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let before = repo.fetchDoseEvents(forSessionDate: date)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        model.dose2Reconciliation = .taken

        XCTAssertNil(model.dose2Timing)
        let saved = await model.submit(using: repo)
        XCTAssertTrue(saved)
        XCTAssertNotNil(repo.fetchMorningCheckIn(for: date))
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), before)
        XCTAssertNil(repo.fetchDoseLog(forSession: date)?.dose2Time)
    }

    func test_morningExplicitDoseSelectionStillRecordsActualOccurrence() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600))
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        model.loggedDose1Time = repo.dose1Time
        model.loggedDose2Time = nil
        model.dose2Reconciliation = .taken
        model.reconcileDose2Time = fixedNow.addingTimeInterval(-3600)
        model.reconcileDose2AmountMg = 4250
        let saved = await model.submit(using: repo)
        XCTAssertTrue(saved)
        let events = repo.fetchDoseEvents(forSessionDate: date).filter { $0.eventType == "dose2" }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(repo.fetchDoseLog(forSession: date)?.dose2Time, model.reconcileDose2Time)
        XCTAssertEqual(MorningCheckInViewModel.parseDoseAmount(from: events, eventType: "dose2"), 4250)
        let raw = try XCTUnwrap(events.first?.metadata)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(metadata["time_precision"] as? String, "approximate")
        XCTAssertEqual(metadata["entry_mode"] as? String, "retrospective")
        XCTAssertEqual(metadata["surface"] as? String, "morning_check_in")
        let recordedAt = try XCTUnwrap(metadata["recorded_at_utc"] as? String)
        XCTAssertEqual(AppFormatters.parseISO8601Flexible(recordedAt), fixedNow)
    }

    func test_morningOutsideWindowEstimateRequiresFreshConfirmation() async throws {
        XCTAssertTrue(repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600)).isCommitted)
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        model.loggedDose1Time = repo.dose1Time
        model.dose2Reconciliation = .taken
        model.reconcileDose2Time = fixedNow.addingTimeInterval(-3 * 3600)
        XCTAssertTrue(model.needsOutsideWindowEstimateConfirmation)
        XCTAssertFalse(model.applyDoseReconciliation(using: repo)?.isCommitted ?? true)
        XCTAssertNil(repo.dose2Time)

        model.outsideWindowEstimateConfirmed = true
        let revisedEstimate = fixedNow.addingTimeInterval(-2 * 3600)
        model.reconcileDose2Time = revisedEstimate
        XCTAssertFalse(model.outsideWindowEstimateConfirmed)
        XCTAssertFalse(model.applyDoseReconciliation(using: repo)?.isCommitted ?? true)
        XCTAssertNil(repo.dose2Time)

        model.outsideWindowEstimateConfirmed = true
        let saved = await model.submit(using: repo)
        XCTAssertTrue(saved)
        XCTAssertEqual(repo.fetchDoseLog(forSession: date)?.dose2Time, revisedEstimate)
        let raw = try XCTUnwrap(repo.fetchDoseEvents(forSessionDate: date).first { $0.eventType == "dose2" }?.metadata)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(metadata["is_early"] as? Bool, true)
        XCTAssertEqual(metadata["is_late"] as? Bool, false)
    }

    func test_morningEstimatePreservesDose2OutcomeRecordedAfterFormOpened() async throws {
        XCTAssertTrue(repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600)).isCommitted)
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        model.loggedDose1Time = repo.dose1Time
        model.dose2Reconciliation = .taken
        model.reconcileDose2Time = fixedNow.addingTimeInterval(-3600)

        XCTAssertTrue(repo.reconcileDose2Skipped(sessionDate: date).isCommitted)
        let recorded = repo.fetchDoseEvents(forSessionDate: date)
        let staleSubmission = await model.submit(using: repo)
        XCTAssertFalse(staleSubmission)
        XCTAssertNotNil(model.submissionErrorMessage)
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), recorded)
        XCTAssertNil(repo.fetchMorningCheckIn(for: date))

        model.dose2Reconciliation = .leaveAsIs
        let answersOnly = await model.submit(using: repo)
        XCTAssertTrue(answersOnly)
        XCTAssertNotNil(repo.fetchMorningCheckIn(for: date))
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), recorded)
    }

    func test_questionnaireRetryDoesNotRepeatCommittedMedicationCorrections() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600))
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        model.loggedDose1Time = repo.dose1Time
        model.loggedDose2Time = nil
        model.dose2Reconciliation = .taken
        model.reconcileDose2Time = fixedNow.addingTimeInterval(-3600)
        XCTAssertEqual(sqlite3_exec(storage.db, "CREATE TEMP TRIGGER reject_morning BEFORE INSERT ON checkin_submissions BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END", nil, nil, nil), SQLITE_OK)
        defer { sqlite3_exec(storage.db, "DROP TRIGGER IF EXISTS reject_morning", nil, nil, nil) }
        let first = await model.submit(using: repo)
        XCTAssertFalse(first)
        XCTAssertTrue(model.hasCommittedDoseReconciliation)
        let committed = repo.fetchDoseEvents(forSessionDate: date)
        XCTAssertEqual(committed.filter { $0.eventType == "dose1" || $0.eventType == "dose2" }.count, 2)
        let second = await model.submit(using: repo)
        XCTAssertFalse(second)
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), committed, "A failed questionnaire retry must preserve medication UUIDs and metadata")
        XCTAssertTrue(repo.reconcileDose2(sessionDate: date, takenAt: fixedNow.addingTimeInterval(-1800), amountMg: 4500).isCommitted)
        let newerCorrection = repo.fetchDoseEvents(forSessionDate: date)
        XCTAssertEqual(sqlite3_exec(storage.db, "DROP TRIGGER reject_morning", nil, nil, nil), SQLITE_OK)
        let final = await model.submit(using: repo)
        XCTAssertTrue(final)
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), newerCorrection, "Questionnaire-only retry cannot overwrite a newer medication correction")
        XCTAssertEqual(storage.fetchCheckInSubmissionCount(sessionDate: date, checkInType: .morning), 1)
    }

    func test_morningSubmitReportsFailureAndPreservesDraftForRetry() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-4 * 3600))
        repo.setDose2Time(fixedNow.addingTimeInterval(-3600))
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        model.notes = "Retain these morning answers"
        let recordID = model.toStoredCheckIn().id
        XCTAssertEqual(model.toStoredCheckIn().id, recordID, "Retries keep one questionnaire identity")
        XCTAssertEqual(sqlite3_exec(storage.db, "CREATE TEMP TRIGGER reject_morning BEFORE INSERT ON checkin_submissions BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END", nil, nil, nil), SQLITE_OK)
        defer { sqlite3_exec(storage.db, "DROP TRIGGER IF EXISTS reject_morning", nil, nil, nil) }
        let failed = await model.submit(using: repo)
        XCTAssertFalse(failed)
        XCTAssertTrue(model.submissionErrorMessage?.contains("not saved") == true)
        XCTAssertEqual(model.notes, "Retain these morning answers")
        XCTAssertFalse(model.isSubmitting)
        XCTAssertEqual(repo.activeSessionId, identity)
        XCTAssertEqual(sqlite3_exec(storage.db, "DROP TRIGGER reject_morning", nil, nil, nil), SQLITE_OK)
        let retried = await model.submit(using: repo)
        XCTAssertTrue(retried)
        XCTAssertNil(model.submissionErrorMessage)
        XCTAssertEqual(repo.fetchMorningCheckIn(for: date)?.id, recordID)
        XCTAssertEqual(storage.fetchCheckInSubmissionCount(sessionDate: date, checkInType: .morning), 1)
        XCTAssertNil(repo.activeSessionId)
    }

    func test_morningSaveFailureKeepsSessionOpenAndRetryCommits() throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-3600))
        let identity = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: identity, sessionDate: date, loadRememberedSettings: false)
        let draft = model.toStoredCheckIn()
        let doses = repo.fetchDoseEvents(forSessionDate: date)
        XCTAssertEqual(sqlite3_exec(storage.db, "CREATE TEMP TRIGGER reject_morning BEFORE INSERT ON checkin_submissions BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END", nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(repo.saveMorningCheckIn(draft, sessionDateOverride: date))
        XCTAssertEqual(repo.activeSessionId, identity)
        XCTAssertNil(repo.fetchMorningCheckIn(for: date))
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: date), doses)
        XCTAssertEqual(sqlite3_exec(storage.db, "DROP TRIGGER reject_morning", nil, nil, nil), SQLITE_OK)
        XCTAssertTrue(repo.saveMorningCheckIn(draft, sessionDateOverride: date))
        XCTAssertNil(repo.activeSessionId)
        XCTAssertEqual(repo.fetchMorningCheckIn(for: date)?.id, draft.id)
        XCTAssertNil(storage.mostRecentIncompleteSession(excluding: "2099-01-01"))
    }

    func test_legacyMorningCompletionSuppressesOnlyUnambiguousNightReminder() throws {
        let date = "2026-01-14"
        storage.closeHistoricalSession(sessionId: "old-night", sessionDate: date, end: fixedNow, terminalState: "incomplete_missed_checkin")
        let model = MorningCheckInViewModel(sessionId: date, sessionDate: date, loadRememberedSettings: false)
        let draft = model.toStoredCheckIn()
        // Historical versions wrote date placeholders rather than the UUID.
        let local = DoseTap.StoredMorningCheckIn(id: draft.id, sessionId: date, timestamp: fixedNow, sessionDate: date,
            sleepQuality: 3, feelRested: "moderate", grogginess: "mild", sleepInertiaDuration: "5-15", dreamRecall: "none",
            hasPhysicalSymptoms: false, physicalSymptomsJson: nil, hasRespiratorySymptoms: false, respiratorySymptomsJson: nil,
            mentalClarity: 3, mood: "neutral", anxietyLevel: "none", readinessForDay: 3,
            hadSleepParalysis: false, hadHallucinations: false, hadAutomaticBehavior: false, fellOutOfBed: false,
            hadConfusionOnWaking: false, usedSleepTherapy: false, sleepTherapyJson: nil,
            hasSleepEnvironment: false, sleepEnvironmentJson: nil, notes: nil)
        storage.saveMorningCheckIn(local, forSession: date)
        XCTAssertNil(storage.mostRecentIncompleteSession(excluding: "2099-01-01"))
        storage.closeHistoricalSession(sessionId: "another-night", sessionDate: date, end: fixedNow, terminalState: "incomplete_missed_checkin")
        XCTAssertEqual(storage.mostRecentIncompleteSession(excluding: "2099-01-01"), date)
    }

    func test_morningSaveDoesNotRetargetAnOlderFormToCurrentIdentity() throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-3600))
        let currentID = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let model = MorningCheckInViewModel(sessionId: "older-identity", sessionDate: date, loadRememberedSettings: false)
        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: date))
        XCTAssertEqual(repo.activeSessionId, currentID)
        XCTAssertNil(storage.fetchMorningCheckIn(sessionKey: currentID))
        XCTAssertNotNil(storage.fetchMorningCheckIn(sessionKey: "older-identity"))
    }

    func test_lastFood_roundTripMissingnessAndNoCarryForward() throws {
        var answers = try JSONDecoder().decode(DoseTap.PreSleepLogAnswers.self,
            from: Data(#"{"lateMeal":"heavy"}"#.utf8))
        XCTAssertNil(answers.lastFood)
        XCTAssertEqual(answers.lateMeal, .heavyMeal)
        answers.lastFood = .init(finishedAt: fixedNow.addingTimeInterval(-7200), kind: .snack,
            highFat: nil, notes: "  toast  ")
        let saved = try storage.savePreSleepLogOrThrow(sessionId: nil, answers: answers, now: fixedNow)
        let restored = try XCTUnwrap(storage.fetchMostRecentPreSleepLog()?.answers?.lastFood)
        XCTAssertEqual(restored.finishedAt, answers.lastFood?.finishedAt)
        XCTAssertEqual(restored.kind, .snack)
        XCTAssertNil(restored.highFat)
        XCTAssertEqual(restored.notes, "toast")
        XCTAssertNotNil(saved.answers?.lastFood)
        let responses = decodeJSONDictionary(try XCTUnwrap(storage.fetchCheckInSubmissions(checkInType: .preNight).first).responsesJson)
        XCTAssertEqual(responses["pre.food.last.kind"] as? String, "snack")
        XCTAssertNil(responses["pre.food.last.high_fat"])
        let carried = answers.carriedForwardForNewNight(referenceDate: fixedNow.addingTimeInterval(86400))
        XCTAssertNil(carried.lastFood)
        XCTAssertNil(carried.lateMeal)
        XCTAssertNil(carried.lateMealEndedAt)
        for choice in [false, true] {
            answers.lastFood?.highFat = choice
            let updated = try storage.savePreSleepLogOrThrow(sessionId: nil, answers: answers, now: fixedNow, existingLog: saved)
            XCTAssertEqual(updated.answers?.lastFood?.highFat, choice)
        }
        answers.lastFood = nil
        _ = try storage.savePreSleepLogOrThrow(sessionId: nil, answers: answers, now: fixedNow, existingLog: saved)
        XCTAssertNil(storage.fetchMostRecentPreSleepLog()?.answers?.lastFood)
        let cleared = decodeJSONDictionary(try XCTUnwrap(storage.fetchCheckInSubmissions(checkInType: .preNight).first).responsesJson)
        XCTAssertFalse(cleared.keys.contains { $0.hasPrefix("pre.food.last.") })
        XCTAssertEqual(storage.fetchMostRecentPreSleepLog()?.answers?.lateMeal, .heavyMeal)
    }

    func test_lastFood_rejectsInvalidTimeAndNotesWithoutWriting() throws {
        var answers = DoseTap.PreSleepLogAnswers()
        for time in [fixedNow.addingTimeInterval(1), Date(timeIntervalSince1970: .infinity)] {
            answers.lastFood = .init(finishedAt: time)
            XCTAssertThrowsError(try storage.savePreSleepLogOrThrow(sessionId: nil, answers: answers, now: fixedNow))
        }
        answers.lastFood = .init(finishedAt: fixedNow, notes: String(repeating: "a", count: 501))
        XCTAssertThrowsError(try storage.savePreSleepLogOrThrow(sessionId: nil, answers: answers, now: fixedNow))
        XCTAssertNil(storage.fetchMostRecentPreSleepLog())
        XCTAssertTrue(storage.fetchCheckInSubmissions(checkInType: .preNight).isEmpty)
    }
    
    private var storage: EventStorage!
    private var repo: SessionRepository!
    private var cancellables: Set<AnyCancellable> = []
    private var savedSchedule: (prep: Int, wake: Int, cutoff: Int)!
    
    /// Fixed clock well after the 18:00 UTC rollover so dose times at
    /// `Date() - N min` never cross a session boundary on CI (UTC).
    private let fixedNow: Date = {
        ISO8601DateFormatter().date(from: "2026-01-15T23:00:00Z")!
    }()
    
    override func setUp() async throws {
        let settings = UserSettingsManager.shared
        savedSchedule = (settings.prepTimeMinutes, settings.wakeTimeMinutes, settings.missedCheckInCutoffHours)
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        settings.missedCheckInCutoffHours = 4
        // Use shared storage for integration tests
        // Note: In production, we'd want an in-memory SQLite mode for isolation
        storage = EventStorage.shared
        repo = SessionRepository(
            storage: storage,
            clock: { [fixedNow] in fixedNow },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )

        // Clear any existing data for clean test state
        storage.clearAllData()
        repo.reload()
    }
    
    override func tearDown() async throws {
        cancellables.removeAll()
        // Clean up test data
        storage.clearAllData()
        let settings = UserSettingsManager.shared
        settings.prepTimeMinutes = savedSchedule.prep
        settings.wakeTimeMinutes = savedSchedule.wake
        settings.missedCheckInCutoffHours = savedSchedule.cutoff
    }
    
    // MARK: - Test: Delete Active Session Clears Tonight State
    
    /// This is THE critical test that catches the two-sources-of-truth bug.
    /// When active session is deleted, Tonight tab must show empty state.
    func test_deleteActiveSession_clearsTonightState() async throws {
        // Arrange: Create a session with dose data
        let now = Date()
        repo.setDose1Time(now.addingTimeInterval(-60 * 60)) // 1 hour ago
        repo.setDose2Time(now.addingTimeInterval(-30 * 60)) // 30 min ago

        // Verify session exists
        XCTAssertNotNil(repo.dose1Time, "Dose 1 should be set")
        XCTAssertNotNil(repo.dose2Time, "Dose 2 should be set")
        XCTAssertNotNil(repo.activeSessionDate, "Active session should exist")
        
        let sessionDate = repo.currentSessionDateString()
        
        // Act: Delete the active session
        repo.deleteSession(sessionDate: sessionDate)
        
        // Assert: Tonight state is cleared
        XCTAssertNil(repo.dose1Time, "Dose 1 should be nil after delete")
        XCTAssertNil(repo.dose2Time, "Dose 2 should be nil after delete")
        XCTAssertNil(repo.activeSessionDate, "Active session should be nil after delete")
        XCTAssertNil(repo.activeSessionId, "Active session id should be nil after delete")
        XCTAssertNil(repo.activeSessionStart, "Active session start should be nil after delete")
        XCTAssertNil(repo.activeSessionEnd, "Active session end should be nil after delete")
        XCTAssertEqual(repo.snoozeCount, 0, "Snooze count should reset")
        XCTAssertFalse(repo.dose2Skipped, "Skip state should reset")
    }

    func test_insertSleepEvent_canonicalizesBriefWakeAlias() async throws {
        repo.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "brief_wake",
            timestamp: fixedNow,
            colorHex: nil
        )

        let saved = repo.fetchTonightSleepEvents().first
        XCTAssertEqual(saved?.eventType, "wake_temp", "Repository insert should canonicalize legacy Brief Wake aliases.")
    }

    func test_logSleepEvent_canonicalizesBriefWakeAlias() async throws {
        repo.logSleepEvent(eventType: "brief_wake", timestamp: fixedNow)

        let saved = repo.fetchTonightSleepEvents().first
        XCTAssertEqual(saved?.eventType, "wake_temp", "High-level logging should canonicalize legacy Brief Wake aliases.")
    }
    
    // MARK: - Test: Delete Inactive Session Preserves Active State
    
    /// Deleting a past session should NOT affect Tonight's current state.
    func test_deleteInactiveSession_preservesActiveState() async throws {
        // Arrange: Create current session
        let now = Date()
        repo.setDose1Time(now)
        
        let currentSessionDate = repo.currentSessionDateString()
        XCTAssertNotNil(repo.dose1Time)
        
        // Create a fake "past" session date (not the current one)
        let pastSessionDate = "2024-01-01" // Definitely not today
        
        // Act: Delete the past (inactive) session
        repo.deleteSession(sessionDate: pastSessionDate)
        
        // Assert: Active session state is preserved
        XCTAssertNotNil(repo.dose1Time, "Dose 1 should still exist")
        XCTAssertEqual(repo.activeSessionDate, currentSessionDate, "Active session should be unchanged")
    }
    
    // MARK: - Test: Change Signal is Broadcast on Delete
    
    /// Verify that sessionDidChange fires when session is deleted.
    func test_deleteSession_broadcastsChangeSignal() async throws {
        // Arrange
        let now = Date()
        repo.setDose1Time(now)
        let sessionDate = repo.currentSessionDateString()
        
        var changeReceived = false
        let expectation = XCTestExpectation(description: "Change signal received")
        
        repo.sessionDidChange
            .first()
            .sink { _ in
                changeReceived = true
                expectation.fulfill()
            }
            .store(in: &cancellables)
        
        // Act
        repo.deleteSession(sessionDate: sessionDate)
        
        // Assert
        await fulfillment(of: [expectation], timeout: 1.0)
        XCTAssertTrue(changeReceived, "sessionDidChange should fire on delete")
    }

    /// Async deletion path should mirror sync deletion semantics for active sessions.
    func test_deleteSessionAsync_clearsActiveSessionState() async throws {
        let now = Date()
        repo.setDose1Time(now.addingTimeInterval(-60 * 60))
        repo.setDose2Time(now.addingTimeInterval(-30 * 60))
        let sessionDate = repo.currentSessionDateString()

        await repo.deleteSessionAsync(sessionDate: sessionDate)

        XCTAssertNil(repo.dose1Time, "Dose 1 should be nil after async delete")
        XCTAssertNil(repo.dose2Time, "Dose 2 should be nil after async delete")
        XCTAssertNil(repo.activeSessionDate, "Active session should be nil after async delete")
        XCTAssertNil(repo.activeSessionId, "Active session id should be nil after async delete")
        XCTAssertNil(repo.activeSessionStart, "Active session start should be nil after async delete")
        XCTAssertNil(repo.activeSessionEnd, "Active session end should be nil after async delete")
        XCTAssertEqual(repo.snoozeCount, 0, "Snooze count should reset after async delete")
    }

    /// Async timeline/history query path should stay functionally equivalent to sync facade.
    func test_fetchRecentSessionsAsync_matchesSyncResults() async throws {
        let dose1 = Date().addingTimeInterval(-160 * 60)
        repo.setDose1Time(dose1)
        repo.setDose2Time(dose1.addingTimeInterval(165 * 60))

        let sync = repo.fetchRecentSessions(days: 7)
        let async = await repo.fetchRecentSessionsAsync(days: 7)

        XCTAssertEqual(async.map(\.sessionDate), sync.map(\.sessionDate), "Async and sync recent sessions should match")
    }
    
    // MARK: - Test: Reload Syncs from Storage
    
    func test_reload_syncsFromStorage() async throws {
        // Arrange: Save directly to storage (simulating data from another source)
        let now = Date()
        storage.saveDose1(timestamp: now)
        
        // Create fresh repo that hasn't seen this data
        let freshRepo = SessionRepository(
            storage: storage,
            clock: { [fixedNow] in fixedNow },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        
        // Assert: Fresh repo loaded the data
        XCTAssertNotNil(freshRepo.dose1Time, "Fresh repo should load existing dose1")
    }
    
    // MARK: - Test: Clear Tonight Clears Active Session
    
    func test_clearTonight_clearsActiveSession() async throws {
        // Arrange
        repo.setDose1Time(fixedNow)
        repo.incrementSnooze()
        repo.setDose2Time(fixedNow.addingTimeInterval(1))
        
        XCTAssertNotNil(repo.dose1Time)
        XCTAssertNotNil(repo.dose2Time)
        XCTAssertEqual(repo.snoozeCount, 1)
        
        // Act
        repo.clearTonight()
        
        // Assert
        XCTAssertNil(repo.dose1Time)
        XCTAssertNil(repo.dose2Time)
        XCTAssertEqual(repo.snoozeCount, 0)
        XCTAssertNil(repo.activeSessionDate)
        XCTAssertNil(repo.activeSessionId)
        XCTAssertNil(repo.activeSessionStart)
        XCTAssertNil(repo.activeSessionEnd)
    }

    func test_setDose2WithoutDose1_isBlockedAndDoesNotWriteDoseEvent() async throws {
        let storage = EventStorage.inMemory()
        let now = fixedNow
        let repo = SessionRepository(
            storage: storage,
            clock: { now },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        let sessionDate = sessionKey(for: now, timeZone: TimeZone(identifier: "UTC")!)

        repo.setDose2Time(now)

        XCTAssertNil(repo.dose2Time, "Dose 2 must not be stored without a canonical Dose 1.")
        XCTAssertTrue(storage.fetchDoseEvents(sessionId: nil, sessionDate: sessionDate).isEmpty)
        XCTAssertTrue(storage.validateActiveDoseStateInvariant().isEmpty)
    }

    func test_reloadQuarantinesPersistedDose2WithoutDose1InsteadOfCrashing() async throws {
        let storage = EventStorage.inMemory()
        let now = fixedNow
        let sessionDate = sessionKey(for: now, timeZone: TimeZone(identifier: "UTC")!)
        storage.startSession(sessionId: "orphan-session", sessionDate: sessionDate, start: now)
        storage.insertDoseEvent(
            eventType: "dose2",
            timestamp: now,
            sessionDate: sessionDate,
            sessionId: "orphan-session"
        )

        let repo = SessionRepository(
            storage: storage,
            clock: { now },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )

        let recovered = storage.loadCurrentSessionState()
        XCTAssertNil(repo.activeSessionDate)
        XCTAssertNotNil(recovered.sessionEnd)
        XCTAssertEqual(recovered.terminalState, "invalid_dose_state")
        XCTAssertTrue(storage.validateActiveDoseStateInvariant().isEmpty)
    }

    func test_reloadQuarantinesNonCanonicalActiveDoseEventInsteadOfCrashing() async throws {
        let storage = EventStorage.inMemory()
        let now = fixedNow
        let sessionDate = sessionKey(for: now, timeZone: TimeZone(identifier: "UTC")!)
        storage.saveDose1(timestamp: now.addingTimeInterval(-60 * 60), sessionId: "legacy-session", sessionDateOverride: sessionDate)
        storage.saveDose2(timestamp: now, sessionId: "legacy-session", sessionDateOverride: sessionDate)
        executeSQL(
            "UPDATE dose_events SET event_type = 'dose_2' WHERE session_date = '\(sessionDate)' AND event_type = 'dose2'",
            on: storage
        )

        XCTAssertTrue(storage.validateActiveDoseStateInvariant().contains { $0.code == "non_canonical_dose_event_type" })

        let repo = SessionRepository(
            storage: storage,
            clock: { now },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )

        let recovered = storage.loadCurrentSessionState()
        XCTAssertNil(repo.activeSessionDate)
        XCTAssertNotNil(recovered.sessionEnd)
        XCTAssertEqual(recovered.terminalState, "invalid_dose_state")
        XCTAssertTrue(storage.validateActiveDoseStateInvariant().isEmpty)
    }

    func test_clearDose1_clearsDependentDose2AndSnoozeState() async throws {
        let dose1 = fixedNow.addingTimeInterval(-160 * 60)
        repo.setDose1Time(dose1)
        repo.incrementSnooze()
        repo.setDose2Time(dose1.addingTimeInterval(165 * 60))
        let sessionDate = try XCTUnwrap(repo.activeSessionDate)

        repo.clearDose1()

        XCTAssertNil(repo.dose1Time)
        XCTAssertNil(repo.dose2Time)
        XCTAssertEqual(repo.snoozeCount, 0)
        XCTAssertFalse(repo.dose2Skipped)
        XCTAssertTrue(storage.fetchDoseEvents(sessionId: nil, sessionDate: sessionDate).isEmpty)
        XCTAssertTrue(storage.validateActiveDoseStateInvariant().isEmpty)
    }

    func test_incrementSnoozeWithoutDose1_isBlockedAndDoesNotCreateSession() async throws {
        let storage = EventStorage.inMemory()
        let now = fixedNow
        let repo = SessionRepository(
            storage: storage,
            clock: { now },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )

        let incremented = repo.incrementSnoozeIfActive()

        XCTAssertFalse(incremented, "Snooze must not create dose state without Dose 1.")
        XCTAssertNil(repo.activeSessionDate)
        XCTAssertEqual(repo.snoozeCount, 0)
        XCTAssertTrue(storage.validateActiveDoseStateInvariant().isEmpty)
        XCTAssertTrue(storage.getAllSessionDates().isEmpty)
    }

    func test_incrementSnoozeAfterPrepRollover_isBlockedWithoutSnoozeOnlyState() async throws {
        let settings = UserSettingsManager.shared
        let previousPrepTime = settings.prepTimeMinutes
        defer { settings.prepTimeMinutes = previousPrepTime }
        settings.prepTimeMinutes = 18 * 60

        let timeZone = TimeZone(identifier: "UTC")!
        let clock = TestClock(
            now: ISO8601DateFormatter().date(from: "2026-01-15T17:50:00Z")!,
            timeZone: timeZone
        )
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(
            storage: storage,
            clock: { clock.now },
            timeZoneProvider: { clock.timeZone }
        )
        let dose1 = clock.now.addingTimeInterval(-160 * 60)
        let staleSessionDate = sessionKey(for: dose1, timeZone: timeZone)

        repo.setDose1Time(dose1)
        clock.now = ISO8601DateFormatter().date(from: "2026-01-15T18:10:00Z")!

        let incremented = repo.incrementSnoozeIfActive()

        XCTAssertFalse(incremented, "Snooze must fail after schedule rollover closes the active session.")
        XCTAssertNil(repo.activeSessionDate)
        XCTAssertEqual(repo.snoozeCount, 0)
        XCTAssertFalse(
            storage.fetchDoseEvents(sessionId: nil, sessionDate: staleSessionDate)
                .contains { $0.eventType == "snooze" },
            "Stale-session snooze must not write a snooze event."
        )
        XCTAssertTrue(storage.validateActiveDoseStateInvariant().isEmpty)
    }

    func test_clearAllData_clearsSessionIdentityState() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        repo.incrementSnooze()

        XCTAssertNotNil(repo.activeSessionDate)
        XCTAssertNotNil(repo.activeSessionId)
        XCTAssertNotNil(repo.activeSessionStart)

        repo.clearAllData()

        XCTAssertNil(repo.activeSessionDate, "clearAllData should clear active session date")
        XCTAssertNil(repo.activeSessionId, "clearAllData should clear active session id")
        XCTAssertNil(repo.activeSessionStart, "clearAllData should clear active session start")
        XCTAssertNil(repo.activeSessionEnd, "clearAllData should clear active session end")
        XCTAssertNil(repo.dose1Time, "clearAllData should clear dose1 time")
        XCTAssertNil(repo.dose2Time, "clearAllData should clear dose2 time")
        XCTAssertEqual(repo.snoozeCount, 0, "clearAllData should reset snooze count")
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "clearAllData should return to noDose1 phase")
    }

    func test_logMedicationEntry_persistsDerivedFormulationAndTimezoneOffset() async throws {
        let storage = EventStorage.inMemory()
        let takenAt = ISO8601DateFormatter().date(from: "2026-01-16T02:00:00Z")!
        let eastern = TimeZone(identifier: "America/New_York")!
        let repo = SessionRepository(
            storage: storage,
            clock: { takenAt },
            timeZoneProvider: { eastern }
        )

        _ = try repo.logMedicationEntry(
            medicationId: "adderall_xr",
            doseMg: 15,
            takenAt: takenAt,
            notes: "after dinner"
        )

        let stored = try XCTUnwrap(storage.fetchAllMedicationEvents(limit: 1).first)
        XCTAssertEqual(stored.doseUnit, "mg")
        XCTAssertEqual(stored.formulation, "xr")
        XCTAssertEqual(stored.localOffsetMinutes, eastern.secondsFromGMT(for: takenAt) / 60)
        XCTAssertEqual(stored.notes, "after dinner")
    }

    // Recovered from the retained iOS-fix branch; exercise current SQLite sync paths.
    private func isolatedSyncFixture() -> (EventStorage, SessionRepository) {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(
            storage: storage, clock: { [fixedNow] in fixedNow },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        return (storage, repo)
    }

    func test_upsertDoseEventFromSync_preservesIDAndReplacesWithoutDuplicates() throws {
        let (_, repo) = isolatedSyncFixture()
        let sessionDate = "2026-01-15"
        let recordID = "test-synced-dose"
        for revision in 1...2 {
            repo.upsertDoseEventFromSync(
                id: recordID,
                eventType: "dose1",
                timestamp: fixedNow.addingTimeInterval(Double(revision)),
                sessionDate: sessionDate,
                sessionId: "test-session-identity",
                metadata: "{\"revision\":\(revision)}"
            )
        }

        let records = repo.fetchDoseEvents(forSessionDate: sessionDate)
        XCTAssertEqual(records.count, 1)
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.id, recordID)
        XCTAssertEqual(record.timestamp, fixedNow.addingTimeInterval(2))
        XCTAssertEqual(record.metadata, "{\"revision\":2}")
        XCTAssertTrue(repo.fetchCloudKitTombstones().isEmpty)
    }

    func test_deleteDoseEventFromSync_isIdempotentAndDoesNotEchoDeletion() {
        let (_, repo) = isolatedSyncFixture()
        let sessionDate = "2026-01-15"
        for recordID in ["test-delete-dose", "test-keep-dose"] {
            repo.upsertDoseEventFromSync(
                id: recordID, eventType: "dose2", timestamp: fixedNow,
                sessionDate: sessionDate, sessionId: "test-session-identity", metadata: nil
            )
        }
        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: sessionDate).count, 2)

        repo.deleteDoseEventFromSync(id: "test-delete-dose")
        repo.deleteDoseEventFromSync(id: "test-delete-dose")

        XCTAssertEqual(repo.fetchDoseEvents(forSessionDate: sessionDate).map(\.id), ["test-keep-dose"])
        XCTAssertTrue(repo.fetchCloudKitTombstones().isEmpty,
                      "An inbound deletion must not become a new outbound deletion.")
    }

    func test_deleteMorningCheckInFromSync_clearsSubmissionWithoutEcho() throws {
        let (storage, repo) = isolatedSyncFixture()
        let sessionDate = "2026-01-15"
        let recordID = "test-delete-morning"
        let session = repo.ensureActiveSession(for: fixedNow, reason: "sync_regression_fixture")
        let checkIn = DoseTap.StoredMorningCheckIn(
            id: recordID, sessionId: session.sessionId, timestamp: fixedNow,
            sessionDate: sessionDate, notes: "Synthetic sync regression fixture"
        )
        repo.upsertMorningCheckInFromSync(checkIn)
        XCTAssertEqual(repo.fetchMorningCheckIn(for: sessionDate)?.id, recordID)
        XCTAssertEqual(storage.fetchCheckInSubmissions(sessionDate: sessionDate, checkInType: .morning).count, 1)

        repo.deleteMorningCheckInFromSync(id: recordID)
        repo.deleteMorningCheckInFromSync(id: recordID)

        XCTAssertNil(repo.fetchMorningCheckIn(for: sessionDate))
        XCTAssertTrue(storage.fetchCheckInSubmissions(sessionDate: sessionDate, checkInType: .morning).isEmpty)
        XCTAssertTrue(repo.fetchCloudKitTombstones().isEmpty)
    }

    func test_upsertPreSleepLogFromSync_persistsRowAndNormalizedSubmission() async throws {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(
            storage: storage,
            clock: { self.fixedNow },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        let log = StoredPreSleepLog(
            id: "pre-sync-1",
            sessionId: "2026-01-15",
            createdAtUtc: "2026-01-15T22:00:00.000Z",
            localOffsetMinutes: 0,
            completionState: "complete",
            answers: PreSleepLogAnswers(stressLevel: 3, notes: "sync note")
        )

        repo.upsertPreSleepLogFromSync(log, sessionDate: "2026-01-15")

        let stored = try XCTUnwrap(storage.fetchMostRecentPreSleepLog(sessionId: "2026-01-15"))
        XCTAssertEqual(stored.id, "pre-sync-1")
        XCTAssertEqual(stored.answers?.stressLevel, 3)

        let submissions = storage.fetchCheckInSubmissions(sessionDate: "2026-01-15", checkInType: .preNight)
        XCTAssertEqual(submissions.count, 1)
        XCTAssertEqual(submissions.first?.sourceRecordId, "pre-sync-1")
    }

    func test_syncDeletes_removeMedicationAndPreSleepArtifacts() async throws {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(
            storage: storage,
            clock: { self.fixedNow },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )

        repo.upsertMedicationEventFromSync(
            StoredMedicationEntry(
                id: "med-sync-1",
                sessionId: "2026-01-15",
                sessionDate: "2026-01-15",
                medicationId: "adderall_xr",
                doseMg: 10,
                takenAtUTC: fixedNow,
                doseUnit: "mg",
                formulation: "xr",
                localOffsetMinutes: 0,
                notes: "sync med"
            )
        )
        repo.upsertPreSleepLogFromSync(
            StoredPreSleepLog(
                id: "pre-sync-2",
                sessionId: "2026-01-15",
                createdAtUtc: "2026-01-15T22:05:00.000Z",
                localOffsetMinutes: 0,
                completionState: "complete",
                answers: PreSleepLogAnswers(stressLevel: 1)
            ),
            sessionDate: "2026-01-15"
        )

        repo.deleteMedicationEventFromSync(id: "med-sync-1")
        repo.deletePreSleepLogFromSync(id: "pre-sync-2")

        XCTAssertTrue(storage.fetchAllMedicationEvents(limit: 10).isEmpty)
        XCTAssertNil(storage.fetchMostRecentPreSleepLog(sessionId: "2026-01-15"))
        XCTAssertTrue(storage.fetchCheckInSubmissions(sessionDate: "2026-01-15", checkInType: .preNight).isEmpty)
    }
    
    // MARK: - Test: Mutations Broadcast Changes
    
    func test_setDose1_broadcastsChange() async throws {
        var changes = 0
        repo.sessionDidChange
            .sink { _ in changes += 1 }
            .store(in: &cancellables)
        
        repo.setDose1Time(Date())
        
        // Give Combine time to deliver
        try await Task.sleep(nanoseconds: 100_000_000) // 0.1s
        
        XCTAssertGreaterThan(changes, 0, "setDose1Time should broadcast change")
    }
    
    func test_incrementSnooze_updatesCount() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        XCTAssertEqual(repo.snoozeCount, 0)
        
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        XCTAssertEqual(repo.snoozeCount, 1)
        
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        XCTAssertEqual(repo.snoozeCount, 2)
    }
    
    func test_skipDose2_updatesState() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        XCTAssertFalse(repo.dose2Skipped)
        
        let result = repo.skipDose2()
        
        XCTAssertTrue(result.isCommitted)
        XCTAssertTrue(repo.dose2Skipped)
    }
    
    // MARK: - Test: Delete Clears Notifications (P0-3 Verification)
    
    /// Verify that deleting an active session cancels pending notifications.
    /// This test validates the P0-3 fix: notifications should not fire for deleted sessions.
    func test_deleteActiveSession_cancelsPendingNotifications() async throws {
        // Arrange: Create a session
        let now = Date()
        repo.setDose1Time(now)
        
        let sessionDate = repo.currentSessionDateString()
        XCTAssertNotNil(repo.dose1Time)
        
        // Act: Delete the active session
        repo.deleteSession(sessionDate: sessionDate)
        
        // Assert: Session state is cleared
        XCTAssertNil(repo.dose1Time, "Dose 1 should be nil after delete")
        XCTAssertNil(repo.activeSessionDate, "Active session should be nil after delete")
        
        // Note: We cannot directly verify notification cancellation in unit tests
        // without mocking UNUserNotificationCenter. This test documents the requirement.
        // Integration tests should verify: getPendingNotificationRequests returns empty array
        
        // The implementation calls cancelPendingNotifications() which removes
        // the canonical dosetap_* alarm identifiers used by AlarmService.
    }
    
    // MARK: - Test: currentContext Reflects Repository State (P0-1 Verification)
    
    /// Verify that currentContext computed property correctly reflects repository state.
    /// This validates the P0-1 fix: TonightView uses repository's currentContext, not separate state.
    func test_currentContext_reflectsRepositoryState() async throws {
        // Arrange: Empty repo
        XCTAssertNil(repo.dose1Time)
        
        // Assert: Initial context should be noDose1 phase
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "Empty repo should have noDose1 phase")
        
        // Act: Set dose 1
        let dose1Time = Date()
        repo.setDose1Time(dose1Time)
        
        // Assert: Context should now reflect dose1 state
        XCTAssertTrue(
            repo.currentContext.phase == .beforeWindow || 
            repo.currentContext.phase == .active ||
            repo.currentContext.phase == .nearClose,
            "After dose1, context should be in waiting, active, or nearClose phase"
        )
    }
    
    /// Critical test: Verify currentContext returns noDose1 after session deletion.
    /// This is THE acceptance test for P0-1: "Delete session from History and Tonight clears instantly"
    func test_currentContext_returnsNoDose1_afterDeletion() async throws {
        // Arrange: Create a session with dose 1
        let now = Date()
        repo.setDose1Time(now)
        
        let sessionDate = repo.currentSessionDateString()
        
        // Verify context reflects dose taken
        XCTAssertNotEqual(repo.currentContext.phase, .noDose1, "Should not be noDose1 before delete")
        
        // Act: Delete the session
        repo.deleteSession(sessionDate: sessionDate)
        
        // Assert: Context should return to noDose1
        XCTAssertEqual(repo.currentContext.phase, .noDose1, 
                       "After delete, context should return to noDose1 phase")
        XCTAssertNil(repo.dose1Time, "dose1Time should be nil after delete")
    }
    
    /// Verify snoozeCount is correctly reflected in currentContext
    func test_currentContext_reflectsSnoozeCount() async throws {
        // Arrange: Set dose 1 within window (150+ minutes ago)
        let dose1Time = fixedNow.addingTimeInterval(-155 * 60)
        repo.setDose1Time(dose1Time)
        
        // Initial state - no snoozes
        let initialContext = repo.currentContext
        XCTAssertEqual(initialContext.snoozeCount, 0, "Initial snooze count should be 0")
        
        // Act: Increment snooze
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        
        // Assert: Context reflects new snooze count
        XCTAssertEqual(repo.currentContext.snoozeCount, 1, "Context should reflect snooze count")
        
        // Act: Increment again
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        
        // Assert
        XCTAssertEqual(repo.currentContext.snoozeCount, 2, "Context should reflect updated snooze count")
    }
    
    /// Verify timezone change detection fires when device timezone shifts mid-session
    func test_timezoneChange_detectedAfterDose1() async throws {
        let original = TimeZone.current
        defer { NSTimeZone.default = original }
        
        // Start session in UTC
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!
        repo.setDose1Time(Date())
        XCTAssertNotNil(repo.dose1TimezoneOffsetMinutes, "Dose 1 should record timezone offset")
        
        // Simulate traveling +3h east
        NSTimeZone.default = TimeZone(secondsFromGMT: 3 * 3600)!
        
        let description = repo.checkTimezoneChange()
        XCTAssertNotNil(description, "Timezone change should be detected after offset shift")
        XCTAssertTrue(description?.contains("east") == true, "Description should indicate eastward shift")
    }

    func test_sessionKey_rollover_rules_across_timezones() {
        let ny = TimeZone(identifier: "America/New_York")!
        let utc = TimeZone(secondsFromGMT: 0)!
        
        let beforeRolloverNY = makeDate(2025, 12, 25, 14, 22, tz: ny)
        let afterRolloverNY = makeDate(2025, 12, 25, 20, 47, tz: ny)
        XCTAssertEqual(sessionKey(for: beforeRolloverNY, timeZone: ny, rolloverHour: 18), "2025-12-24")
        XCTAssertEqual(sessionKey(for: afterRolloverNY, timeZone: ny, rolloverHour: 18), "2025-12-25")
        
        let beforeRolloverUTC = makeDate(2025, 12, 25, 14, 22, tz: utc)
        let afterRolloverUTC = makeDate(2025, 12, 25, 20, 47, tz: utc)
        XCTAssertEqual(sessionKey(for: beforeRolloverUTC, timeZone: utc, rolloverHour: 18), "2025-12-24")
        XCTAssertEqual(sessionKey(for: afterRolloverUTC, timeZone: utc, rolloverHour: 18), "2025-12-25")
    }

    func test_repository_rollover_changes_sessionKey_and_broadcasts() async throws {
        storage.clearAllData()
        cancellables.removeAll()
        let tz = TimeZone(identifier: "America/New_York")!
        let clock = TestClock(now: makeDate(2025, 12, 25, 17, 0, tz: tz), timeZone: tz)
        repo = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { clock.now },
            timeZoneProvider: { clock.timeZone },
            rolloverHour: 18
        )
        
        var changeCount = 0
        let changeExpectation = expectation(description: "rollover broadcast")
        repo.sessionDidChange
            .sink { _ in
                changeCount += 1
                if changeCount == 1 {
                    changeExpectation.fulfill()
                }
            }
            .store(in: &cancellables)
        
        XCTAssertEqual(repo.currentSessionDateString(), "2025-12-24")
        
        clock.advance(hours: 3) // Cross 6 PM boundary
        repo.refreshForTimeChange()
        await fulfillment(of: [changeExpectation], timeout: 2.0)
        XCTAssertEqual(repo.currentSessionDateString(), "2025-12-25")
        XCTAssertNil(repo.activeSessionDate)
        XCTAssertNil(repo.dose1Time)
    }

    func testPriorNightOnColdLaunchOffersUnfinishedMorningReview() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = makeDate(2026, 12, 28, 23, 15, tz: zone)
        for secondDoseRecorded in [false, true] {
            let store = EventStorage.inMemory()
            let start = makeDate(2026, 12, 26, 23, 15, tz: zone)
            let id = UUID().uuidString
            let night = "2026-12-26"
            let first = store.saveDose1(timestamp: start, sessionId: id,
                sessionDateOverride: night, sessionStart: start)
            XCTAssertTrue(first.isCommitted, "\(first)")
            if secondDoseRecorded {
                let second = store.saveDose2(timestamp: start.addingTimeInterval(170 * 60),
                    sessionId: id, sessionDateOverride: night)
                XCTAssertTrue(second.isCommitted, "\(second)")
            }
            let launched = SessionRepository(storage: store,
                notificationScheduler: FakeNotificationScheduler(), clock: { now },
                timeZoneProvider: { zone }, rolloverHour: 18)
            XCTAssertFalse(launched.lastStorageReadFailed)
            XCTAssertNil(launched.activeSessionDate)
            XCTAssertEqual(launched.currentSessionKey, "2026-12-28")
            XCTAssertEqual(launched.mostRecentIncompleteSession(), night)
            XCTAssertEqual(launched.fetchDoseEvents(forSessionDate: night).count, secondDoseRecorded ? 2 : 1)
            XCTAssertNil(launched.dose1Time)
            XCTAssertNil(launched.dose2Time)
        }
    }

    func test_tonight_empty_after_rollover() async throws {
        storage.clearAllData()
        cancellables.removeAll()
        let tz = TimeZone(identifier: "America/New_York")!
        let clock = TestClock(now: makeDate(2025, 12, 25, 17, 30, tz: tz), timeZone: tz)
        repo = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { clock.now },
            timeZoneProvider: { clock.timeZone },
            rolloverHour: 18
        )
        
        repo.setDose1Time(clock.now.addingTimeInterval(-3600))
        repo.setDose2Time(clock.now)
        XCTAssertNotNil(repo.activeSessionDate, "Session should be active before rollover")
        
        clock.advance(hours: 2) // move past 6 PM
        repo.refreshForTimeChange()
        
        XCTAssertNil(repo.activeSessionDate, "Active session should clear after rollover")
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "Context should reset after rollover")
    }

    func test_activeNightKeySurvivesReloadAndDose2AcrossGroupingBoundary() throws {
        let settings = UserSettingsManager.shared
        let oldPrep = settings.prepTimeMinutes
        let oldWake = settings.wakeTimeMinutes
        defer {
            settings.prepTimeMinutes = oldPrep
            settings.wakeTimeMinutes = oldWake
        }
        settings.prepTimeMinutes = 15 * 60
        settings.wakeTimeMinutes = 20 * 60
        let tz = TimeZone(identifier: "America/New_York")!
        let now = makeDate(2025, 12, 25, 18, 30, tz: tz)
        repo = SessionRepository(storage: storage, clock: { now }, timeZoneProvider: { tz })
        XCTAssertTrue(repo.setDose1Time(now.addingTimeInterval(-180 * 60)).isCommitted)
        let activeDate = try XCTUnwrap(repo.activeSessionDate)
        XCTAssertEqual(activeDate, "2025-12-24")
        repo.reload()
        XCTAssertEqual(repo.currentSessionKey, activeDate)
        repo.refreshForTimeChange()
        XCTAssertEqual(repo.currentSessionKey, activeDate)
        XCTAssertTrue(repo.setDose2Time(now).isCommitted)
        XCTAssertEqual(repo.currentSessionKey, activeDate)
        let restarted = SessionRepository(storage: storage, clock: { now }, timeZoneProvider: { tz })
        XCTAssertEqual(restarted.currentSessionKey, activeDate)
        XCTAssertEqual(restarted.dose2Time, now)
    }

    func test_addPreSleepLog_persistsRowAndIsQueryableBySessionKey() async throws {
        storage.clearAllData()
        let answers = DoseTap.PreSleepLogAnswers()
        let log = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        guard let sessionId = log.sessionId else {
            XCTFail("Expected pre-sleep log to include sessionId")
            return
        }
        
        let count = storage.fetchPreSleepLogCount(sessionId: sessionId)
        XCTAssertEqual(count, 1, "Expected one pre-sleep log row for session")
        let fetched = storage.fetchMostRecentPreSleepLog(sessionId: sessionId)
        XCTAssertNotNil(fetched, "Expected pre-sleep log to be queryable by sessionId")
    }

    func test_addPreSleepLog_persistsNormalizedQuestionnaireSubmission() async throws {
        storage.clearAllData()
        var answers = DoseTap.PreSleepLogAnswers()
        answers.stressLevel = 4
        answers.bodyPain = .moderate
        answers.painLocations = [.back]
        answers.painType = .aching

        _ = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        let rows = storage.fetchCheckInSubmissions(checkInType: .preNight)

        XCTAssertEqual(rows.count, 1, "Expected one normalized pre-night submission")
        guard let row = rows.first else { return }
        XCTAssertEqual(row.checkInType, .preNight)
        XCTAssertFalse(row.questionnaireVersion.isEmpty)
        XCTAssertFalse(row.userId.isEmpty)

        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["overall.stress"] as? Int, 4)
        XCTAssertEqual(responses["pain.any"] as? Bool, true)
        XCTAssertEqual(responses["pain.overall_intensity"] as? Int, 6)
    }

    func test_preSleepUnansweredSubstancesRemainUnknownAfterSaveAndReload() throws {
        _ = try repo.savePreSleepLog(answers: DoseTap.PreSleepLogAnswers(), completionState: "complete")
        repo.reload()
        let restored = try XCTUnwrap(storage.fetchMostRecentPreSleepLog()?.answers)
        XCTAssertNil(restored.stimulants)
        XCTAssertNil(restored.caffeineSources)
        XCTAssertNil(restored.alcohol)
        let row = try XCTUnwrap(storage.fetchCheckInSubmissions(checkInType: .preNight).first)
        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertFalse(responses.keys.contains { $0.hasPrefix("pre.substances.caffeine.") })
        XCTAssertNil(responses["pre.substances.stimulants_after_2pm"])
        XCTAssertNil(responses["pre.substances.alcohol.any"])
    }

    func test_preSleepExplicitNoSubstancesRemainsAnAnswer() throws {
        var answers = DoseTap.PreSleepLogAnswers()
        answers.stimulants = PreSleepLogAnswers.Stimulants.none
        answers.alcohol = PreSleepLogAnswers.AlcoholLevel.none
        _ = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        let restored = try XCTUnwrap(storage.fetchMostRecentPreSleepLog()?.answers)
        XCTAssertEqual(restored.stimulants, PreSleepLogAnswers.Stimulants.none)
        XCTAssertEqual(restored.alcohol, PreSleepLogAnswers.AlcoholLevel.none)
        let row = try XCTUnwrap(storage.fetchCheckInSubmissions(checkInType: .preNight).first)
        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["pre.substances.caffeine.any"] as? Bool, false)
        XCTAssertEqual(responses["pre.substances.alcohol.any"] as? Bool, false)
    }

    func test_preSleepIndependentPainEntriesRoundTrip() throws {
        var answers = DoseTap.PreSleepLogAnswers()
        answers.bodyPain = .moderate
        let back = PreSleepLogAnswers.PainEntry(area: .midBack, side: .both, intensity: 2, sensations: [.throbbing, .tightness])
        let feet = PreSleepLogAnswers.PainEntry(area: .ankleFoot, side: .both, intensity: 5, sensations: [.pinsNeedles, .numbness])
        answers.painEntries = [back, feet]
        _ = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        repo.reload()
        let restored = try XCTUnwrap(storage.fetchMostRecentPreSleepLog()?.answers?.painEntries)
        XCTAssertEqual(Set(restored), Set([back, feet]))
        let row = try XCTUnwrap(storage.fetchCheckInSubmissions(checkInType: .preNight).first)
        let entries = try XCTUnwrap(decodeJSONDictionary(row.responsesJson)["pain.entries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
    }

    func test_preSleepAffirmativeSubstancesDoNotAcquireMissingDetailsInStorage() throws {
        var answers = DoseTap.PreSleepLogAnswers()
        answers.caffeineSources = [.coffee]
        answers.alcohol = .twoThree
        _ = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        let restored = try XCTUnwrap(storage.fetchMostRecentPreSleepLog()?.answers)
        XCTAssertEqual(restored.caffeineSources, [.coffee])
        XCTAssertEqual(restored.alcohol, .twoThree)
        XCTAssertNil(restored.caffeineLastIntakeAt)
        XCTAssertNil(restored.caffeineLastAmountMg)
        XCTAssertNil(restored.caffeineDailyTotalMg)
        XCTAssertNil(restored.alcoholLastDrinkAt)
        XCTAssertNil(restored.alcoholLastAmountDrinks)
        XCTAssertNil(restored.alcoholDailyTotalDrinks)
        let row = try XCTUnwrap(storage.fetchCheckInSubmissions(checkInType: .preNight).first)
        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["pre.substances.caffeine.any"] as? Bool, true)
        XCTAssertEqual(responses["pre.substances.alcohol.any"] as? Bool, true)
        XCTAssertNil(responses["pre.substances.caffeine.last_time_utc"])
        XCTAssertNil(responses["pre.substances.caffeine.last_amount_mg"])
        XCTAssertNil(responses["pre.substances.alcohol.last_time_utc"])
        XCTAssertNil(responses["pre.substances.alcohol.last_amount_drinks"])
    }

    func test_addPreSleepLog_persistsStressDetails_evenAtLowStressLevels() async throws {
        storage.clearAllData()

        var answers = DoseTap.PreSleepLogAnswers()
        answers.stressLevel = 2
        answers.stressDrivers = [.work, .schedule]
        answers.stressProgression = .better
        answers.stressNotes = "Workload eased after dinner but schedule pressure is still there."

        _ = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        guard let row = storage.fetchCheckInSubmissions(checkInType: .preNight).first else {
            XCTFail("Expected one normalized pre-night submission")
            return
        }

        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["overall.stress"] as? Int, 2)
        XCTAssertEqual(responses["pre.stress.driver"] as? String, PreSleepLogAnswers.StressDriver.work.rawValue)
        XCTAssertEqual(
            responses["pre.stress.drivers"] as? [String],
            [PreSleepLogAnswers.StressDriver.work.rawValue, PreSleepLogAnswers.StressDriver.schedule.rawValue]
        )
        XCTAssertEqual(responses["pre.stress.progression"] as? String, PreSleepLogAnswers.StressProgression.better.rawValue)
        XCTAssertEqual(responses["pre.stress.notes"] as? String, "Workload eased after dinner but schedule pressure is still there.")
    }

    func test_addPreSleepLog_persistsMultiSourceCaffeineDetails_andNormalizesTotals() async throws {
        storage.clearAllData()
        let caffeineTime = Date(timeIntervalSince1970: 1_770_000_000)
        let alcoholTime = caffeineTime.addingTimeInterval(-3600)
        let mealTime = alcoholTime.addingTimeInterval(-5400)
        let screenTime = caffeineTime.addingTimeInterval(-1800)

        var answers = DoseTap.PreSleepLogAnswers()
        answers.caffeineSources = [.coffee, .soda]
        answers.caffeineLastIntakeAt = caffeineTime
        answers.caffeineLastAmountMg = 16
        answers.caffeineDailyTotalMg = 12 // raw legacy values must remain unchanged
        answers.alcohol = .twoThree
        answers.alcoholLastDrinkAt = alcoholTime
        answers.alcoholLastAmountDrinks = 2.5
        answers.alcoholDailyTotalDrinks = 1.5 // intentionally lower; should normalize up
        answers.exercise = .intense
        answers.exerciseType = .strength
        answers.exerciseLastAt = caffeineTime.addingTimeInterval(-5400)
        answers.exerciseDurationMinutes = 55
        answers.napToday = .medium
        answers.napCount = 2
        answers.napTotalMinutes = 70
        answers.napLastEndAt = alcoholTime.addingTimeInterval(-7200)
        answers.lateMeal = .heavyMeal
        answers.lateMealEndedAt = mealTime
        answers.screensInBed = .hourPlus
        answers.screensLastUsedAt = screenTime
        answers.sleepAidSelections = [.fan, .earplugs]
        answers.notes = "Room felt warmer than usual."

        let log = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        let rows = storage.fetchCheckInSubmissions(checkInType: .preNight)

        XCTAssertEqual(rows.count, 1, "Expected one normalized pre-night submission")
        guard let row = rows.first else { return }

        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["pre.substances.caffeine.source"] as? String, PreSleepLogAnswers.Stimulants.multiple.rawValue)
        XCTAssertEqual(responses["pre.substances.stimulants_after_2pm"] as? String, PreSleepLogAnswers.Stimulants.multiple.rawValue)
        XCTAssertEqual(responses["pre.substances.caffeine.sources"] as? [String], [PreSleepLogAnswers.Stimulants.coffee.rawValue, PreSleepLogAnswers.Stimulants.soda.rawValue])
        XCTAssertEqual(responses["pre.substances.caffeine.any"] as? Bool, true)
        XCTAssertEqual(responses["pre.substances.caffeine.legacy.unit"] as? String, "unverified")
        XCTAssertNil(responses["pre.substances.caffeine.last_amount_mg"])
        XCTAssertNil(responses["pre.substances.caffeine.daily_total_mg"])
        XCTAssertNil(responses["pre.substances.caffeine.last_amount_oz"])
        XCTAssertNil(responses["pre.substances.caffeine.daily_total_oz"])
        XCTAssertNotNil(responses["pre.substances.caffeine.last_time_utc"] as? String)

        XCTAssertEqual(responses["pre.substances.alcohol"] as? String, PreSleepLogAnswers.AlcoholLevel.twoThree.rawValue)
        XCTAssertEqual(responses["pre.substances.alcohol.any"] as? Bool, true)
        let alcoholLast = doubleValue(responses["pre.substances.alcohol.last_amount_drinks"])
        let alcoholTotal = doubleValue(responses["pre.substances.alcohol.daily_total_drinks"])
        XCTAssertNotNil(alcoholLast)
        XCTAssertNotNil(alcoholTotal)
        XCTAssertEqual(alcoholLast ?? 0, 2.5, accuracy: 0.001)
        XCTAssertEqual(alcoholTotal ?? 0, 2.5, accuracy: 0.001)
        XCTAssertNotNil(responses["pre.substances.alcohol.last_time_utc"] as? String)
        XCTAssertEqual(responses["pre.day.exercise.any"] as? Bool, true)
        XCTAssertEqual(responses["pre.day.exercise_level"] as? String, PreSleepLogAnswers.ExerciseLevel.intense.rawValue)
        XCTAssertEqual(responses["pre.day.exercise.type"] as? String, PreSleepLogAnswers.ExerciseType.strength.rawValue)
        XCTAssertEqual(responses["pre.day.exercise.duration_minutes"] as? Int, 55)
        XCTAssertNotNil(responses["pre.day.exercise.last_time_utc"] as? String)
        XCTAssertEqual(responses["pre.day.nap.any"] as? Bool, true)
        XCTAssertEqual(responses["pre.day.nap_duration"] as? String, PreSleepLogAnswers.NapDuration.medium.rawValue)
        XCTAssertEqual(responses["pre.day.nap.count"] as? Int, 2)
        XCTAssertEqual(responses["pre.day.nap.total_minutes"] as? Int, 70)
        XCTAssertNotNil(responses["pre.day.nap.last_end_time_utc"] as? String)
        XCTAssertEqual(responses["pre.day.late_meal"] as? String, PreSleepLogAnswers.LateMeal.heavyMeal.rawValue)
        XCTAssertNotNil(responses["pre.day.late_meal.last_time_utc"] as? String)
        XCTAssertEqual(responses["pre.sleep.screens_in_bed"] as? String, PreSleepLogAnswers.ScreensInBed.hourPlus.rawValue)
        XCTAssertNotNil(responses["pre.sleep.screens_in_bed.last_time_utc"] as? String)
        XCTAssertEqual(responses["pre.sleep.aids"] as? String, PreSleepLogAnswers.SleepAid.multiple.rawValue)
        XCTAssertEqual(responses["pre.sleep.aids.any"] as? Bool, true)
        XCTAssertEqual(responses["pre.sleep.aids_list"] as? [String], [PreSleepLogAnswers.SleepAid.earplugs.rawValue, PreSleepLogAnswers.SleepAid.fan.rawValue])
        XCTAssertEqual(responses["notes.anything_else"] as? String, "Room felt warmer than usual.")

        guard let sessionId = log.sessionId else {
            XCTFail("Expected pre-sleep log session id")
            return
        }
        let stored = storage.fetchMostRecentPreSleepLog(sessionId: sessionId)
        XCTAssertEqual(stored?.answers?.stimulants, .multiple)
        XCTAssertEqual(stored?.answers?.caffeineSources ?? [], [.coffee, .soda])
        XCTAssertEqual(stored?.answers?.caffeineDailyTotalMg, 12)
        XCTAssertEqual(stored?.answers?.lateMeal, .heavyMeal)
        XCTAssertEqual(stored?.answers?.screensInBed, .hourPlus)
        XCTAssertEqual(stored?.answers?.sleepAids, .multiple)
        XCTAssertEqual(stored?.answers?.sleepAidSelections ?? [], [.earplugs, .fan])
        XCTAssertEqual(stored?.answers?.notes, "Room felt warmer than usual.")
        XCTAssertEqual(stored?.answers?.alcoholDailyTotalDrinks ?? 0, 2.5, accuracy: 0.001)
        XCTAssertEqual(stored?.answers?.exerciseType, .strength)
        XCTAssertEqual(stored?.answers?.exerciseDurationMinutes, 55)
        XCTAssertEqual(stored?.answers?.napCount, 2)
        XCTAssertEqual(stored?.answers?.napTotalMinutes, 70)
    }

    func test_prescribedAmountsPreserveBlanksAndExactMilligrams() throws {
        let amounts: [(Int?, Int?)] = [(nil, nil), (nil, 2381), (2123, nil), (2123, 2381)]
        for (first, second) in amounts {
            storage.clearAllData()
            let empty = DoseTap.PreSleepLogAnswers()
            var draft = PrescribedAmountsDraft(empty)
            XCTAssertEqual(draft.first, "")
            XCTAssertEqual(draft.second, "")
            draft.first = first.map(String.init) ?? ""
            draft.second = second.map(String.init) ?? ""
            let answers = try XCTUnwrap(draft.applying(to: empty))
            let log = try repo.savePreSleepLog(answers: answers, completionState: "complete")
            let session = try XCTUnwrap(log.sessionId)
            let saved = try XCTUnwrap(storage.fetchMostRecentPreSleepLog(sessionId: session)?.answers)
            XCTAssertEqual(PrescribedAmountsDraft(saved), draft)
            XCTAssertNil(saved.plannedTotalNightlyMg)
            XCTAssertNil(saved.plannedDoseSplitRatio)
            let row = try XCTUnwrap(storage.fetchCheckInSubmissions(checkInType: .preNight).first)
            let responses = decodeJSONDictionary(row.responsesJson)
            XCTAssertEqual(responses["pre.dose_plan.dose1_mg"] as? Int, first)
            XCTAssertEqual(responses["pre.dose_plan.dose2_mg"] as? Int, second)
            for key in ["total_mg", "split_ratio", "split_percentages", "off_label_single_dose"] {
                XCTAssertNil(responses["pre.dose_plan." + key])
            }
        }
    }

    func test_prescribedAmountsRejectInvalidInputAndOnlyReplaceEditedPlan() throws {
        var legacy = DoseTap.PreSleepLogAnswers()
        legacy.plannedTotalNightlyMg = 9000
        legacy.plannedDoseSplitRatio = [0.6, 0.4]
        var draft = PrescribedAmountsDraft(legacy)
        XCTAssertEqual(draft.first, "")
        XCTAssertEqual(draft.second, "")
        XCTAssertEqual(draft.applying(to: legacy)?.plannedDoseSplitRatio, [0.6, 0.4])
        for invalid in ["0", "-1", "2.5", "1,000", "2g", " ", "20001", String(repeating: "9", count: 40)] {
            draft.first = invalid
            XCTAssertNil(draft.applying(to: legacy))
        }
        draft.first = "4501"
        XCTAssertTrue(draft.needsVerification)
        let edited = try XCTUnwrap(draft.applying(to: legacy))
        XCTAssertNil(edited.plannedDoseSplitRatio)
        XCTAssertNil(edited.plannedTotalNightlyMg)
        XCTAssertEqual(edited.plannedDose1Mg, 4501)
        XCTAssertNil(edited.plannedDose2Mg)
        draft.first = ""
        XCTAssertNil(draft.applying(to: edited)?.plannedDose1Mg)
    }

    func test_addPreSleepLog_persistsNightlyDoseTotalAndSplit_andFlagsOffLabelSingleDose() async throws {
        storage.clearAllData()

        var answers = DoseTap.PreSleepLogAnswers()
        answers.plannedTotalNightlyMg = 9000
        answers.plannedDoseSplitRatio = [0.6, 0.4]
        answers.plannedDose1Mg = 5400
        answers.plannedDose2Mg = 3600

        let log = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        let rows = storage.fetchCheckInSubmissions(checkInType: .preNight)

        XCTAssertEqual(rows.count, 1, "Expected one normalized pre-night submission")
        guard let row = rows.first else { return }

        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["pre.dose_plan.any"] as? Bool, true)
        XCTAssertEqual(responses["pre.dose_plan.total_mg"] as? Int, 9000)
        XCTAssertEqual(responses["pre.dose_plan.dose1_mg"] as? Int, 5400)
        XCTAssertEqual(responses["pre.dose_plan.dose2_mg"] as? Int, 3600)
        XCTAssertEqual(responses["pre.dose_plan.split_percentages"] as? [Int], [60, 40])
        XCTAssertEqual(responses["pre.dose_plan.off_label_single_dose"] as? Bool, true)

        guard let sessionId = log.sessionId else {
            XCTFail("Expected pre-sleep log session id")
            return
        }
        let stored = storage.fetchMostRecentPreSleepLog(sessionId: sessionId)
        XCTAssertEqual(stored?.answers?.plannedTotalNightlyMg, 9000)
        XCTAssertEqual(stored?.answers?.plannedDose1Mg, 5400)
        XCTAssertEqual(stored?.answers?.plannedDose2Mg, 3600)
        XCTAssertEqual(stored?.answers?.plannedDosePercentages ?? [], [60, 40])
    }

    func test_addPreSleepLog_preservesLegacyMetadataWithoutInferringAmounts() async throws {
        storage.clearAllData()

        var answers = DoseTap.PreSleepLogAnswers()
        answers.plannedTotalNightlyMg = 10_000
        answers.plannedDoseSplitRatio = [0.55, 0.45]

        let log = try repo.savePreSleepLog(answers: answers, completionState: "complete")
        let rows = storage.fetchCheckInSubmissions(checkInType: .preNight)

        XCTAssertEqual(rows.count, 1, "Expected one normalized pre-night submission")
        guard let row = rows.first else { return }

        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["pre.dose_plan.total_mg"] as? Int, 10_000)
        XCTAssertNil(responses["pre.dose_plan.dose1_mg"])
        XCTAssertNil(responses["pre.dose_plan.dose2_mg"])
        XCTAssertEqual(responses["pre.dose_plan.split_percentages"] as? [Int], [55, 45])
        XCTAssertNil(responses["pre.dose_plan.off_label_single_dose"])

        guard let sessionId = log.sessionId else {
            XCTFail("Expected pre-sleep log session id")
            return
        }
        let stored = storage.fetchMostRecentPreSleepLog(sessionId: sessionId)
        XCTAssertEqual(stored?.answers?.plannedTotalNightlyMg, 10_000)
        XCTAssertNil(stored?.answers?.plannedDose1Mg)
        XCTAssertNil(stored?.answers?.plannedDose2Mg)
        XCTAssertEqual(stored?.answers?.plannedDosePercentages ?? [], [55, 45])
    }

    func test_corePreSleepBridge_mapsLegacyBooleans_toCanonicalSubstanceResponses() throws {
        storage.clearAllData()
        let sessionKey = "2026-02-09"
        let coreAnswers = DoseCore.PreSleepLogAnswers(
            caffeineLast6Hours: true,
            alcoholLast6Hours: true,
            stressLevel: 3
        )

        try storage.savePreSleepLogOrThrow(
            sessionKey: sessionKey,
            answers: coreAnswers,
            completionState: "complete"
        )

        let rows = storage.fetchCheckInSubmissions(sessionDate: sessionKey, checkInType: .preNight)
        XCTAssertEqual(rows.count, 1)
        guard let row = rows.first else { return }
        let responses = decodeJSONDictionary(row.responsesJson)

        XCTAssertEqual(responses["overall.stress"] as? Int, 3)
        XCTAssertEqual(responses["pre.substances.caffeine.any"] as? Bool, true)
        XCTAssertEqual(responses["pre.substances.alcohol.any"] as? Bool, true)
        XCTAssertNil(responses["pre.substances.caffeine.last_amount_mg"])
        XCTAssertNil(responses["pre.substances.caffeine.last_time_utc"])
        XCTAssertNotNil(doubleValue(responses["pre.substances.alcohol.last_amount_drinks"]))
    }
    
    func test_preSleepSubmit_broadcastsChangeSignal() async throws {
        cancellables.removeAll()
        let expectation = XCTestExpectation(description: "pre-sleep broadcast")
        
        repo.sessionDidChange
            .first()
            .sink { _ in
                expectation.fulfill()
            }
            .store(in: &cancellables)
        
        _ = try repo.savePreSleepLog(answers: PreSleepLogAnswers(), completionState: "complete")
        await fulfillment(of: [expectation], timeout: 1.0)
    }
    
    func test_preSleepSessionKey_matchesTonightKey_aroundRollover() {
        let tz = TimeZone(identifier: "America/New_York")!
        let before = makeDate(2025, 12, 25, 17, 30, tz: tz)
        let after = makeDate(2025, 12, 25, 20, 0, tz: tz)
        let localRepo = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { before },
            timeZoneProvider: { tz },
            rolloverHour: 18
        )
        
        let beforeKey = localRepo.preSleepDisplaySessionKey(for: before)
        let afterKey = localRepo.preSleepDisplaySessionKey(for: after)
        
        XCTAssertEqual(beforeKey, "2025-12-25")
        XCTAssertEqual(afterKey, "2025-12-25")
    }

    func test_plannerSessionKey_afterMorningCheckIn_targetsUpcomingNightByDefault() {
        let tz = TimeZone(identifier: "America/New_York")!
        let morning = makeDate(2025, 12, 29, 7, 30, tz: tz)
        let clock = TestClock(now: morning, timeZone: tz)
        let settings = UserSettingsManager.shared
        let previousToggle = settings.plannerUsesUpcomingNightAfterCheckIn
        settings.plannerUsesUpcomingNightAfterCheckIn = true
        defer { settings.plannerUsesUpcomingNightAfterCheckIn = previousToggle }

        let localRepo = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { clock.now },
            timeZoneProvider: { clock.timeZone },
            rolloverHour: 18
        )

        // Prior-night session (Sunday) closes after wake/check-in on Monday morning.
        localRepo.setDose1Time(makeDate(2025, 12, 28, 23, 0, tz: tz))
        localRepo.setWakeFinalTime(makeDate(2025, 12, 29, 7, 0, tz: tz))
        localRepo.completeCheckIn()

        XCTAssertNil(localRepo.activeSessionDate, "Session should be closed after check-in")
        XCTAssertEqual(localRepo.currentSessionKey, "2025-12-28", "Storage session key remains prior night until 6 PM")
        XCTAssertEqual(
            localRepo.plannerSessionKey(for: clock.now),
            "2025-12-29",
            "UI planning key should move to upcoming night after morning check-in"
        )
    }

    func test_plannerSessionKey_canFollowStorageBoundaryWhenToggleOff() {
        let tz = TimeZone(identifier: "America/New_York")!
        let morning = makeDate(2025, 12, 29, 7, 30, tz: tz)
        let clock = TestClock(now: morning, timeZone: tz)
        let settings = UserSettingsManager.shared
        let previousToggle = settings.plannerUsesUpcomingNightAfterCheckIn
        settings.plannerUsesUpcomingNightAfterCheckIn = false
        defer { settings.plannerUsesUpcomingNightAfterCheckIn = previousToggle }

        let localRepo = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { clock.now },
            timeZoneProvider: { clock.timeZone },
            rolloverHour: 18
        )

        XCTAssertNil(localRepo.activeSessionDate)
        XCTAssertEqual(localRepo.currentSessionKey, "2025-12-28")
        XCTAssertEqual(
            localRepo.plannerSessionKey(for: clock.now),
            "2025-12-28",
            "When toggle is off, planner should follow 6 PM storage boundary key"
        )
    }
    
    func test_parseSessionDate_usesProvidedTimezone() {
        let honolulu = TimeZone(identifier: "Pacific/Honolulu")!
        guard let parsed = SessionRepository.parseSessionDate("2025-12-29", in: honolulu) else {
            return XCTFail("Expected session date to parse")
        }
        
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = honolulu
        let components = calendar.dateComponents([.year, .month, .day, .hour], from: parsed)
        
        XCTAssertEqual(components.year, 2025)
        XCTAssertEqual(components.month, 12)
        XCTAssertEqual(components.day, 29)
        XCTAssertEqual(components.hour, 0)
    }

    func test_preSleepLog_upsertSameSession() async throws {
        storage.clearAllData()
        var firstAnswers = DoseTap.PreSleepLogAnswers()
        firstAnswers.stressLevel = 1
        let first = try repo.savePreSleepLog(answers: firstAnswers, completionState: "complete")
        guard let sessionId = first.sessionId else {
            XCTFail("Expected sessionId on first pre-sleep log")
            return
        }
        
        var secondAnswers = DoseTap.PreSleepLogAnswers()
        secondAnswers.stressLevel = 5
        let second = try repo.savePreSleepLog(answers: secondAnswers, completionState: "complete")
        
        XCTAssertEqual(first.id, second.id, "Expected upsert to keep the same pre-sleep log id")
        XCTAssertEqual(storage.fetchPreSleepLogCount(sessionId: sessionId), 1, "Expected only one pre-sleep log row for session")
        let fetched = storage.fetchMostRecentPreSleepLog(sessionId: sessionId)
        XCTAssertEqual(fetched?.answers?.stressLevel, 5, "Expected latest save to update answers")
    }

    func test_preSleepLog_upsert_updatesNormalizedSubmissionWithoutDupes() async throws {
        storage.clearAllData()
        var firstAnswers = DoseTap.PreSleepLogAnswers()
        firstAnswers.stressLevel = 1
        _ = try repo.savePreSleepLog(answers: firstAnswers, completionState: "complete")

        var secondAnswers = DoseTap.PreSleepLogAnswers()
        secondAnswers.stressLevel = 5
        _ = try repo.savePreSleepLog(answers: secondAnswers, completionState: "complete")

        XCTAssertEqual(
            storage.fetchCheckInSubmissionCount(checkInType: .preNight),
            1,
            "Expected pre-night submission upsert instead of duplicate rows"
        )
        guard let submission = storage.fetchCheckInSubmissions(checkInType: .preNight).first else {
            XCTFail("Expected pre-night submission")
            return
        }
        let responses = decodeJSONDictionary(submission.responsesJson)
        XCTAssertEqual(responses["overall.stress"] as? Int, 5)
    }

    func test_saveMorningCheckIn_persistsNormalizedQuestionnaireSubmission() async throws {
        storage.clearAllData()
        let sessionDate = "2026-02-09"
        let checkIn = SQLiteStoredMorningCheckIn(
            id: UUID().uuidString,
            sessionId: "session_\(sessionDate)",
            timestamp: Date(),
            sessionDate: sessionDate,
            sleepQuality: 4,
            feelRested: "Well",
            grogginess: "Mild",
            sleepInertiaDuration: "5-15 minutes",
            dreamRecall: "Normal",
            hasPhysicalSymptoms: true,
            physicalSymptomsJson: #"{"painLocations":["Lower Back"],"painSeverity":7,"painType":"Sharp"}"#,
            hasRespiratorySymptoms: false,
            respiratorySymptomsJson: nil,
            mentalClarity: 6,
            mood: "Good",
            anxietyLevel: "Mild",
            stressLevel: 3,
            stressContextJson: #"{"drivers":["sleep","work"],"progression":"worse","notes":"Stress was worse after fragmented sleep."}"#,
            readinessForDay: 4,
            hadSleepParalysis: false,
            hadHallucinations: false,
            hadAutomaticBehavior: true,
            fellOutOfBed: false,
            hadConfusionOnWaking: false,
            usedSleepTherapy: true,
            sleepTherapyJson: #"{"device":"CPAP","compliance":85,"notes":"mask leak around 4am"}"#,
            hasSleepEnvironment: true,
            sleepEnvironmentJson: #"{"roomTemp":"warm","noiseLevel":"moderate","sleepAids":"white_noise","notes":"hotel HVAC noise"}"#,
            timingContextJson: #"{"nightType":"work_night","wakeType":"alarm_then_snooze","nextDayDemand":"shift_13h","dose2WakeMethod":"alarm","backToSleepDuration":"15_30m","dose2TakenReason":"ate_too_late","dose2ReasonNotes":"Meal ran late after shift.","hasWorkSafetyContext":true,"wakeRequirement":"work","shiftStartAtUTC":"2026-02-10T12:00:00.000Z","shiftEndAtUTC":"2026-02-11T01:00:00.000Z","nextRequiredWakeAtUTC":"2026-02-10T10:15:00.000Z","commuteMinutes":40,"drivingConfidence":2,"daytimeSleepiness":4,"cataplexyBurden":"mild","hasClinicalContext":true,"sleepDisorders":["narcolepsy","obstructive_sleep_apnea"],"sleepDisorderNotes":"OSA treated with CPAP.","coMedicationNotes":"Adderall XR on workdays.","pharmacogenomicFastMetabolizer":true,"pharmacogenomicClinicianReviewed":true,"pharmacogenomicNotes":"Gnome DNA report reviewed with clinician."}"#,
            notes: "Felt better than expected"
        )

        repo.saveMorningCheckIn(checkIn, sessionDateOverride: sessionDate)
        let rows = storage.fetchCheckInSubmissions(sessionDate: sessionDate, checkInType: .morning)

        XCTAssertEqual(rows.count, 1, "Expected one normalized morning submission")
        guard let row = rows.first else { return }
        XCTAssertEqual(row.checkInType, .morning)
        XCTAssertFalse(row.questionnaireVersion.isEmpty)

        let responses = decodeJSONDictionary(row.responsesJson)
        XCTAssertEqual(responses["sleep.quality"] as? Int, 4)
        XCTAssertEqual(responses["overall.stress"] as? Int, 3)
        XCTAssertEqual(responses["overall.anxiety"] as? String, "Mild")
        XCTAssertEqual(
            responses["morning.stress.drivers"] as? [String],
            [PreSleepLogAnswers.StressDriver.sleep.rawValue, PreSleepLogAnswers.StressDriver.work.rawValue]
        )
        XCTAssertEqual(responses["morning.stress.progression"] as? String, PreSleepLogAnswers.StressProgression.worse.rawValue)
        XCTAssertEqual(responses["morning.stress.notes"] as? String, "Stress was worse after fragmented sleep.")
        XCTAssertEqual(responses["pain.any"] as? Bool, true)
        XCTAssertEqual(responses["pain.overall_intensity"] as? Int, 7)
        XCTAssertEqual(responses["narcolepsy.automatic_behavior"] as? Bool, true)
        XCTAssertEqual(responses["sleep_therapy.device"] as? String, "CPAP")
        XCTAssertEqual(responses["sleep_therapy.compliance"] as? Int, 85)
        XCTAssertEqual(responses["sleep_environment.any"] as? Bool, true)
        XCTAssertEqual(responses["sleep_environment.room_temp"] as? String, "warm")
        XCTAssertEqual(responses["sleep_environment.noise_level"] as? String, "moderate")
        XCTAssertEqual(responses["sleep_environment.sleep_aids"] as? String, "white_noise")
        XCTAssertEqual(responses["night.type"] as? String, "work_night")
        XCTAssertEqual(responses["wake.type"] as? String, "alarm_then_snooze")
        XCTAssertEqual(responses["day_demand.type"] as? String, "shift_13h")
        XCTAssertEqual(responses["dose2.wake_method"] as? String, "alarm")
        XCTAssertEqual(responses["dose2.back_to_sleep"] as? String, "15_30m")
        XCTAssertEqual(responses["dose2.taken_reason"] as? String, "ate_too_late")
        XCTAssertEqual(responses["dose2.reason_notes"] as? String, "Meal ran late after shift.")
        XCTAssertEqual(responses["wake.requirement"] as? String, "work")
        XCTAssertEqual(responses["work.shift_start_utc"] as? String, "2026-02-10T12:00:00.000Z")
        XCTAssertEqual(responses["work.shift_end_utc"] as? String, "2026-02-11T01:00:00.000Z")
        XCTAssertEqual(responses["wake.required_at_utc"] as? String, "2026-02-10T10:15:00.000Z")
        XCTAssertEqual(responses["work.commute_minutes"] as? Int, 40)
        XCTAssertEqual(responses["safety.driving_confidence"] as? Int, 2)
        XCTAssertEqual(responses["daytime.sleepiness"] as? Int, 4)
        XCTAssertEqual(responses["daytime.cataplexy_burden"] as? String, "mild")
        XCTAssertEqual(responses["clinical.sleep_disorders"] as? [String], ["narcolepsy", "obstructive_sleep_apnea"])
        XCTAssertEqual(responses["clinical.sleep_disorder_notes"] as? String, "OSA treated with CPAP.")
        XCTAssertEqual(responses["clinical.co_medication_notes"] as? String, "Adderall XR on workdays.")
        XCTAssertEqual(responses["clinical.pharmacogenomic_fast_metabolizer"] as? Bool, true)
        XCTAssertEqual(responses["clinical.pharmacogenomic_clinician_reviewed"] as? Bool, true)
        XCTAssertEqual(responses["clinical.pharmacogenomic_notes"] as? String, "Gnome DNA report reviewed with clinician.")
    }

    func test_updateDose2OutcomeAnnotations_mergesReasonIntoExistingDose2Metadata() async throws {
        storage.clearAllData()
        let sessionDate = "2026-02-11"
        let dose1 = ISO8601DateFormatter().date(from: "2026-02-11T03:00:00Z")!
        let dose2 = ISO8601DateFormatter().date(from: "2026-02-11T06:05:00Z")!

        storage.saveDose1(timestamp: dose1, sessionDateOverride: sessionDate)
        storage.saveDose2(timestamp: dose2, isLate: true, sessionDateOverride: sessionDate)

        repo.updateDose2OutcomeAnnotations(
            sessionDate: sessionDate,
            takenReason: "ate_too_late",
            skipReason: nil,
            reasonNotes: "Late meal pushed the timing back."
        )

        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: nil, sessionDate: sessionDate).first { $0.eventType == "dose2" })
        let metadata = decodeJSONDictionary(event.metadata ?? "{}")

        XCTAssertEqual(metadata["reason"] as? String, "ate_too_late")
        XCTAssertEqual(metadata["reason_notes"] as? String, "Late meal pushed the timing back.")
        XCTAssertEqual(metadata["is_late"] as? Bool, true)
    }

    func test_saveDose2_persistsLiveReasonMetadata() async throws {
        storage.clearAllData()
        let dose1 = ISO8601DateFormatter().date(from: "2026-02-12T03:00:00Z")!
        let dose2 = ISO8601DateFormatter().date(from: "2026-02-12T05:10:00Z")!

        // Exercise the live path from the same checked projection that accepts Dose 2.
        XCTAssertTrue(repo.setDose1Time(dose1).isCommitted)
        let sessionDate = try XCTUnwrap(repo.activeSessionDate)
        let saved = repo.saveDose2(
            timestamp: dose2,
            isEarly: true,
            reason: "fell_asleep",
            reasonNotes: "Woke up late and took it immediately."
        )

        XCTAssertTrue(saved.isCommitted)
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: repo.activeSessionId, sessionDate: sessionDate).first { $0.eventType == "dose2" })
        let metadata = decodeJSONDictionary(event.metadata ?? "{}")

        XCTAssertEqual(metadata["reason"] as? String, "fell_asleep")
        XCTAssertEqual(metadata["reason_notes"] as? String, "Woke up late and took it immediately.")
        XCTAssertEqual(metadata["is_early"] as? Bool, true)
    }

    func test_skipDose2_persistsLiveSkipReasonMetadata() async throws {
        storage.clearAllData()
        let dose1 = ISO8601DateFormatter().date(from: "2026-02-13T03:00:00Z")!

        repo.setDose1Time(dose1)
        repo.skipDose2(
            reason: "side_effect_concern",
            reasonNotes: "Too sedated to safely continue.",
            surface: .deepLink
        )

        let sessionDate = try XCTUnwrap(repo.activeSessionDate)
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: nil, sessionDate: sessionDate).first { $0.eventType == "dose2_skipped" })
        let metadata = decodeJSONDictionary(event.metadata ?? "{}")

        XCTAssertEqual(metadata["reason"] as? String, "side_effect_concern")
        XCTAssertEqual(metadata["reason_notes"] as? String, "Too sedated to safely continue.")
        XCTAssertEqual(metadata["surface"] as? String, RegistrationSurface.deepLink.rawValue)
    }

    func test_deleteMorningCheckIn_removesNormalizedSubmission() async throws {
        storage.clearAllData()
        let sessionDate = "2026-02-10"
        let checkInId = UUID().uuidString
        let checkIn = SQLiteStoredMorningCheckIn(
            id: checkInId,
            sessionId: "session_\(sessionDate)",
            timestamp: Date(),
            sessionDate: sessionDate,
            sleepQuality: 3,
            feelRested: "Moderately",
            grogginess: "Mild",
            sleepInertiaDuration: "5-15 minutes",
            dreamRecall: "None",
            hasPhysicalSymptoms: false,
            physicalSymptomsJson: nil,
            hasRespiratorySymptoms: false,
            respiratorySymptomsJson: nil,
            mentalClarity: 5,
            mood: "Neutral",
            anxietyLevel: "None",
            readinessForDay: 3,
            hadSleepParalysis: false,
            hadHallucinations: false,
            hadAutomaticBehavior: false,
            fellOutOfBed: false,
            hadConfusionOnWaking: false
        )

        repo.saveMorningCheckIn(checkIn, sessionDateOverride: sessionDate)
        XCTAssertEqual(storage.fetchCheckInSubmissionCount(sessionDate: sessionDate, checkInType: .morning), 1)

        storage.deleteMorningCheckIn(id: checkInId)
        XCTAssertEqual(storage.fetchCheckInSubmissionCount(sessionDate: sessionDate, checkInType: .morning), 0)
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, tz: TimeZone) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        comps.timeZone = tz
        return Calendar(identifier: .gregorian).date(from: comps) ?? Date()
    }

    private func executeSQL(_ sql: String, on storage: EventStorage, file: StaticString = #filePath, line: UInt = #line) {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(storage.db, sql, nil, nil, &errorMessage)
        defer {
            if let errorMessage {
                sqlite3_free(errorMessage)
            }
        }
        XCTAssertEqual(result, SQLITE_OK, errorMessage.map { String(cString: $0) } ?? "SQLite error", file: file, line: line)
    }

    private func decodeJSONDictionary(_ json: String) -> [String: Any] {
        guard
            let data = json.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data),
            let dictionary = object as? [String: Any]
        else {
            return [:]
        }
        return dictionary
    }

    private func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? Double {
            return number
        }
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        return nil
    }
}

@MainActor
final class MorningMedicationReadTests: XCTestCase {
    func testMetadataFaultOrPartialScanCannotTurnAnOrderingAnchorIntoAnExactClock() throws {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-10T22:00:00Z"))
        var now = first
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, notificationScheduler: FakeNotificationScheduler(),
                                     clock: { now }, timeZoneProvider: { .gmt })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let key = try XCTUnwrap(repo.activeSessionDate)
        let id = try XCTUnwrap(repo.activeSessionId)
        now = first.addingTimeInterval(5 * 3600)
        let plan = NightDoseEditPlan(dose1: .taken(at: first, approximate: false, amountMg: 3750),
                                     dose2: .takenUnknownTime(amountMg: 3250), reason: "Unknown time")
        XCTAssertTrue(repo.saveNightDoseEditPlan(plan, review: try repo.historySnapshot(sessionDate: key),
                                                 surface: "morning_check_in", source: "morning_reconciliation").isCommitted)
        let original = try repo.historySnapshot(sessionDate: key)
        XCTAssertNotNil(store.loadCurrentSessionState().dose2Time)
        let vm = MorningCheckInViewModel(sessionId: id, sessionDate: key, loadRememberedSettings: false)
        vm.notes = "Independent answer"
        vm.nightType = .workNight
        func assertUnavailable(_ model: MorningCheckInViewModel, line: UInt = #line) {
            XCTAssertTrue(model.doseReviewUnavailable, line: line)
            XCTAssertNil(model.loggedDose1Time, line: line)
            XCTAssertNil(model.loggedDose2Time, line: line)
            XCTAssertNil(model.reconcileDose1AmountMg, line: line)
            XCTAssertNil(model.reconcileDose2AmountMg, line: line)
            XCTAssertFalse(model.loggedDose2Skipped, line: line)
            XCTAssertNil(model.doseOrderReview, line: line)
            XCTAssertNil(model.recordedDoseIntervalText, line: line)
            XCTAssertNil(model.dose2Timing, line: line)
            XCTAssertFalse(model.showsDose2TakenReason, line: line)
            XCTAssertFalse(model.showsDose2SkippedReason, line: line)
            XCTAssertFalse(model.hasUntouchedMissingDose, line: line)
            XCTAssertEqual(model.applyDoseReconciliation(using: repo)?.isCommitted, false, line: line)
        }

        let db = try XCTUnwrap(store.db)
        XCTAssertEqual(sqlite3_set_authorizer(db, { _, action, table, column, _, _ in
            action == SQLITE_READ && table.map { String(cString: $0) } == "dose_events"
                && column.map { String(cString: $0) } == "metadata" ? SQLITE_DENY : SQLITE_OK
        }, nil), SQLITE_OK)
        vm.configureDoseReconciliationState(using: repo)
        XCTAssertNotNil(store.loadCurrentSessionState().dose2Time, "The session clock alone is still readable")
        assertUnavailable(vm)
        sqlite3_set_authorizer(db, nil, nil)
        vm.retryDoseReview(using: repo)
        XCTAssertFalse(vm.doseReviewUnavailable)
        XCTAssertTrue(vm.loggedDose2UnknownTime)
        XCTAssertEqual(vm.reconcileDose1AmountMg, 3750)
        XCTAssertEqual(vm.reconcileDose2AmountMg, 3250)
        XCTAssertNil(vm.recordedDoseIntervalText)
        XCTAssertNil(vm.dose2Timing)
        XCTAssertEqual(vm.notes, "Independent answer")
        XCTAssertEqual(vm.nightType, .workNight)

        // Reading row one succeeds. Computing row two deliberately fails inside
        // sqlite3_step, with no change to main.dose_events.
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TEMP VIEW dose_events AS
            SELECT id, event_type, timestamp, session_date, session_id,
                CASE WHEN event_type = 'dose2' THEN abs(-9223372036854775808) ELSE metadata END AS metadata
            FROM main.dose_events
            """, nil, nil, nil), SQLITE_OK)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT metadata FROM dose_events", -1, &stmt, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ERROR)
        sqlite3_finalize(stmt)
        vm.configureDoseReconciliationState(using: repo)
        assertUnavailable(vm)
        XCTAssertEqual(sqlite3_exec(db, "DROP VIEW temp.dose_events", nil, nil, nil), SQLITE_OK)
        vm.retryDoseReview(using: repo)
        XCTAssertTrue(vm.loggedDose2UnknownTime)
        XCTAssertNil(vm.recordedDoseIntervalText)
        XCTAssertEqual(vm.notes, "Independent answer")
        XCTAssertEqual(try repo.historySnapshot(sessionDate: key).events.map(\.id), original.events.map(\.id))

        let other = MorningCheckInViewModel(sessionId: UUID().uuidString, sessionDate: key, loadRememberedSettings: false)
        other.configureDoseReconciliationState(using: repo)
        assertUnavailable(other)

        let exact = NightDoseEditPlan(dose1: plan.dose1,
            dose2: .taken(at: first.addingTimeInterval(165 * 60), approximate: false, amountMg: 3250),
            reason: "Confirm time")
        XCTAssertTrue(repo.saveNightDoseEditPlan(exact, review: original, surface: "morning_check_in",
                                                 source: "morning_reconciliation").isCommitted)
        vm.reloadAfterDoseEditorSave(result: .attentionRequired(message: AlarmService.finalWakeWarning), using: repo)
        XCTAssertEqual(vm.doseOrderFeedback?.kind, .warning)
        XCTAssertEqual(vm.doseOrderFeedback?.message, AlarmService.finalWakeWarning)
        XCTAssertEqual(vm.doseOrderFeedback?.systemImageName, "exclamationmark.triangle.fill")
        XCTAssertFalse(vm.doseReviewUnavailable)
        XCTAssertFalse(vm.loggedDose2UnknownTime)
        XCTAssertEqual(vm.dose2Timing, .inWindow)
        XCTAssertNotNil(vm.recordedDoseIntervalText)
    }
}
