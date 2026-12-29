import SQLite3
import Combine
import XCTest
@testable import DoseTap
import DoseCore

private final class WatchTestDateProvider: DateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date) { self.current = date }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ date: Date) {
        lock.lock()
        defer { lock.unlock() }
        current = date
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }
}

@MainActor
final class WatchCommandRouterTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var storage: EventStorage!
    private var repository: SessionRepository!
    private var core: DoseTapCore!
    private var dateProvider: WatchTestDateProvider!
    private var coordinator: DoseActionCoordinator!
    private var router: WatchCommandRouter!
    private var isProtectedDataAvailable = true
    private var previousSound = true
    private var previousNotifications = true
    private var previousSchedule: (prep: Int, wake: Int, cutoff: Int)!

    override func setUp() async throws {
        let settings = UserSettingsManager.shared
        previousSound = settings.soundEnabled
        previousNotifications = settings.notificationsEnabled
        previousSchedule = (settings.prepTimeMinutes, settings.wakeTimeMinutes, settings.missedCheckInCutoffHours)
        settings.soundEnabled = false
        settings.notificationsEnabled = false
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        settings.missedCheckInCutoffHours = 4

        let startNow = Date(timeIntervalSince1970: 1_798_063_200) // 2026-12-23 22:00:00 UTC
        dateProvider = WatchTestDateProvider(startNow)
        storage = EventStorage.inMemory()
        repository = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { self.dateProvider.now() },
            timeZoneProvider: { self.utc }
        )
        core = DoseTapCore()
        core.setSessionRepository(repository)
        coordinator = DoseActionCoordinator(
            core: core,
            alarmService: .shared,
            dateProvider: dateProvider,
            sessionRepo: repository
        )
        isProtectedDataAvailable = true
        router = makeRouter(allowMedicationWhilePhoneLocked: true)
    }

    override func tearDown() async throws {
        let settings = UserSettingsManager.shared
        settings.soundEnabled = previousSound
        settings.notificationsEnabled = previousNotifications
        settings.prepTimeMinutes = previousSchedule.prep
        settings.wakeTimeMinutes = previousSchedule.wake
        settings.missedCheckInCutoffHours = previousSchedule.cutoff
    }

    private func makeRouter(allowMedicationWhilePhoneLocked: Bool = true) -> WatchCommandRouter {
        let builder = WatchSnapshotBuilder(
            sessionRepository: repository,
            nowProvider: { self.dateProvider.now() },
            timeZoneProvider: { self.utc }
        )
        return WatchCommandRouter(
            coordinator: coordinator,
            sessionRepository: repository,
            snapshotProvider: { builder.build(publisherId: UUID(), revision: 1) },
            nowProvider: { self.dateProvider.now() },
            protectedDataProvider: { self.isProtectedDataAvailable },
            allowMedicationWhilePhoneLocked: allowMedicationWhilePhoneLocked
        )
    }

    // MARK: - Dose 1

    func testDose1CommitsWithWatchMetadataAndNoAlarmAndRejectsStaleOrExpired() async throws {
        let now = dateProvider.now()
        // Reject expired age (121s) with no write
        let expiredCmd = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now.addingTimeInterval(-121),
            expectation: WatchCommandExpectation(sessionDate: repository.currentSessionKey),
            payload: .dose1(reminder: .interval(minutes: 180))
        )
        let expiredResp = await router.handle(expiredCmd, transport: .live)
        XCTAssertEqual(expiredResp.ack.outcome, .rejected(.expired))
        XCTAssertNil(repository.dose1Time)

        // Reject queued transport for medication with no write
        let queuedCmd = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now,
            expectation: WatchCommandExpectation(sessionDate: repository.currentSessionKey),
            payload: .dose1(reminder: .interval(minutes: 180))
        )
        let queuedResp = await router.handle(queuedCmd, transport: .queued)
        XCTAssertEqual(queuedResp.ack.outcome, .rejected(.liveTransportRequired))
        XCTAssertNil(repository.dose1Time)

        // Phone review in progress escalates to phone
        let phoneReview = try XCTUnwrap(coordinator.prepareDose1Review(surface: .tonightButton))
        let blockedByReview = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now,
            expectation: WatchCommandExpectation(sessionDate: repository.currentSessionKey),
            payload: .dose1(reminder: .interval(minutes: 180))
        )
        let reviewResp = await router.handle(blockedByReview, transport: .live)
        XCTAssertEqual(reviewResp.ack.outcome, .needsPhone(.phoneReviewInProgress))
        coordinator.cancelDose1Review(phoneReview)

        // Valid No-alarm Dose 1 commits with source=watch metadata
        let noAlarmCmd = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now,
            expectation: WatchCommandExpectation(sessionDate: repository.currentSessionKey),
            payload: .dose1(reminder: .noAlarm)
        )
        let okResp = await router.handle(noAlarmCmd, transport: .live)
        XCTAssertTrue(okResp.ack.outcome.isSuccessLike, "Expected committed/attention, got \(okResp.ack.outcome)")
        XCTAssertNotNil(repository.dose1Time)
        let events = repository.fetchDoseEventsForActiveSession()
        let dose1Event = try XCTUnwrap(events.first { $0.eventType == "dose1" })
        let meta = try XCTUnwrap(dose1Event.metadata?.data(using: .utf8))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: meta) as? [String: Any])
        XCTAssertEqual(json["source"] as? String, RegistrationSurface.watch.rawValue)
        XCTAssertEqual(json["dose2_reminder_enabled"] as? Bool, false)

        // Second Dose 1 returns stale(.dose1AlreadyRecorded)
        let secondCmd = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now,
            expectation: WatchCommandExpectation(sessionDate: repository.currentSessionKey),
            payload: .dose1(reminder: .interval(minutes: 165))
        )
        let secondResp = await router.handle(secondCmd, transport: .live)
        XCTAssertEqual(secondResp.ack.outcome, .stale(.dose1AlreadyRecorded))
    }

    // MARK: - Dose 2 Boundaries, Wake Method, Stale & Escalation

    func testDose2BoundariesAndNeverPromotesToExtraDose() async throws {
        let dose1 = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(dose1).isCommitted)
        let sessionId = try XCTUnwrap(repository.activeSessionId)

        // T+149:59 -> earlyDose handoff, no write
        dateProvider.set(dose1.addingTimeInterval(150 * 60 - 1))
        let earlyCmd = WatchCommand(
            kind: .confirmDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1),
            payload: .dose2(wakeMethod: .natural)
        )
        let earlyResp = await router.handle(earlyCmd, transport: .live)
        XCTAssertEqual(earlyResp.ack.outcome, .needsPhone(.earlyDose))
        XCTAssertNil(repository.dose2Time)

        // T+240:00.001 -> expiredWindowResolution handoff, no write
        dateProvider.set(dose1.addingTimeInterval(240 * 60 + 0.001))
        let lateCmd = WatchCommand(
            kind: .confirmDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1),
            payload: .dose2(wakeMethod: .alarm)
        )
        let lateResp = await router.handle(lateCmd, transport: .live)
        XCTAssertEqual(lateResp.ack.outcome, .needsPhone(.expiredWindowResolution))
        XCTAssertNil(repository.dose2Time)

        // Drift in expected dose1Time -> stale(.dose1Changed)
        dateProvider.set(dose1.addingTimeInterval(150 * 60))
        let driftCmd = WatchCommand(
            kind: .confirmDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1.addingTimeInterval(60)),
            payload: .dose2(wakeMethod: .natural)
        )
        let driftResp = await router.handle(driftCmd, transport: .live)
        XCTAssertEqual(driftResp.ack.outcome, .stale(.dose1Changed))
        XCTAssertNil(repository.dose2Time)

        // Exact T+240:00.000 inclusive -> commits Dose 2!
        dateProvider.set(dose1.addingTimeInterval(240 * 60))
        let exact240Cmd = WatchCommand(
            kind: .confirmDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1),
            payload: .dose2(wakeMethod: .natural)
        )
        let okResp = await router.handle(exact240Cmd, transport: .live)
        XCTAssertTrue(okResp.ack.outcome.isSuccessLike, "Expected committed at exact 240:00, got \(okResp.ack.outcome)")
        XCTAssertEqual(repository.dose2Time, dose1.addingTimeInterval(240 * 60))

        // Repeat Dose 2 with new commandId returns stale(.dose2AlreadyRecorded) and NEVER writes extra_dose
        let repeatCmd = WatchCommand(
            kind: .confirmDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1),
            payload: .dose2(wakeMethod: .alarm)
        )
        let repeatResp = await router.handle(repeatCmd, transport: .live)
        XCTAssertEqual(repeatResp.ack.outcome, .stale(.dose2AlreadyRecorded))
        let events = repository.fetchDoseEventsForActiveSession()
        XCTAssertFalse(events.contains { $0.eventType == "extra_dose" })
    }

    // MARK: - Snooze & Skip

    func testSkipRechecksConfirmationAndExpiryAtDispatch() async throws {
        let first = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(first).isCommitted)
        let session = try XCTUnwrap(repository.activeSessionId)
        dateProvider.advance(by: 165 * 60)
        for confirmed in [false, true] {
            let command = WatchCommand(kind: .skipDose2,
                issuedAt: confirmed ? first : dateProvider.now(),
                expectation: .init(sessionId: session, dose1Time: first),
                payload: .skipDose2(userConfirmed: confirmed))
            guard case .blocked = await coordinator.skipDose2FromWatch(command) else {
                return XCTFail("An expired or unconfirmed skip must not commit")
            }
            XCTAssertFalse(repository.dose2Skipped)
        }
    }

    func testSnoozeNearCloseAndCountMismatchAndSkipRules() async throws {
        let dose1 = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(dose1).isCommitted)
        let sessionId = try XCTUnwrap(repository.activeSessionId)

        // Skip unconfirmed rejected
        dateProvider.set(dose1.addingTimeInterval(160 * 60))
        let unconfirmedSkip = WatchCommand(
            kind: .skipDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1),
            payload: .skipDose2(userConfirmed: false)
        )
        let unconfirmedResp = await router.handle(unconfirmedSkip, transport: .live)
        XCTAssertEqual(unconfirmedResp.ack.outcome, .rejected(.confirmationMissing))

        // Skip in beforeWindow blocked
        dateProvider.set(dose1.addingTimeInterval(120 * 60))
        let earlySkip = WatchCommand(
            kind: .skipDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1),
            payload: .skipDose2(userConfirmed: true)
        )
        let earlySkipResp = await router.handle(earlySkip, transport: .live)
        XCTAssertEqual(earlySkipResp.ack.outcome, .blocked(.skipBeforeWindow))

        // Snooze count mismatch -> stale
        dateProvider.set(dose1.addingTimeInterval(160 * 60))
        let mismatchSnooze = WatchCommand(
            kind: .snooze,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1, snoozeCount: 1),
            payload: .snooze
        )
        let mismatchResp = await router.handle(mismatchSnooze, transport: .live)
        XCTAssertEqual(mismatchResp.ack.outcome, .stale(.snoozeCountChanged))

        // Snooze in nearClose -> blocked(.snoozeNearClose)
        dateProvider.set(dose1.addingTimeInterval(230 * 60))
        let nearCloseSnooze = WatchCommand(
            kind: .snooze,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1, snoozeCount: 0),
            payload: .snooze
        )
        let nearCloseResp = await router.handle(nearCloseSnooze, transport: .live)
        XCTAssertEqual(nearCloseResp.ack.outcome, .blocked(.snoozeNearClose))

        // Skip in closed phase commits with watch surface
        dateProvider.set(dose1.addingTimeInterval(250 * 60))
        let closedSkip = WatchCommand(
            kind: .skipDose2,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId, dose1Time: dose1),
            payload: .skipDose2(userConfirmed: true)
        )
        let closedSkipResp = await router.handle(closedSkip, transport: .live)
        XCTAssertTrue(closedSkipResp.ack.outcome.isSuccessLike)
        XCTAssertTrue(repository.dose2Skipped)
    }

    // MARK: - Bathroom Offline, Idempotency, Undo Both Orders & Edit Protection

    func testBathroomLateDeliveryIdempotencyUndoAndEditProtection() async throws {
        let dose1 = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(dose1).isCommitted)
        let sessionId = try XCTUnwrap(repository.activeSessionId)

        // Bathroom tapped at T+60m, delivered 30m later at T+90m
        let occurred = dose1.addingTimeInterval(60 * 60)
        dateProvider.set(dose1.addingTimeInterval(90 * 60))
        let bathId = UUID()
        let bathCmd = WatchCommand(
            commandId: bathId,
            kind: .logSleepEvent,
            issuedAt: occurred,
            occurredAt: occurred,
            expectation: WatchCommandExpectation(sessionId: sessionId, sessionDate: repository.activeSessionDate),
            payload: .sleepEvent(.bathroom)
        )

        let first = await router.handle(bathCmd, transport: .live)
        XCTAssertEqual(first.ack.outcome, .committed)
        XCTAssertFalse(first.ack.isReplay)

        // User edits event time on iPhone; queued duplicate must replay WITHOUT overwriting the edit!
        let editedTime = occurred.addingTimeInterval(120)
        repository.updateEventTime(eventId: bathId.uuidString, newTime: editedTime)

        let duplicate = await router.handle(bathCmd, transport: .queued)
        XCTAssertEqual(duplicate.ack.outcome, .committed)
        XCTAssertTrue(duplicate.ack.isReplay)
        let stored = repository.fetchTonightSleepEvents().filter { $0.id == bathId.uuidString }
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.timestamp, editedTime)

        // Undo arriving BEFORE delayed bathroom leaves tombstone and cancels late delivery
        let undoneTargetId = UUID()
        let undoFirst = WatchCommand(
            kind: .undoSleepEvent,
            issuedAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: sessionId),
            payload: .undoSleepEvent(targetCommandId: undoneTargetId)
        )
        let undoResp = await router.handle(undoFirst, transport: .live)
        XCTAssertEqual(undoResp.ack.outcome, .committed)

        let delayedBath = WatchCommand(
            commandId: undoneTargetId,
            kind: .logSleepEvent,
            issuedAt: dateProvider.now().addingTimeInterval(-10),
            occurredAt: dateProvider.now().addingTimeInterval(-10),
            expectation: WatchCommandExpectation(sessionId: sessionId),
            payload: .sleepEvent(.bathroom)
        )
        let delayedResp = await router.handle(delayedBath, transport: .queued)
        XCTAssertEqual(delayedResp.ack.outcome, .blocked(.cancelledByUndo))
        XCTAssertTrue(delayedResp.ack.isReplay)
        XCTAssertFalse(storage.sleepEventExists(id: undoneTargetId.uuidString))

        // Undo AFTER delivery within 600s deletes the event
        let bath2Id = UUID()
        let bath2Time = dateProvider.now()
        let bath2Cmd = WatchCommand(
            commandId: bath2Id,
            kind: .logSleepEvent,
            issuedAt: bath2Time,
            occurredAt: bath2Time,
            expectation: WatchCommandExpectation(sessionId: sessionId),
            payload: .sleepEvent(.bathroom)
        )
        let b2Resp = await router.handle(bath2Cmd, transport: .live)
        XCTAssertEqual(b2Resp.ack.outcome, .committed)
        XCTAssertTrue(storage.sleepEventExists(id: bath2Id.uuidString))

        let undo2 = WatchCommand(
            kind: .undoSleepEvent,
            issuedAt: bath2Time.addingTimeInterval(4),
            expectation: WatchCommandExpectation(sessionId: sessionId),
            payload: .undoSleepEvent(targetCommandId: bath2Id)
        )
        let undo2Resp = await router.handle(undo2, transport: .live)
        XCTAssertEqual(undo2Resp.ack.outcome, .committed)
        XCTAssertFalse(storage.sleepEventExists(id: bath2Id.uuidString))

        // Undo past 600s is blocked(.undoWindowExpired)
        let lateUndo = WatchCommand(
            kind: .undoSleepEvent,
            issuedAt: occurred.addingTimeInterval(601),
            expectation: WatchCommandExpectation(sessionId: sessionId),
            payload: .undoSleepEvent(targetCommandId: bathId)
        )
        let lateUndoResp = await router.handle(lateUndo, transport: .live)
        XCTAssertEqual(lateUndoResp.ack.outcome, .blocked(.undoWindowExpired))
    }

    private func watchUndoPair() -> (WatchCommand, WatchCommand) {
        let now = dateProvider.now()
        let expectation = WatchCommandExpectation(sessionId: repository.activeSessionId)
        let log = WatchCommand(kind: .logSleepEvent, issuedAt: now, occurredAt: now,
            expectation: expectation, payload: .sleepEvent(.bathroom))
        let undo = WatchCommand(kind: .undoSleepEvent, issuedAt: now.addingTimeInterval(1),
            expectation: expectation, payload: .undoSleepEvent(targetCommandId: log.commandId))
        return (log, undo)
    }

    func testWatchUndoRollsBackDeleteAndCancellationWithFinalReceiptAndRetries() async throws {
        XCTAssertTrue(repository.setDose1Time(dateProvider.now()).isCommitted)
        for afterDelivery in [true, false] {
            for fault in ["mutation", "ignore", "final", "rewrite", "readEvent", "readReceipt", "commit"] {
                let (log, undo) = watchUndoPair()
                let id = log.commandId.uuidString
                if afterDelivery {
                    let first = await router.handle(log, transport: .queued)
                    XCTAssertEqual(first.ack.outcome, .committed)
                }
                let original = repository.watchReceipt(for: log.commandId)
                var changes = 0
                let observer = repository.sessionDidChange.sink { changes += 1 }
                defer { observer.cancel() }
                let sql: String
                switch fault {
                case "mutation", "ignore":
                    let target = afterDelivery ? "DELETE ON sleep_events WHEN OLD.id = '\(id)'"
                        : "INSERT ON watch_command_receipts WHEN NEW.command_id = '\(id)'"
                    let error = fault == "ignore" ? "IGNORE" : "ABORT, 'target'"
                    sql = "CREATE TEMP TRIGGER undo_fault BEFORE \(target) BEGIN SELECT RAISE(\(error)); END"
                case "final":
                    sql = """
                        CREATE TEMP TRIGGER undo_fault BEFORE UPDATE ON watch_command_receipts
                        WHEN NEW.command_id = '\(undo.commandId.uuidString)' AND NEW.status = 'final'
                        BEGIN SELECT RAISE(ABORT, 'receipt'); END
                        """
                case "rewrite":
                    sql = """
                        CREATE TEMP TRIGGER undo_fault AFTER UPDATE ON watch_command_receipts
                        WHEN NEW.command_id = '\(undo.commandId.uuidString)' AND NEW.ack_json != '{}'
                        BEGIN UPDATE watch_command_receipts SET ack_json = '{}' WHERE command_id = NEW.command_id; END
                        """
                case "readEvent":
                    XCTAssertEqual(sqlite3_set_authorizer(storage.db, { _, action, table, _, _, _ in
                        action == SQLITE_READ && table.map { String(cString: $0) } == "sleep_events" ? SQLITE_DENY : SQLITE_OK
                    }, nil), SQLITE_OK)
                    sql = ""
                case "readReceipt":
                    XCTAssertEqual(sqlite3_set_authorizer(storage.db, { _, action, table, _, _, _ in
                        action == SQLITE_READ && table.map { String(cString: $0) } == "watch_command_receipts" ? SQLITE_DENY : SQLITE_OK
                    }, nil), SQLITE_OK)
                    sql = ""
                default:
                    sqlite3_commit_hook(storage.db, { _ in 1 }, nil)
                    sql = ""
                }
                if !sql.isEmpty { XCTAssertEqual(sqlite3_exec(storage.db, sql, nil, nil, nil), SQLITE_OK) }
                let failed = await router.handle(undo, transport: .queued)
                sqlite3_commit_hook(storage.db, nil, nil)
                sqlite3_set_authorizer(storage.db, nil, nil)
                XCTAssertEqual(sqlite3_exec(storage.db, "DROP TRIGGER IF EXISTS undo_fault", nil, nil, nil), SQLITE_OK)
                XCTAssertEqual(failed.ack.outcome, .retryLater(.phoneStorageUnavailable), fault)
                XCTAssertNil(repository.watchReceipt(for: undo.commandId), fault)
                XCTAssertEqual(repository.watchReceipt(for: log.commandId), original, fault)
                XCTAssertEqual(storage.sleepEventExists(id: id), afterDelivery, fault)
                XCTAssertFalse(storage.fetchCloudKitTombstones().contains { $0.recordName == id })
                XCTAssertEqual(changes, 0, fault)
                let retried = await router.handle(undo, transport: .live)
                XCTAssertEqual(retried.ack.outcome, .committed, fault)
                XCTAssertEqual(repository.watchReceipt(for: undo.commandId)?.decodedAck, retried.ack)
                XCTAssertEqual(retried.ack.committedEventId, id)
                XCTAssertEqual(storage.fetchCloudKitTombstones().contains { $0.recordName == id }, afterDelivery)
                let duplicate = await router.handle(undo, transport: .queued)
                XCTAssertEqual(duplicate.ack, retried.ack.asReplay())
                let delayed = await router.handle(log, transport: .queued)
                XCTAssertTrue(delayed.ack.isReplay)
                if !afterDelivery { XCTAssertEqual(delayed.ack.outcome, .blocked(.cancelledByUndo)) }
                XCTAssertFalse(storage.sleepEventExists(id: id))
                XCTAssertEqual(changes, afterDelivery ? 1 : 0)
            }
        }
    }

    func testWatchUndoPendingLogWithAndWithoutEventAndInterruptedUndo() async throws {
        let now = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        for hasEvent in [true, false] {
            let (log, undo) = watchUndoPair()
            XCTAssertTrue(repository.beginWatchReceipt(log, transport: .queued, receivedAt: now))
            if hasEvent {
                guard case .committed = repository.recordWatchSleepEvent(commandId: log.commandId, kind: .bathroom,
                    occurredAt: now, expectedSessionId: repository.activeSessionId, now: now) else { return XCTFail() }
            }
            XCTAssertTrue(repository.beginWatchReceipt(undo, transport: .live, receivedAt: now))
            let cancelled = await router.handle(undo, transport: .queued)
            XCTAssertEqual(cancelled.ack.outcome, .committed)
            XCTAssertEqual(repository.watchReceipt(for: undo.commandId)?.decodedAck, cancelled.ack)
            XCTAssertEqual(repository.watchReceipt(for: log.commandId)?.decodedAck?.outcome, .blocked(.cancelledByUndo))
            repository.recoverInFlightWatchReceipts(now: now)
            let delayed = await makeRouter().handle(log, transport: .live)
            XCTAssertEqual(delayed.ack.outcome, .blocked(.cancelledByUndo))
            XCTAssertFalse(storage.sleepEventExists(id: log.commandId.uuidString))
        }
    }

    func testWatchUndoRejectsFailedTargetEditedEventAndReboundCommand() async throws {
        let now = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        let (log, undo) = watchUndoPair()
        XCTAssertTrue(repository.beginWatchReceipt(log, transport: .queued, receivedAt: now))
        let failure = WatchCommandAck(commandId: log.commandId, kind: .logSleepEvent, outcome: .failed(.persistence),
                                      message: "Failed", decidedAt: now)
        XCTAssertTrue(repository.finalizeWatchReceipt(commandId: log.commandId, ack: failure))
        let refused = await router.handle(undo, transport: .live)
        XCTAssertEqual(refused.ack.outcome, .blocked(.undoTargetMissing))
        XCTAssertEqual(repository.watchReceipt(for: log.commandId)?.decodedAck, failure)
        let (other, otherUndo) = watchUndoPair()
        let saved = await router.handle(other, transport: .live)
        XCTAssertEqual(saved.ack.outcome, .committed)
        repository.updateEventTime(eventId: other.commandId.uuidString, newTime: now.addingTimeInterval(-10))
        let edited = await router.handle(otherUndo, transport: .queued)
        XCTAssertFalse(edited.ack.outcome.isSuccessLike)
        XCTAssertTrue(storage.sleepEventExists(id: other.commandId.uuidString))
        let (_, early) = watchUndoPair()
        let accepted = await router.handle(early, transport: .queued)
        XCTAssertEqual(accepted.ack.outcome, .committed)
        let conflicting = WatchCommand(commandId: early.commandId, kind: .undoSleepEvent,
            issuedAt: early.issuedAt, expectation: early.expectation, payload: otherUndo.payload)
        let rebound = await router.handle(conflicting, transport: .live)
        XCTAssertFalse(rebound.ack.outcome.isSuccessLike)
        XCTAssertEqual(repository.watchReceipt(for: early.commandId)?.decodedAck, accepted.ack)
    }

    func testWatchUndoAfterFailedLogFinalizationSurvivesReopen() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = dateProvider.now()
        func openRouter() -> (EventStorage, WatchCommandRouter) {
            let store = EventStorage(dbPath: url.path)
            let repo = SessionRepository(storage: store, notificationScheduler: FakeNotificationScheduler(),
                clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
            let core = DoseTapCore()
            core.setSessionRepository(repo)
            let coordinator = DoseActionCoordinator(core: core, alarmService: .shared, dateProvider: dateProvider, sessionRepo: repo)
            repo.recoverInFlightWatchReceipts(now: now)
            return (store, WatchCommandRouter(coordinator: coordinator, sessionRepository: repo,
                snapshotProvider: { nil }, nowProvider: { now }))
        }
        let (log, undo) = watchUndoPair()
        do {
            let (db, first) = openRouter()
            XCTAssertEqual(sqlite3_exec(db.db, """
                CREATE TEMP TRIGGER reject_log BEFORE UPDATE ON watch_command_receipts
                WHEN NEW.command_id = '\(log.commandId.uuidString)' BEGIN SELECT RAISE(ABORT, 'receipt'); END
                """, nil, nil, nil), SQLITE_OK)
            let interrupted = await first.handle(log, transport: .queued)
            XCTAssertEqual(interrupted.ack.outcome, .retryLater(.phoneStorageUnavailable))
            XCTAssertEqual(db.fetchWatchReceipt(commandId: log.commandId)?.status, .inFlight)
            XCTAssertTrue(db.sleepEventExists(id: log.commandId.uuidString))
            let failed = await first.handle(undo, transport: .queued)
            XCTAssertEqual(failed.ack.outcome, .retryLater(.phoneStorageUnavailable))
            XCTAssertNil(db.fetchWatchReceipt(commandId: undo.commandId))
            XCTAssertTrue(db.sleepEventExists(id: log.commandId.uuidString))
        }
        do {
            let (db, next) = openRouter()
            let result = await next.handle(undo, transport: .live)
            XCTAssertEqual(result.ack.outcome, .committed)
            XCTAssertFalse(db.sleepEventExists(id: log.commandId.uuidString))
        }
        let (db, restarted) = openRouter()
        let replay = await restarted.handle(undo, transport: .queued)
        XCTAssertTrue(replay.ack.isReplay)
        XCTAssertEqual(replay.ack.outcome, .committed)
        let delayed = await restarted.handle(log, transport: .queued)
        XCTAssertTrue(delayed.ack.isReplay)
        XCTAssertFalse(db.sleepEventExists(id: log.commandId.uuidString))
    }

    func testWatchUndoWithholdsUnverifiedLegacySuccessFromReplayAndSnapshot() async throws {
        let now = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        let (log, undo) = watchUndoPair()
        let saved = await router.handle(log, transport: .queued)
        XCTAssertEqual(saved.ack.outcome, .committed)
        XCTAssertTrue(repository.beginWatchReceipt(undo, transport: .queued, receivedAt: now))
        let falseSuccess = WatchCommandAck(commandId: undo.commandId, kind: .undoSleepEvent, outcome: .committed,
            message: "Event removed.", committedEventId: log.commandId.uuidString, decidedAt: now)
        XCTAssertTrue(repository.finalizeWatchReceipt(commandId: undo.commandId, ack: falseSuccess,
            eventId: log.commandId.uuidString, updatedAt: now))
        let replay = await router.handle(undo, transport: .live)
        XCTAssertFalse(replay.ack.outcome.isSuccessLike)
        XCTAssertTrue(storage.sleepEventExists(id: log.commandId.uuidString))
        XCTAssertFalse(repository.recentWatchAcks().contains { $0.commandId == undo.commandId })
    }

    func testWatchUndoPendingRecoveryReadFailureAndReceiptConflict() async throws {
        let now = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(now).isCommitted)
        let (log, undo) = watchUndoPair()
        XCTAssertTrue(repository.beginWatchReceipt(log, transport: .queued, receivedAt: now))
        XCTAssertEqual(sqlite3_set_authorizer(storage.db, { _, action, table, _, _, _ in
            action == SQLITE_READ && table.map { String(cString: $0) } == "sleep_events" ? SQLITE_DENY : SQLITE_OK
        }, nil), SQLITE_OK)
        repository.recoverInFlightWatchReceipts(now: now)
        sqlite3_set_authorizer(storage.db, nil, nil)
        XCTAssertEqual(repository.watchReceipt(for: log.commandId)?.status, .inFlight)
        // On launch a verified missing event frees the ID for redelivery.
        repository.recoverInFlightWatchReceipts(now: now)
        XCTAssertNil(repository.watchReceipt(for: log.commandId))
        XCTAssertEqual(sqlite3_exec(storage.db, """
            CREATE TEMP TRIGGER conflict BEFORE INSERT ON watch_command_receipts
            WHEN NEW.command_id = '\(log.commandId.uuidString)' AND NEW.status = 'final'
            BEGIN
              INSERT INTO watch_command_receipts(command_id, kind, transport, issued_at_utc, received_at_utc, status, updated_at_utc)
              VALUES(NEW.command_id, NEW.kind, NEW.transport, NEW.issued_at_utc, NEW.received_at_utc, 'in_flight', NEW.updated_at_utc);
            END
            """, nil, nil, nil), SQLITE_OK)
        let failed = await router.handle(undo, transport: .live)
        XCTAssertEqual(failed.ack.outcome, .retryLater(.phoneStorageUnavailable))
        XCTAssertNil(repository.watchReceipt(for: log.commandId))
        XCTAssertNil(repository.watchReceipt(for: undo.commandId))
        XCTAssertEqual(sqlite3_exec(storage.db, "DROP TRIGGER conflict", nil, nil, nil), SQLITE_OK)
        let retried = await router.handle(undo, transport: .queued)
        XCTAssertEqual(retried.ack.outcome, .committed)
        XCTAssertEqual(repository.watchReceipt(for: log.commandId)?.decodedAck?.outcome, .blocked(.cancelledByUndo))
    }

    // MARK: - Locked Phone & Restart Recovery

    func testLockedPhonePolicyFlagAndInFlightRestartRecovery() async throws {
        let now = dateProvider.now()
        isProtectedDataAvailable = false

        // Flag false + locked: medication blocked(.phoneLocked), bathroom still commits!
        let lockedRouter = makeRouter(allowMedicationWhilePhoneLocked: false)
        let dose1Cmd = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now,
            expectation: WatchCommandExpectation(sessionDate: repository.currentSessionKey),
            payload: .dose1(reminder: .noAlarm)
        )
        let medLockedResp = await lockedRouter.handle(dose1Cmd, transport: .live)
        XCTAssertEqual(medLockedResp.ack.outcome, .blocked(.phoneLocked))
        XCTAssertNil(repository.dose1Time)

        let bathCmd = WatchCommand(
            kind: .logSleepEvent,
            issuedAt: now,
            occurredAt: now,
            expectation: WatchCommandExpectation(sessionDate: repository.currentSessionKey),
            payload: .sleepEvent(.bathroom)
        )
        let bathLockedResp = await lockedRouter.handle(bathCmd, transport: .queued)
        XCTAssertEqual(bathLockedResp.ack.outcome, .committed)

        // Flag true + locked: medication commits
        let allowLockedRouter = makeRouter(allowMedicationWhilePhoneLocked: true)
        let dose1Allowed = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now,
            expectation: WatchCommandExpectation(sessionId: repository.activeSessionId, sessionDate: repository.currentSessionKey),
            payload: .dose1(reminder: .noAlarm)
        )
        let medAllowedResp = await allowLockedRouter.handle(dose1Allowed, transport: .live)
        XCTAssertTrue(medAllowedResp.ack.outcome.isSuccessLike)

        // Restart recovery of interrupted in_flight rows
        let interruptedDoseId = UUID()
        let interruptedDose = WatchCommand(
            commandId: interruptedDoseId,
            kind: .confirmDose2,
            issuedAt: now,
            expectation: WatchCommandExpectation(),
            payload: .dose2(wakeMethod: .unknown)
        )
        XCTAssertTrue(repository.beginWatchReceipt(interruptedDose, transport: .live, receivedAt: now))

        let interruptedMissingBathId = UUID()
        let interruptedMissingBath = WatchCommand(
            commandId: interruptedMissingBathId,
            kind: .logSleepEvent,
            issuedAt: now,
            occurredAt: now,
            expectation: WatchCommandExpectation(),
            payload: .sleepEvent(.bathroom)
        )
        XCTAssertTrue(repository.beginWatchReceipt(interruptedMissingBath, transport: .queued, receivedAt: now))

        repository.recoverInFlightWatchReceipts(now: now.addingTimeInterval(5))

        let recoveredDose = try XCTUnwrap(repository.watchReceipt(for: interruptedDoseId))
        XCTAssertEqual(recoveredDose.status, .final)
        XCTAssertEqual(recoveredDose.decodedAck?.outcome, .stale(.interruptedReviewOnPhone))
        XCTAssertNil(repository.watchReceipt(for: interruptedMissingBathId), "Missing sleep event row should be removed so redelivery processes it")
    }

    func testClosedAndDeletedSessionBathroomRoutingAndReopenPersistence() async throws {
        // Test ledger survival across SQLite reopen using a temporary file-backed EventStorage
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-router-reopen-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let now = dateProvider.now()
        let fileStorage1 = EventStorage(dbPath: tempURL.path)
        let repo1 = SessionRepository(
            storage: fileStorage1,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { self.dateProvider.now() },
            timeZoneProvider: { self.utc }
        )
        let core1 = DoseTapCore()
        core1.setSessionRepository(repo1)
        let coord1 = DoseActionCoordinator(core: core1, alarmService: .shared, dateProvider: dateProvider, sessionRepo: repo1)
        let router1 = WatchCommandRouter(
            coordinator: coord1,
            sessionRepository: repo1,
            snapshotProvider: { nil },
            nowProvider: { self.dateProvider.now() }
        )

        XCTAssertTrue(repo1.setDose1Time(now).isCommitted)
        let closedSessionId = try XCTUnwrap(repo1.activeSessionId)

        // Log bathroom #1 and verify receipt survives reopen
        let bath1Id = UUID()
        let bath1Cmd = WatchCommand(
            commandId: bath1Id,
            kind: .logSleepEvent,
            issuedAt: now.addingTimeInterval(300),
            occurredAt: now.addingTimeInterval(300),
            expectation: WatchCommandExpectation(sessionId: closedSessionId),
            payload: .sleepEvent(.bathroom)
        )
        let r1 = await router1.handle(bath1Cmd, transport: .queued)
        XCTAssertEqual(r1.ack.outcome, .committed)

        // Advance 7h to morning, then close the session via morning check-in
        dateProvider.advance(by: 7 * 3600)
        repo1.completeCheckIn()
        dateProvider.advance(by: 1800) // Delayed delivery 30m after check-in

        // Late bathroom captured during the closed session (T+30m) attaches cleanly to the closed session!
        let lateBathId = UUID()
        let lateBathCmd = WatchCommand(
            commandId: lateBathId,
            kind: .logSleepEvent,
            issuedAt: now.addingTimeInterval(1800),
            occurredAt: now.addingTimeInterval(1800),
            expectation: WatchCommandExpectation(sessionId: closedSessionId),
            payload: .sleepEvent(.bathroom)
        )
        let lateResp = await router1.handle(lateBathCmd, transport: .queued)
        XCTAssertEqual(lateResp.ack.outcome, .committed)
        XCTAssertEqual(lateResp.ack.committedSessionId, closedSessionId)

        // An occurrence more than 5 minutes after session end rejects with outsideSessionBounds
        let outsideBathCmd = WatchCommand(
            kind: .logSleepEvent,
            issuedAt: now.addingTimeInterval(7 * 3600 + 301),
            occurredAt: now.addingTimeInterval(7 * 3600 + 301),
            expectation: WatchCommandExpectation(sessionId: closedSessionId),
            payload: .sleepEvent(.bathroom)
        )
        let outsideResp = await router1.handle(outsideBathCmd, transport: .queued)
        XCTAssertEqual(outsideResp.ack.outcome, .blocked(.outsideSessionBounds))

        // Deleted / unknown session rejects cleanly with sessionNotFound
        let deletedSessionCmd = WatchCommand(
            kind: .logSleepEvent,
            issuedAt: dateProvider.now(),
            occurredAt: dateProvider.now(),
            expectation: WatchCommandExpectation(sessionId: "deleted-session-id"),
            payload: .sleepEvent(.bathroom)
        )
        let deletedResp = await router1.handle(deletedSessionCmd, transport: .queued)
        XCTAssertEqual(deletedResp.ack.outcome, .blocked(.sessionNotFound))

        // Reopen storage and verify receipt ledger replays bath1Id without duplicate write
        let fileStorage2 = EventStorage(dbPath: tempURL.path)
        let repo2 = SessionRepository(
            storage: fileStorage2,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { self.dateProvider.now() },
            timeZoneProvider: { self.utc }
        )
        let core2 = DoseTapCore()
        core2.setSessionRepository(repo2)
        let coord2 = DoseActionCoordinator(core: core2, alarmService: .shared, dateProvider: dateProvider, sessionRepo: repo2)
        let router2 = WatchCommandRouter(
            coordinator: coord2,
            sessionRepository: repo2,
            snapshotProvider: { nil },
            nowProvider: { self.dateProvider.now() }
        )
        let replayAfterReopen = await router2.handle(bath1Cmd, transport: .queued)
        XCTAssertEqual(replayAfterReopen.ack.outcome, .committed)
        XCTAssertTrue(replayAfterReopen.ack.isReplay)

        // Clear All Data cleans watch_command_receipts without unsupportedSchema error
        XCTAssertTrue(repo2.clearAllData())
        XCTAssertNil(repo2.watchReceipt(for: bath1Id))
    }

    func testFrozenWatchDose2AndSkipCannotFollowDose1Correction() async throws {
        let first = dateProvider.now()
        XCTAssertTrue(repository.setDose1Time(first).isCommitted)
        dateProvider.advance(by: 170 * 60)
        let now = dateProvider.now()
        let builder = WatchSnapshotBuilder(sessionRepository: repository, nowProvider: { now }, timeZoneProvider: { self.utc })
        let a = builder.build(publisherId: UUID(), revision: 1)
        let shown = WatchNightPresentation.make(snapshot: a, now: now, link: .init(isReachable: true),
                                                watchTimeZone: utc, queue: .init(), localLastBathroom: nil)
        let actions: [WatchMedicationReview.Action] = [.dose2, .skip(isClosed: false)]
        let reviews = try actions.map { action in
            try XCTUnwrap(WatchMedicationReview(action: action, snapshot: a, presentation: shown, isForeground: true))
        }
        XCTAssertTrue(repository.updateDose1Time(newTime: first.addingTimeInterval(600), sessionDate: a.phoneSessionKey).isCommitted)
        repository.reload()
        let b = builder.build(publisherId: a.publisherId, revision: 2)
        XCTAssertEqual(b.dose1Time, first.addingTimeInterval(600))
        let updated = WatchNightPresentation.make(snapshot: b, now: now, link: .init(isReachable: true),
                                                  watchTimeZone: utc, queue: .init(), localLastBathroom: nil)
        for review in reviews {
            let payload: WatchCommandPayload = review.action == .dose2 ? .dose2(wakeMethod: .unknown) : .skipDose2(userConfirmed: true)
            XCTAssertNil(review.command(payload, snapshot: b, presentation: updated, isForeground: true, now: now))
            // Also exercise the race where B reaches the Watch after the user's tap.
            let issued = try XCTUnwrap(review.command(payload, snapshot: a, presentation: shown, isForeground: true, now: now))
            let response = await router.handle(issued, transport: .live)
            XCTAssertEqual(response.ack.outcome, .stale(.dose1Changed))
            XCTAssertNil(repository.dose2Time)
            XCTAssertFalse(repository.dose2Skipped)
        }
        let fresh = try XCTUnwrap(WatchMedicationReview(action: .dose2, snapshot: b, presentation: updated, isForeground: true))
        let issued = try XCTUnwrap(fresh.command(.dose2(wakeMethod: .unknown), snapshot: b, presentation: updated,
                                                 isForeground: true, now: now))
        let response = await router.handle(issued, transport: .live)
        XCTAssertTrue(response.ack.outcome.isSuccessLike)
        XCTAssertEqual(repository.dose2Time, now)
    }
}
