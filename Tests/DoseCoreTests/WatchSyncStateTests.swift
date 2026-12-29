import XCTest
@testable import DoseCore

final class WatchSyncStateTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let eastern = TimeZone(identifier: "America/New_York")!
    private let publisherA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let publisherB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    private func makeSnapshot(
        publisherId: UUID? = nil,
        revision: Int64 = 5,
        generatedAt: Date,
        dose1Time: Date? = nil,
        timeZone: TimeZone = TimeZone(identifier: "UTC")!,
        sessionKeyOverride: String? = nil
    ) -> WatchSessionSnapshot {
        let key = sessionKeyOverride ?? sessionKey(for: generatedAt, timeZone: timeZone, rolloverHour: 18)
        return WatchSessionSnapshot(
            publisherId: publisherId ?? publisherA,
            snapshotRevision: revision,
            generatedAt: generatedAt,
            phoneSessionKey: key,
            sessionId: dose1Time != nil ? "s-1" : nil,
            sessionDate: dose1Time != nil ? key : nil,
            dose1Recorded: dose1Time != nil,
            dose1Time: dose1Time,
            dose1TimeUnknown: false,
            dose2Time: nil,
            dose2Skipped: false,
            snoozeCount: 0,
            maxSnoozes: 3,
            snoozeDurationMinutes: 10,
            targetIntervalMinutes: dose1Time != nil ? 165 : nil,
            dose2ReminderEnabled: true,
            preferredTargetIntervalMinutes: 165,
            preferredReminderEnabled: true,
            scheduledAlarmTime: dose1Time?.addingTimeInterval(165 * 60),
            wakeFinalTime: nil,
            checkInCompleted: false,
            timezoneIdentifier: timeZone.identifier,
            timezoneOffsetMinutes: timeZone.secondsFromGMT(for: generatedAt) / 60,
            bathroomCount: 0,
            lastBathroomTime: nil,
            bathroomCooldownSeconds: 30,
            sleepEventCooldownSeconds: [:],
            nightModeActive: false,
            hapticsEnabled: true,
            recentNightEvents: [],
            isSessionBlockedByPriorReview: false,
            blockedReason: nil,
            phoneEvaluatedPhase: dose1Time == nil ? .noDose1 : .active,
            recentAcks: []
        )
    }

    func testFreshCachedAndStaleThresholds() {
        let base = Date(timeIntervalSince1970: 1_798_063_200) // 2026-12-23 22:00 UTC
        let snapshot = makeSnapshot(generatedAt: base, dose1Time: base.addingTimeInterval(-160 * 60))

        // At 300s exact -> still live
        let at300 = base.addingTimeInterval(300)
        let p300 = WatchNightPresentation.make(
            snapshot: snapshot,
            now: at300,
            link: WatchLinkState(isReachable: true, lastSnapshotReceivedAt: base),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(p300.syncState, .live(syncedAt: base))
        XCTAssertTrue(p300.canSendMedication)

        // At 301s without refresh during activation -> cached, medication disabled
        let at301 = base.addingTimeInterval(301)
        let p301 = WatchNightPresentation.make(
            snapshot: snapshot,
            now: at301,
            link: WatchLinkState(isReachable: true, lastSnapshotReceivedAt: base),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(p301.syncState, .cached(asOf: base))
        XCTAssertFalse(p301.canSendMedication)

        // At 1800s exact -> still cached
        let at1800 = base.addingTimeInterval(1800)
        let p1800 = WatchNightPresentation.make(
            snapshot: snapshot,
            now: at1800,
            link: WatchLinkState(isReachable: false, lastSnapshotReceivedAt: base),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(p1800.syncState, .cached(asOf: base))
        XCTAssertFalse(p1800.canSendMedication)

        // At 1801s -> stale; medication disabled, bathroom remains interactive
        let at1801 = base.addingTimeInterval(1801)
        let p1801 = WatchNightPresentation.make(
            snapshot: snapshot,
            now: at1801,
            link: WatchLinkState(isReachable: false, lastSnapshotReceivedAt: base),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(p1801.syncState, .stale(lastSyncedAt: base))
        XCTAssertFalse(p1801.canSendMedication)
        XCTAssertTrue(p1801.bathroomTile.isInteractive)
    }

    func testUnreachableDisablesMedicationButAllowsBathroom() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let snapshot = makeSnapshot(generatedAt: now, dose1Time: now.addingTimeInterval(-160 * 60))
        let p = WatchNightPresentation.make(
            snapshot: snapshot,
            now: now,
            link: WatchLinkState(isReachable: false, lastSnapshotReceivedAt: now),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertFalse(p.canSendMedication)
        XCTAssertEqual(p.snoozeControl, .hidden)
        XCTAssertEqual(p.skipControl, .hidden)
        XCTAssertTrue(p.bathroomTile.isInteractive)
    }

    func testSessionKeyMismatchAndTimezoneOffsetChange() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let staleSession = makeSnapshot(generatedAt: now, sessionKeyOverride: "2026-12-22")
        let pKeyMismatch = WatchNightPresentation.make(
            snapshot: staleSession,
            now: now,
            link: WatchLinkState(isReachable: true, lastSnapshotReceivedAt: now, refreshedDuringCurrentActivation: true),
            watchTimeZone: utc,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pKeyMismatch.syncState, .stale(lastSyncedAt: now))
        XCTAssertFalse(pKeyMismatch.canSendMedication)

        // Watch moved to Eastern (-300m) while snapshot was UTC (0m)
        let utcSnap = makeSnapshot(generatedAt: now, timeZone: utc)
        let pTzShift = WatchNightPresentation.make(
            snapshot: utcSnap,
            now: now,
            link: WatchLinkState(isReachable: true, lastSnapshotReceivedAt: now, refreshedDuringCurrentActivation: true),
            watchTimeZone: eastern,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(pTzShift.syncState, .timezoneChanged)
        XCTAssertFalse(pTzShift.canSendMedication)
    }

    func testSnapshotRevisionAndPublisherAcceptance() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let rev5 = makeSnapshot(publisherId: publisherA, revision: 5, generatedAt: now)
        let rev4 = makeSnapshot(publisherId: publisherA, revision: 4, generatedAt: now)
        let rev5Dup = makeSnapshot(publisherId: publisherA, revision: 5, generatedAt: now)
        let rev6 = makeSnapshot(publisherId: publisherA, revision: 6, generatedAt: now)
        let newPublisherRev1 = makeSnapshot(publisherId: publisherB, revision: 1, generatedAt: now)

        XCTAssertTrue(WatchSessionSnapshot.shouldAccept(incoming: rev5, over: nil))
        XCTAssertFalse(WatchSessionSnapshot.shouldAccept(incoming: rev4, over: rev5))
        XCTAssertFalse(WatchSessionSnapshot.shouldAccept(incoming: rev5Dup, over: rev5))
        XCTAssertTrue(WatchSessionSnapshot.shouldAccept(incoming: rev6, over: rev5))
        XCTAssertTrue(WatchSessionSnapshot.shouldAccept(incoming: newPublisherRev1, over: rev5))
    }

    func testDSTFallBackNightUsesAbsoluteTimestampsForCountdown() {
        // 2026-11-01 in America/New_York: 2:00 AM EDT falls back to 1:00 AM EST.
        // Dose 1 at 2026-11-01 00:30 EDT (04:30 UTC).
        // 150m later is 07:00 UTC = 02:00 EST (3.5 wall-clock hours? No, 1:30 EDT -> 1:00 EST -> 2:00 EST = 150 real minutes!).
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = eastern
        let dose1 = Date(timeIntervalSince1970: 1_793_507_400) // 2026-11-01 04:30:00 UTC (00:30 EDT)
        let checkTime = dose1.addingTimeInterval(150 * 60)      // 2026-11-01 07:00:00 UTC (02:00 EST)

        let snapshot = makeSnapshot(generatedAt: checkTime, dose1Time: dose1, timeZone: eastern)
        let p = WatchNightPresentation.make(
            snapshot: snapshot,
            now: checkTime,
            link: WatchLinkState(isReachable: true, lastSnapshotReceivedAt: checkTime, refreshedDuringCurrentActivation: true),
            watchTimeZone: eastern,
            queue: WatchPendingQueue(),
            localLastBathroom: nil
        )
        XCTAssertEqual(p.phase, .active)
        XCTAssertEqual(p.opensAt, dose1.addingTimeInterval(150 * 60))
        XCTAssertEqual(p.closesAt, dose1.addingTimeInterval(240 * 60))
        XCTAssertEqual(p.countdownRemainingSeconds ?? -1, 90 * 60, accuracy: 0.001)
    }
}
