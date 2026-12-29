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
            let watchLimit = builder.build(publisherId: UUID(), revision: 1).maxSnoozes
            XCTAssertEqual(watchLimit, limit)
            let summary = SessionSnoozeUsage(count: min(limit, 1), maximum: AlarmService.shared.maxSnoozesAllowed)
            XCTAssertEqual(summary.maximum, watchLimit)
            XCTAssertEqual(summary.value, limit == 0 ? "Off" : "1/\(limit)")
            XCTAssertEqual(summary.accessibilityLabel, limit == 0 ? "Snoozes off" : "Snoozes, 1 of \(limit) used")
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
        XCTAssertEqual(snap.phoneEvaluatedPhase, .dose1TimeUnknown)
        XCTAssertNil(snap.scheduledAlarmTime)
        XCTAssertNil(snap.targetIntervalMinutes)

        // Final wake before morning check-in sets blocked reason to .morningCheckIn
        XCTAssertTrue(repository.setWakeFinalTime(now))
        let snapFinalizing = builder.build(publisherId: UUID(), revision: 2)
        XCTAssertTrue(snapFinalizing.isSessionBlockedByPriorReview)
        XCTAssertEqual(snapFinalizing.blockedReason, .morningCheckIn)
        XCTAssertEqual(snapFinalizing.phoneEvaluatedPhase, .finalizing)
    }

    func testSnapshotOmitsSyntheticDose2TimeWhenUnknown_andWatchCommandsFailClosed() async throws {
        let dose1 = now.addingTimeInterval(-180 * 60)
        XCTAssertTrue(repository.setDose1Time(dose1, metadata: #"{"time_precision":"unknown"}"#).isCommitted)

        let core = DoseTapCore(now: { self.now })
        core.setSessionRepository(repository)
        let coordinator = DoseActionCoordinator(core: core, alarmService: AlarmService.shared, dateProvider: FixedDateProvider(date: now), sessionRepo: repository)

        let dupDose1 = WatchCommand(commandId: UUID(), kind: .confirmDose1, issuedAt: now, expectation: WatchCommandExpectation(sessionId: repository.activeSessionId, sessionDate: repository.activeSessionDate), payload: .dose1(reminder: .interval(minutes: 165)))
        if case .stale(.dose1AlreadyRecorded, _) = await coordinator.confirmDose1FromWatch(dupDose1) { } else { XCTFail("Watch must reject duplicate Dose 1") }

        let snoozeCmd = WatchCommand(commandId: UUID(), kind: .snooze, issuedAt: now, expectation: WatchCommandExpectation(sessionId: repository.activeSessionId, snoozeCount: 0), payload: .snooze)
        if case .needsPhone(.dose1TimeUnknown, _) = await coordinator.snoozeFromWatch(snoozeCmd) { } else { XCTFail("Watch snooze must hand off on unknown Dose 1") }

        let skipCmd = WatchCommand(commandId: UUID(), kind: .skipDose2, issuedAt: now, expectation: WatchCommandExpectation(sessionId: repository.activeSessionId), payload: .skipDose2(userConfirmed: true))
        if case .needsPhone(.dose1TimeUnknown, _) = await coordinator.skipDose2FromWatch(skipCmd) { } else { XCTFail("Watch skip must hand off on unknown Dose 1") }

        let review = try repository.historySnapshot(sessionDate: try XCTUnwrap(repository.activeSessionDate))
        let plan = NightDoseEditPlan(dose1: .taken(at: dose1, approximate: false, amountMg: nil), dose2: .takenUnknownTime(amountMg: nil), reason: "Forgot exact Dose 2 time")
        _ = await coordinator.saveNightDoseEditPlan(plan, review: review, surface: "tonight_editor", source: "test")
        repository.reload()

        let snap = WatchSnapshotBuilder(sessionRepository: repository, nowProvider: { self.now }, timeZoneProvider: { self.utc }).build(publisherId: UUID(), revision: 3)
        XCTAssertTrue(snap.dose1Recorded)
        XCTAssertFalse(snap.dose1TimeUnknown)
        XCTAssertEqual(snap.dose1Time, dose1)
        XCTAssertTrue(snap.dose2Recorded)
        XCTAssertTrue(snap.dose2TimeUnknown)
        XCTAssertNil(snap.dose2Time)
        XCTAssertEqual(snap.phoneEvaluatedPhase, .completed)
    }

    func testPublisherIgnoresSelfWritesAndUnrelatedDefaultsButKeepsSettingsAndSessionChanges() async throws {
        let name = "watch.publisher.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var revisions: [Int64] = []
        var paired = false
        let publisher = WatchSnapshotPublisher(sessionRepository: repository, eventLogger: EventLogger(sessionRepo: repository),
            defaults: defaults, nowProvider: { self.now }, timeZoneProvider: { self.utc },
            canPublish: { paired }) { revisions.append($0.snapshotRevision) }
        publisher.publishImmediately(reason: "unpaired")
        XCTAssertEqual(publisher.currentRevision, 0)
        paired = true
        publisher.publishImmediately(reason: "paired")
        defaults.set(1, forKey: "unrelated")
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(revisions, [1])
        XCTAssertEqual(defaults.integer(forKey: "watch_snapshot_revision"), 1)

        defaults.set(12, forKey: "snooze_duration_minutes")
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(revisions, [1, 2])
        repository.sessionDidChange.send()
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(revisions, [1, 2, 3])
        XCTAssertEqual(publisher.currentRevision, 3)
    }

    func testUnavailableBridgeRepliesExactlyOnceWithMatchingIdentityAndNoWrite() async throws {
        for available in [false, true] {
            let bridge = WatchConnectivityBridge(availability: { available })
            let request = WatchCommand(kind: .confirmDose1, issuedAt: now, expectation: .init(), payload: .dose1(reminder: .noAlarm))
            var replies: [[String: Any]] = []
            await bridge.processDecodedCommandData(try WatchWireCodec.encodeCommandData(request), transport: .live) { replies.append($0) }
            XCTAssertEqual(replies.count, 1)
            let result = try WatchWireCodec.decodeAckEnvelope(XCTUnwrap(replies.first)).get()
            XCTAssertEqual(result.ack.commandId, request.id)
            XCTAssertEqual(result.ack.kind, request.kind)
            XCTAssertEqual(result.ack.outcome, .retryLater(.phoneNotConfigured))
            XCTAssertNil(result.snapshot)
            replies.removeAll()
            await bridge.processDecodedCommandData(Data(), transport: .live) { replies.append($0) }
            XCTAssertEqual(replies.count, 1)
            let malformed = try WatchWireCodec.decodeAckEnvelope(XCTUnwrap(replies.first)).get()
            XCTAssertEqual(malformed.ack.outcome, .rejected(.malformed))
        }
    }

    func testOversizedOptionalSnapshotCannotSwallowLiveAck() throws {
        let snap = WatchSnapshotBuilder(sessionRepository: repository, nowProvider: { self.now })
            .build(publisherId: UUID(), revision: 1)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: WatchWireCodec.encodeSnapshotData(snap)) as? [String: Any])
        json["phoneSessionKey"] = String(repeating: "x", count: WatchCompanionSchema.maxSnapshotBytes)
        let large = try WatchWireCodec.makeDecoder().decode(WatchSessionSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        let ack = WatchCommandAck(commandId: UUID(), kind: .confirmDose1, outcome: .committed, message: "", decidedAt: now)
        let reply = WatchConnectivityBridge.replyEnvelope(ack, snapshot: large)
        let decoded = try WatchWireCodec.decodeAckEnvelope(reply).get()
        XCTAssertEqual(decoded.ack, ack)
        XCTAssertNil(decoded.snapshot)
    }

    func testLegacyMedicationCannotExecuteButCanReadMatchingReceipt() throws {
        let name = "watch.publisher.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let publisher = WatchSnapshotPublisher(sessionRepository: repository, eventLogger: EventLogger(sessionRepo: repository),
            defaults: defaults, nowProvider: { self.now }, timeZoneProvider: { self.utc }) { _ in }
        let snapshot = try XCTUnwrap(publisher.buildNextSnapshot())
        let current = WatchCommand(kind: .confirmDose1, issuedAt: now, expectation: .from(snapshot), payload: .dose1(reminder: .noAlarm))
        XCTAssertNil(publisher.medicationPreflight(current, now: now))
        let other = WatchCommand(kind: current.kind, issuedAt: now,
            expectation: .init(publisherId: UUID(), sessionDate: snapshot.phoneSessionKey, snoozeCount: 0), payload: current.payload)
        XCTAssertEqual(publisher.medicationPreflight(other, now: now)?.outcome, .stale(.sessionChanged))
        let legacy = WatchCommand(kind: current.kind, issuedAt: now, expectation: .init(sessionDate: snapshot.phoneSessionKey),
                                  payload: current.payload)
        XCTAssertEqual(publisher.medicationPreflight(legacy, now: now)?.outcome, .rejected(.unsupportedSchema))
        XCTAssertNil(repository.watchReceipt(for: legacy.id))
        let ack = WatchCommandAck(commandId: legacy.id, kind: legacy.kind, outcome: .committed, message: "", decidedAt: now)
        XCTAssertTrue(repository.beginWatchReceipt(legacy, transport: .live, receivedAt: now))
        XCTAssertEqual(publisher.medicationPreflight(legacy, now: now)?.outcome, .stale(.interruptedReviewOnPhone))
        XCTAssertTrue(repository.finalizeWatchReceipt(commandId: legacy.id, ack: ack, updatedAt: now))
        XCTAssertEqual(publisher.medicationPreflight(legacy, now: now), ack.asReplay())
    }
}
