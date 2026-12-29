import XCTest
@testable import DoseCore

final class WatchNightPresentationTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let publisherId = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func makeSnapshot(
        generatedAt: Date,
        revision: Int64 = 10,
        sessionKey: String = "2026-12-23",
        sessionId: String? = "session-1",
        dose1Recorded: Bool = true,
        dose1Time: Date?,
        dose1TimeUnknown: Bool = false,
        dose2Time: Date? = nil,
        dose2Recorded: Bool? = nil,
        dose2TimeUnknown: Bool = false,
        dose2Skipped: Bool = false,
        snoozeCount: Int = 0,
        maxSnoozes: Int = 3,
        snoozeDurationMinutes: Int = 10,
        dose2ReminderEnabled: Bool = true,
        wakeFinalTime: Date? = nil,
        checkInCompleted: Bool = false,
        isSessionBlockedByPriorReview: Bool = false,
        blockedReason: WatchHandoffReason? = nil
    ) -> WatchSessionSnapshot {
        WatchSessionSnapshot(
            publisherId: publisherId,
            snapshotRevision: revision,
            generatedAt: generatedAt,
            phoneSessionKey: sessionKey,
            sessionId: sessionId,
            sessionDate: sessionId != nil ? sessionKey : nil,
            dose1Recorded: dose1Recorded,
            dose1Time: dose1Time,
            dose1TimeUnknown: dose1TimeUnknown,
            dose2Time: dose2Time,
            dose2Skipped: dose2Skipped,
            snoozeCount: snoozeCount,
            maxSnoozes: maxSnoozes,
            snoozeDurationMinutes: snoozeDurationMinutes,
            targetIntervalMinutes: dose1Recorded ? 165 : nil,
            dose2ReminderEnabled: dose2ReminderEnabled,
            preferredTargetIntervalMinutes: 165,
            preferredReminderEnabled: true,
            scheduledAlarmTime: dose1Time?.addingTimeInterval(165 * 60),
            wakeFinalTime: wakeFinalTime,
            checkInCompleted: checkInCompleted,
            timezoneIdentifier: "UTC",
            timezoneOffsetMinutes: 0,
            bathroomCount: 1,
            lastBathroomTime: generatedAt.addingTimeInterval(-600),
            bathroomCooldownSeconds: 30,
            sleepEventCooldownSeconds: ["bathroom": 30, "water": 30, "wake_temp": 60, "lights_out": 1800],
            nightModeActive: true,
            hapticsEnabled: true,
            recentNightEvents: [],
            isSessionBlockedByPriorReview: isSessionBlockedByPriorReview,
            blockedReason: blockedReason,
            phoneEvaluatedPhase: .active,
            recentAcks: [],
            dose2Recorded: dose2Recorded,
            dose2TimeUnknown: dose2TimeUnknown
        )
    }

    private func liveLink(syncedAt: Date) -> WatchLinkState {
        WatchLinkState(
            isReachable: true,
            companionInstalled: true,
            lastSnapshotReceivedAt: syncedAt,
            awaitingRefresh: false,
            refreshedDuringCurrentActivation: true
        )
    }

    func testPhoneReviewBlockSuppressesReadyPromptAndCountdown() {
        let now = Date(timeIntervalSince1970: 1_798_073_100)
        let snapshot = makeSnapshot(generatedAt: now, dose1Recorded: false, dose1Time: nil,
                                    isSessionBlockedByPriorReview: true, blockedReason: .sessionBoundary)
        let presentation = WatchNightPresentation.make(snapshot: snapshot, now: now, link: liveLink(syncedAt: now),
            watchTimeZone: utc, queue: WatchPendingQueue(), localLastBathroom: nil)
        XCTAssertFalse(presentation.canSendMedication)
        XCTAssertNil(presentation.countdownTarget)
        XCTAssertFalse(presentation.phaseTitle.contains("Ready"))
        guard case .blockedByPriorReview = presentation.doseControl else { return XCTFail("Review on phone") }
    }

    func testExact150MinuteBoundary() {
        // 2026-12-23 22:00:00 UTC (session key 2026-12-23)
        let dose1 = Date(timeIntervalSince1970: 1_798_063_200)

        // T + 149:59.999 -> beforeWindow, skip disabled with canonical reason
        let justBefore = dose1.addingTimeInterval(150 * 60 - 0.001)
        let snapBefore = makeSnapshot(generatedAt: justBefore, dose1Time: dose1)
        let pBefore = WatchNightPresentation.make(
            snapshot: snapBefore,
            now: justBefore,
            link: liveLink(syncedAt: justBefore),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pBefore.phase, .beforeWindow)
        if case .waitingBeforeWindow = pBefore.doseControl { } else {
            XCTFail("Expected waitingBeforeWindow, got \(pBefore.doseControl)")
        }
        XCTAssertEqual(pBefore.skipControl, .disabled(reason: "Dose 2 window has not opened"))
        XCTAssertFalse(pBefore.showSkipButtonInUI)

        // T + 150:00.000 -> active (inclusive)
        let exactOpen = dose1.addingTimeInterval(150 * 60)
        let snapOpen = makeSnapshot(generatedAt: exactOpen, dose1Time: dose1)
        let pOpen = WatchNightPresentation.make(
            snapshot: snapOpen,
            now: exactOpen,
            link: liveLink(syncedAt: exactOpen),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pOpen.phase, .active)
        if case .dose2Available(_, _, let isNearClose) = pOpen.doseControl {
            XCTAssertFalse(isNearClose)
        } else {
            XCTFail("Expected dose2Available at 150m exact, got \(pOpen.doseControl)")
        }
        XCTAssertEqual(pOpen.snoozeControl, .enabled(durationMinutes: 10))
        XCTAssertEqual(pOpen.skipControl, .enabled(label: "Skip…", isClosedPhase: false))
    }

    func testExact225And240MinuteInclusiveBoundaries() {
        let dose1 = Date(timeIntervalSince1970: 1_798_063_200)

        // T + 224:59.999 -> active, snooze enabled
        let beforeNearClose = dose1.addingTimeInterval(225 * 60 - 0.001)
        let pActive = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: beforeNearClose, dose1Time: dose1),
            now: beforeNearClose,
            link: liveLink(syncedAt: beforeNearClose),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pActive.phase, .active)
        XCTAssertEqual(pActive.snoozeControl, .enabled(durationMinutes: 10))

        // T + 225:00.000 -> nearClose, snooze disabled
        let exactNearClose = dose1.addingTimeInterval(225 * 60)
        let pNear = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: exactNearClose, dose1Time: dose1),
            now: exactNearClose,
            link: liveLink(syncedAt: exactNearClose),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pNear.phase, .nearClose)
        XCTAssertEqual(pNear.snoozeControl, .disabled(reason: "Snooze unavailable — under 15 min left"))

        // T + 240:00.000 -> nearClose, Dose 2 STILL sendable (inclusive upper bound)
        let exact240 = dose1.addingTimeInterval(240 * 60)
        let p240 = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: exact240, dose1Time: dose1),
            now: exact240,
            link: liveLink(syncedAt: exact240),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(p240.phase, .nearClose)
        if case .dose2Available(_, let remaining, let isNearClose) = p240.doseControl {
            XCTAssertTrue(isNearClose)
            XCTAssertEqual(remaining, 0, accuracy: 0.0001)
        } else {
            XCTFail("Expected Dose 2 still sendable at exact 240:00.000, got \(p240.doseControl)")
        }

        // T + 240:00.001 -> closed, requiresPhone(.expiredWindowResolution), skip shows "Mark not taken…"
        let after240 = dose1.addingTimeInterval(240 * 60 + 0.001)
        let snapshot = makeSnapshot(generatedAt: after240, dose1Time: dose1)
        let pClosed = WatchNightPresentation.make(
            snapshot: snapshot,
            now: after240,
            link: liveLink(syncedAt: after240),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pClosed.phase, .closed)
        if case .requiresPhone(let reason, _, _) = pClosed.doseControl {
            XCTAssertEqual(reason, .expiredWindowResolution)
        } else {
            XCTFail("Expected requiresPhone(.expiredWindowResolution) at 240:00.001, got \(pClosed.doseControl)")
        }
        XCTAssertEqual(pClosed.skipControl, .enabled(label: "Mark not taken…", isClosedPhase: true))
        XCTAssertTrue(pClosed.showSkipButtonInUI)
        // Timer expiry never changes snapshot state
        XCTAssertNil(snapshot.dose2Time)
        XCTAssertFalse(snapshot.dose2Skipped)
    }

    func testSnoozeLimitAndNoAlarmBehavior() {
        let dose1 = Date(timeIntervalSince1970: 1_798_063_200)
        let now = dose1.addingTimeInterval(165 * 60)

        // Snooze limit reached uses snapshot.maxSnoozes
        let pLimited = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Time: dose1, snoozeCount: 2, maxSnoozes: 2),
            now: now,
            link: liveLink(syncedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pLimited.snoozeControl, .disabled(reason: "Snooze limit reached (2)"))

        let disabled = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Time: dose1, maxSnoozes: 0),
            now: now, link: liveLink(syncedAt: now), watchTimeZone: utc,
            queue: WatchPendingQueue(), localLastBathroom: nil
        )
        guard case .disabled = disabled.snoozeControl else {
            return XCTFail("A zero phone snooze limit must disable the watch action")
        }

        // No-alarm night hides snooze
        let pNoAlarm = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Time: dose1, snoozeCount: 0, maxSnoozes: 3, dose2ReminderEnabled: false),
            now: now,
            link: liveLink(syncedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pNoAlarm.snoozeControl, .hidden)
    }

    func testCompletedFinalizingAndUnknownDose1States() {
        let dose1 = Date(timeIntervalSince1970: 1_798_063_200)
        let dose2 = dose1.addingTimeInterval(170 * 60)
        let now = dose1.addingTimeInterval(200 * 60)

        let pTaken = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Time: dose1, dose2Time: dose2),
            now: now,
            link: liveLink(syncedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pTaken.phase, .completed)
        if case .completedTaken(let d2, let interval) = pTaken.doseControl {
            XCTAssertEqual(d2, dose2)
            XCTAssertEqual(interval ?? 0, 170 * 60, accuracy: 0.001)
        } else {
            XCTFail("Expected completedTaken")
        }

        let pSkipped = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Time: dose1, dose2Skipped: true),
            now: now,
            link: liveLink(syncedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pSkipped.doseControl, .completedSkipped)

        let pCheckIn = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Time: dose1, dose2Time: dose2, checkInCompleted: true),
            now: now,
            link: liveLink(syncedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pCheckIn.doseControl, .completedCheckIn)

        let pFinalizing = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Time: dose1, dose2Time: dose2, wakeFinalTime: now),
            now: now,
            link: liveLink(syncedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pFinalizing.phase, .finalizing)
        XCTAssertEqual(pFinalizing.doseControl, .finalizing)

        let pUnknown = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Recorded: true, dose1Time: nil, dose1TimeUnknown: true),
            now: now,
            link: liveLink(syncedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pUnknown.phase, .dose1TimeUnknown)
        XCTAssertEqual(pUnknown.doseControl, .requiresPhone(.dose1TimeUnknown))
        XCTAssertFalse(pUnknown.canSendMedication)
    }

    func testUnknownDose1AndDose2_neverFabricateWatchCountdownsOrIntervalsAcrossBoundaries() throws {
        let anchor = Date(timeIntervalSince1970: 1_798_063_200)
        for offsetMin in [30.0, 150.0, 180.0, 230.0, 240.0, 300.0] {
            let now = anchor.addingTimeInterval(offsetMin * 60)
            let snap = makeSnapshot(generatedAt: now, dose1Recorded: true, dose1Time: anchor, dose1TimeUnknown: true)
            let p = WatchNightPresentation.make(snapshot: snap, now: now, link: liveLink(syncedAt: now), watchTimeZone: utc, queue: WatchPendingQueue(), localLastBathroom: nil)
            XCTAssertEqual(p.phase, .dose1TimeUnknown)
            XCTAssertNil(p.opensAt)
            XCTAssertNil(p.closesAt)
            XCTAssertNil(p.countdownTarget)
            XCTAssertNil(p.countdownRemainingSeconds)
            XCTAssertEqual(p.doseControl, .requiresPhone(.dose1TimeUnknown))
            XCTAssertEqual(p.snoozeControl, .hidden)
            XCTAssertEqual(p.skipControl, .hidden)
            XCTAssertFalse(p.canSendMedication)
        }

        let now = anchor.addingTimeInterval(200 * 60)
        let pUnknownD2 = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Recorded: true, dose1Time: anchor, dose1TimeUnknown: false, dose2Time: anchor.addingTimeInterval(165 * 60), dose2Recorded: true, dose2TimeUnknown: true),
            now: now, link: liveLink(syncedAt: now), watchTimeZone: utc, queue: WatchPendingQueue(), localLastBathroom: nil
        )
        XCTAssertEqual(pUnknownD2.phase, .completed)
        XCTAssertEqual(pUnknownD2.doseControl, .completedTaken(dose2At: nil, intervalSeconds: nil))

        let actualD2 = anchor.addingTimeInterval(170 * 60)
        let pUnknownD1KnownD2 = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Recorded: true, dose1Time: anchor, dose1TimeUnknown: true, dose2Time: actualD2, dose2Recorded: true, dose2TimeUnknown: false),
            now: now, link: liveLink(syncedAt: now), watchTimeZone: utc, queue: WatchPendingQueue(), localLastBathroom: nil
        )
        XCTAssertEqual(pUnknownD1KnownD2.phase, .completed)
        XCTAssertEqual(pUnknownD1KnownD2.doseControl, .completedTaken(dose2At: actualD2, intervalSeconds: nil))

        let pFinalizing = WatchNightPresentation.make(
            snapshot: makeSnapshot(generatedAt: now, dose1Recorded: true, dose1Time: nil, dose1TimeUnknown: true, wakeFinalTime: now),
            now: now, link: liveLink(syncedAt: now), watchTimeZone: utc, queue: WatchPendingQueue(), localLastBathroom: nil
        )
        XCTAssertEqual(pFinalizing.phase, .finalizing)
        XCTAssertEqual(pFinalizing.doseControl, .finalizing)
        XCTAssertNil(pFinalizing.canonicalContext?.elapsedSinceDose1)

        let code = WatchPhaseCode(.dose1TimeUnknown)
        XCTAssertEqual(code.phase, .dose1TimeUnknown)
        let decoded = try WatchWireCodec.makeDecoder().decode(WatchPhaseCode.self, from: WatchWireCodec.makeEncoder().encode(code))
        XCTAssertEqual(decoded, .dose1TimeUnknown)
    }

    private func display(_ snapshot: WatchSessionSnapshot, at time: Date) -> WatchNightPresentation {
        .make(snapshot: snapshot, now: time, link: liveLink(syncedAt: time),
              watchTimeZone: utc, queue: WatchPendingQueue(), localLastBathroom: nil)
    }

    func testDose2AndSkipFreezeOriginalReviewAcrossRefreshButRejectMaterialChanges() throws {
        let first = Date(timeIntervalSince1970: 1_798_063_200)
        let opened = first.addingTimeInterval(170 * 60)
        let tap = opened.addingTimeInterval(5)
        let original = makeSnapshot(generatedAt: opened, dose1Time: first)
        let tick = makeSnapshot(generatedAt: tap, revision: 11, dose1Time: first)
        let changes = [
            makeSnapshot(generatedAt: tap, revision: 11, dose1Time: first.addingTimeInterval(600)),
            makeSnapshot(generatedAt: tap, revision: 11, sessionId: "replacement", dose1Time: first),
            makeSnapshot(generatedAt: tap, revision: 11, sessionKey: "2026-12-24", dose1Time: first),
            makeSnapshot(generatedAt: tap, revision: 11, dose1Time: first, dose2Skipped: true),
            makeSnapshot(generatedAt: tap, revision: 11, dose1Time: first, dose2TimeUnknown: true),
            makeSnapshot(generatedAt: tap, revision: 11, dose1Time: first, snoozeCount: 1),
            makeSnapshot(generatedAt: tap, revision: 11, dose1Time: first, wakeFinalTime: tap),
            makeSnapshot(generatedAt: tap, revision: 11, dose1Time: first, isSessionBlockedByPriorReview: true)
        ]
        for action in [WatchMedicationReview.Action.dose2, .skip(isClosed: false)] {
            let review = try XCTUnwrap(WatchMedicationReview(action: action, snapshot: original,
                presentation: display(original, at: opened), isForeground: true))
            let payload: WatchCommandPayload = action == .dose2 ? .dose2(wakeMethod: .alarm) : .skipDose2(userConfirmed: true)
            let command = try XCTUnwrap(review.command(payload, snapshot: tick, presentation: display(tick, at: tap),
                                                       isForeground: true, now: tap))
            XCTAssertEqual(command.expectation, .from(original))
            XCTAssertEqual(command.expectation.publisherId, publisherId)
            XCTAssertEqual(command.issuedAt, tap)
            XCTAssertEqual(command.commandId, review.id)
            XCTAssertNil(review.command(.snooze, snapshot: tick, presentation: display(tick, at: tap),
                                        isForeground: true, now: tap))
            XCTAssertNil(review.command(payload, snapshot: tick, presentation: display(tick, at: tap),
                                        isForeground: false, now: tap))
            for changed in changes {
                XCTAssertNil(review.command(payload, snapshot: changed, presentation: display(changed, at: tap),
                                            isForeground: true, now: tap))
            }
            let late = first.addingTimeInterval(240 * 60 + 0.001)
            let closed = makeSnapshot(generatedAt: late, revision: 12, dose1Time: first)
            XCTAssertNil(review.command(payload, snapshot: closed, presentation: display(closed, at: late),
                                        isForeground: true, now: late))
            let fresh = try XCTUnwrap(WatchMedicationReview(action: action, snapshot: changes[0],
                presentation: display(changes[0], at: tap), isForeground: true))
            XCTAssertNotEqual(review.id, fresh.id)
            XCTAssertEqual(fresh.expectation.dose1Time, first.addingTimeInterval(600))
        }
    }

    func testDose1CannotMoveToNewSessionAndOnlyClosedSkipCanOpenAfterExpiry() throws {
        let first = Date(timeIntervalSince1970: 1_798_063_200)
        let initial = makeSnapshot(generatedAt: first, sessionId: nil, dose1Recorded: false, dose1Time: nil)
        let review = try XCTUnwrap(WatchMedicationReview(action: .dose1, snapshot: initial,
            presentation: display(initial, at: first), isForeground: true))
        let changed = makeSnapshot(generatedAt: first, revision: 11, dose1Recorded: false, dose1Time: nil)
        XCTAssertNil(review.command(.dose1(reminder: .noAlarm), snapshot: changed, presentation: display(changed, at: first),
                                    isForeground: true, now: first))
        for minutes in [149, 241] {
            let now = first.addingTimeInterval(Double(minutes * 60))
            let snap = makeSnapshot(generatedAt: now, dose1Time: first)
            let shown = display(snap, at: now)
            XCTAssertNil(WatchMedicationReview(action: .dose2, snapshot: snap, presentation: shown, isForeground: true))
            XCTAssertNil(WatchMedicationReview(action: .skip(isClosed: false), snapshot: snap, presentation: shown, isForeground: true))
            XCTAssertEqual(WatchMedicationReview(action: .skip(isClosed: true), snapshot: snap,
                                                 presentation: shown, isForeground: true) != nil, minutes == 241)
        }
    }

    func testLateDeliveryOfAnOldSnapshotCannotRefreshMedicationEligibility() {
        let first = Date(timeIntervalSince1970: 1_798_063_200)
        let snap = makeSnapshot(generatedAt: first, dose1Time: first)
        XCTAssertFalse(display(snap, at: first.addingTimeInterval(170 * 60)).canSendMedication)
    }
}
