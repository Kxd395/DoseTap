import XCTest
@testable import DoseCore

final class WatchSleepEventSessionPolicyTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let eastern = TimeZone(identifier: "America/New_York")!

    func testRow1FutureTimestampRejected() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: now.addingTimeInterval(301),
            expectedSessionId: "s-1",
            activeSession: WatchSessionBounds(sessionId: "s-1", sessionDate: "2026-12-23", start: now.addingTimeInterval(-3600), end: nil),
            expectedSessionRecord: nil,
            currentSessionKey: "2026-12-23",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(decision, .reject(.futureTimestamp))
    }

    func testRow2TooOldRejected() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: now.addingTimeInterval(-(7 * 86_400 + 1)),
            expectedSessionId: nil,
            activeSession: nil,
            expectedSessionRecord: nil,
            currentSessionKey: "2026-12-23",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(decision, .reject(.tooOld))
    }

    func testRow3OpenSessionWithMatchingExpectedId() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let active = WatchSessionBounds(sessionId: "s-active", sessionDate: "2026-12-23", start: now.addingTimeInterval(-3600), end: nil)
        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: now.addingTimeInterval(-600),
            expectedSessionId: "s-active",
            activeSession: active,
            expectedSessionRecord: nil,
            currentSessionKey: "2026-12-23",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(decision, .activeSession(sessionId: "s-active", sessionDate: "2026-12-23"))
    }

    func testRow4OpenSessionWithNilExpectedIdAndMatchingKey() {
        // 2026-12-24 02:00 UTC belongs to 2026-12-23 session key (after midnight, before 18:00 rollover)
        let occurred = Date(timeIntervalSince1970: 1_798_077_600)
        let now = occurred.addingTimeInterval(1800)
        let active = WatchSessionBounds(sessionId: "s-active", sessionDate: "2026-12-23", start: occurred.addingTimeInterval(-7200), end: nil)
        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: occurred,
            expectedSessionId: nil,
            activeSession: active,
            expectedSessionRecord: nil,
            currentSessionKey: "2026-12-23",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(decision, .activeSession(sessionId: "s-active", sessionDate: "2026-12-23"))
    }

    func testRow5ClosedExpectedSessionWithinBounds() {
        let start = Date(timeIntervalSince1970: 1_798_063_200)
        let end = start.addingTimeInterval(8 * 3600)
        let now = end.addingTimeInterval(3600)
        let closed = WatchSessionBounds(sessionId: "s-closed", sessionDate: "2026-12-23", start: start, end: end)

        // Exact lower bound: start - 1h
        let dStart = WatchSleepEventSessionPolicy.decide(
            occurredAt: start.addingTimeInterval(-3600),
            expectedSessionId: "s-closed",
            activeSession: nil,
            expectedSessionRecord: closed,
            currentSessionKey: "2026-12-24",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(dStart, .closedSession(sessionId: "s-closed", sessionDate: "2026-12-23"))

        // Exact upper bound: end + 5 min
        let dEnd = WatchSleepEventSessionPolicy.decide(
            occurredAt: end.addingTimeInterval(300),
            expectedSessionId: "s-closed",
            activeSession: nil,
            expectedSessionRecord: closed,
            currentSessionKey: "2026-12-24",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(dEnd, .closedSession(sessionId: "s-closed", sessionDate: "2026-12-23"))
    }

    func testRow6ClosedExpectedSessionOutsideBoundsRejected() {
        let start = Date(timeIntervalSince1970: 1_798_063_200)
        let end = start.addingTimeInterval(8 * 3600)
        let now = end.addingTimeInterval(3600)
        let closed = WatchSessionBounds(sessionId: "s-closed", sessionDate: "2026-12-23", start: start, end: end)

        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: end.addingTimeInterval(301),
            expectedSessionId: "s-closed",
            activeSession: nil,
            expectedSessionRecord: closed,
            currentSessionKey: "2026-12-24",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(decision, .reject(.outsideSessionBounds))
    }

    func testRow7DeletedExpectedSessionRejected() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: now.addingTimeInterval(-600),
            expectedSessionId: "s-deleted",
            activeSession: nil,
            expectedSessionRecord: nil,
            currentSessionKey: "2026-12-23",
            now: now,
            timeZone: utc
        )
        XCTAssertEqual(decision, .reject(.sessionNotFound))
    }

    func testRow8CreateCurrentSessionAndRolloverBoundary() {
        // 2026-12-23 18:05:00 UTC -> sessionKey == 2026-12-23
        let afterRollover = Date(timeIntervalSince1970: 1_798_049_100)
        let decisionCreate = WatchSleepEventSessionPolicy.decide(
            occurredAt: afterRollover.addingTimeInterval(-60),
            expectedSessionId: nil,
            activeSession: nil,
            expectedSessionRecord: nil,
            currentSessionKey: "2026-12-23",
            now: afterRollover,
            timeZone: utc
        )
        XCTAssertEqual(decisionCreate, .createCurrentSession(sessionDate: "2026-12-23"))

        // Row 9: occurred at 17:59 UTC (previous key 2026-12-22) delivered after 18:00 rollover with no expected session
        let beforeRollover = Date(timeIntervalSince1970: 1_798_048_740) // 17:59 UTC
        let decisionMismatch = WatchSleepEventSessionPolicy.decide(
            occurredAt: beforeRollover,
            expectedSessionId: nil,
            activeSession: nil,
            expectedSessionRecord: nil,
            currentSessionKey: "2026-12-23",
            now: afterRollover,
            timeZone: utc
        )
        XCTAssertEqual(decisionMismatch, .reject(.noMatchingSession))
    }

    func testTimezoneChangeBetweenCaptureAndDelivery() {
        // Captured at 2026-12-23 23:30 UTC (18:30 EST -> key 2026-12-23 in EST), delivered when phone is in Eastern.
        let occurred = Date(timeIntervalSince1970: 1_798_068_600) // 2026-12-23 23:30 UTC = 18:30 EST
        let now = occurred.addingTimeInterval(1800)
        let active = WatchSessionBounds(sessionId: "s-est", sessionDate: "2026-12-23", start: occurred.addingTimeInterval(-900), end: nil)

        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: occurred,
            expectedSessionId: "s-est",
            activeSession: active,
            expectedSessionRecord: nil,
            currentSessionKey: sessionKey(for: now, timeZone: eastern, rolloverHour: 18),
            now: now,
            timeZone: eastern
        )
        XCTAssertEqual(decision, .activeSession(sessionId: "s-est", sessionDate: "2026-12-23"))
    }
}
