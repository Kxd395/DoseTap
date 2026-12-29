import XCTest
import Combine
@testable import DoseTap
import DoseCore

@MainActor
final class WatchSnapshotBuilderTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var storage: EventStorage!
    private var repository: SessionRepository!
    private var now: Date!

    override func setUp() async throws {
        now = Date(timeIntervalSince1970: 1_798_073_100) // 2026-12-24 00:45:00 UTC (session 2026-12-23)
        storage = EventStorage.inMemory()
        repository = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { self.now },
            timeZoneProvider: { self.utc }
        )
    }

    func testSnapshotUsesConfiguredPhoneSnoozeLimit() {
        let settings = UserSettingsManager.shared
        let original = settings.maxSnoozes
        defer { settings.maxSnoozes = original }
        let builder = WatchSnapshotBuilder(sessionRepository: repository,
                                           nowProvider: { self.now }, timeZoneProvider: { self.utc })
        for limit in [0, 1, 6] {
            settings.maxSnoozes = limit
            XCTAssertEqual(builder.build(publisherId: UUID(), revision: 1).maxSnoozes, limit)
        }
    }

    func testSnapshotReflectsCommittedStateBathroomAttributionAndBoundedEvents() {
        let dose1 = now.addingTimeInterval(-165 * 60)
        XCTAssertTrue(repository.setDose1Time(dose1).isCommitted)

        // Add 25 events (including 3 bathrooms, 1 attributed to watch)
        let watchBathroomId = UUID()
        let watchCommand = WatchCommand(
            commandId: watchBathroomId,
            kind: .logSleepEvent,
            issuedAt: now.addingTimeInterval(-300),
            occurredAt: now.addingTimeInterval(-300),
            expectation: WatchCommandExpectation(sessionId: repository.activeSessionId),
            payload: .sleepEvent(.bathroom)
        )
        XCTAssertTrue(repository.beginWatchReceipt(watchCommand, transport: .live, receivedAt: now.addingTimeInterval(-300)))
        let commitResult = repository.recordWatchSleepEvent(
            commandId: watchBathroomId,
            kind: .bathroom,
            occurredAt: now.addingTimeInterval(-300),
            expectedSessionId: repository.activeSessionId,
            now: now.addingTimeInterval(-300)
        )
        if case .committed(let eventId, let sessionId) = commitResult {
            let ack = WatchCommandAck(
                commandId: watchBathroomId,
                kind: .logSleepEvent,
                outcome: .committed,
                message: "Saved",
                committedEventId: eventId,
                committedSessionId: sessionId,
                decidedAt: now.addingTimeInterval(-300)
            )
            XCTAssertTrue(repository.finalizeWatchReceipt(commandId: watchBathroomId, ack: ack, eventId: eventId, sessionId: sessionId, updatedAt: now.addingTimeInterval(-300)))
        } else {
            XCTFail("Expected committed watch bathroom, got \(commitResult)")
        }

        // Add phone events to exceed cap of 20
        for i in 1...24 {
            let eventType = i <= 2 ? "bathroom" : "water"
            _ = repository.insertSleepEvent(
                id: "phone-ev-\(i)",
                eventType: eventType,
                timestamp: now.addingTimeInterval(Double(-400 - i * 10)),
                colorHex: nil
            )
        }

        // Spy on sessionDidChange to guarantee WatchSnapshotBuilder performs zero repository mutations.
        var changeEvents = 0
        let cancellable = repository.sessionDidChange.sink { changeEvents += 1 }
        defer { cancellable.cancel() }

        let builder = WatchSnapshotBuilder(
            sessionRepository: repository,
            settings: .shared,
            alarmService: .shared,
            themeManager: .shared,
            nowProvider: { self.now },
            timeZoneProvider: { self.utc }
        )
        let snapshot = builder.build(publisherId: UUID(), revision: 7)

        XCTAssertEqual(changeEvents, 0, "WatchSnapshotBuilder must not mutate repository state")
        XCTAssertEqual(snapshot.snapshotRevision, 7)
        XCTAssertTrue(snapshot.dose1Recorded)
        XCTAssertEqual(snapshot.dose1Time, dose1)
        XCTAssertFalse(snapshot.dose1TimeUnknown)
        XCTAssertEqual(snapshot.phoneEvaluatedPhase, .active)
        XCTAssertEqual(snapshot.bathroomCount, 3)
        XCTAssertEqual(snapshot.lastBathroomTime, now.addingTimeInterval(-300))
        XCTAssertEqual(snapshot.recentNightEvents.count, WatchCompanionSchema.maxRecentNightEvents)
        let watchEvent = snapshot.recentNightEvents.first { $0.id == watchBathroomId.uuidString }
        XCTAssertEqual(watchEvent?.source, .watch)
        let phoneEvent = snapshot.recentNightEvents.first { $0.id == "phone-ev-1" }
        XCTAssertEqual(phoneEvent?.source, .phone)
    }

    func testSnapshotExposesUnknownDose1AndMorningCheckInBlock() {
        let dose1 = now.addingTimeInterval(-120 * 60)
        let unknownMetadata = #"{"time_precision":"unknown"}"#
        XCTAssertTrue(repository.setDose1Time(dose1, metadata: unknownMetadata).isCommitted)

        let builder = WatchSnapshotBuilder(
            sessionRepository: repository,
            nowProvider: { self.now },
            timeZoneProvider: { self.utc }
        )
        let snap = builder.build(publisherId: UUID(), revision: 1)
        XCTAssertTrue(snap.dose1Recorded)
        XCTAssertTrue(snap.dose1TimeUnknown)
        XCTAssertNil(snap.dose1Time)

        // Final wake before morning check-in sets blocked reason to .morningCheckIn
        XCTAssertTrue(repository.setWakeFinalTime(now))
        let snapFinalizing = builder.build(publisherId: UUID(), revision: 2)
        XCTAssertTrue(snapFinalizing.isSessionBlockedByPriorReview)
        XCTAssertEqual(snapFinalizing.blockedReason, .morningCheckIn)
        XCTAssertEqual(snapFinalizing.phoneEvaluatedPhase, .finalizing)
    }
}
