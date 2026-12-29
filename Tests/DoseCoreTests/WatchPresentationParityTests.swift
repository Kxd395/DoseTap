import XCTest
@testable import DoseCore

final class WatchPresentationParityTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let publisherId = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!

    func testPresentationMatchesDoseWindowCalculatorAndPolicyAcrossGrid() {
        let dose1 = Date(timeIntervalSince1970: 1_798_063_200) // 2026-12-23 22:00 UTC
        let offsetsMinutes: [Double] = [0, 60, 149.5, 150, 180, 224.9, 225, 239.9, 240, 240.1, 300]
        let snoozeCounts = [0, 1, 2, 3]
        let maxSnoozes = 3

        for offset in offsetsMinutes {
            let now = dose1.addingTimeInterval(offset * 60)
            for snoozeCount in snoozeCounts {
                let expectedContext = DoseWindowCalculator(
                    config: DoseWindowConfig(maxSnoozes: maxSnoozes),
                    now: { now }
                ).context(
                    dose1At: dose1,
                    dose2TakenAt: nil,
                    dose2Skipped: false,
                    snoozeCount: snoozeCount
                )

                let input = DoseRegistrationInput(
                    dose1Time: dose1,
                    dose2Time: nil,
                    dose2Skipped: false,
                    snoozeCount: snoozeCount,
                    windowPhase: expectedContext.phase,
                    surface: .watch
                )
                let policySnooze = DoseRegistrationPolicy.evaluateSnooze(
                    input: input,
                    at: now,
                    config: DoseWindowConfig(maxSnoozes: maxSnoozes)
                )
                let policySkip = DoseRegistrationPolicy.evaluateSkip(input: input, at: now)

                let snapshot = WatchSessionSnapshot(
                    publisherId: publisherId,
                    snapshotRevision: 1,
                    generatedAt: now,
                    phoneSessionKey: sessionKey(for: now, timeZone: utc, rolloverHour: 18),
                    sessionId: "session-grid",
                    sessionDate: "2026-12-23",
                    dose1Recorded: true,
                    dose1Time: dose1,
                    dose1TimeUnknown: false,
                    dose2Time: nil,
                    dose2Skipped: false,
                    snoozeCount: snoozeCount,
                    maxSnoozes: maxSnoozes,
                    snoozeDurationMinutes: 10,
                    targetIntervalMinutes: 165,
                    dose2ReminderEnabled: true,
                    preferredTargetIntervalMinutes: 165,
                    preferredReminderEnabled: true,
                    scheduledAlarmTime: dose1.addingTimeInterval(165 * 60),
                    wakeFinalTime: nil,
                    checkInCompleted: false,
                    timezoneIdentifier: "UTC",
                    timezoneOffsetMinutes: 0,
                    bathroomCount: 0,
                    lastBathroomTime: nil,
                    bathroomCooldownSeconds: 30,
                    sleepEventCooldownSeconds: [:],
                    nightModeActive: false,
                    hapticsEnabled: true,
                    recentNightEvents: [],
                    isSessionBlockedByPriorReview: false,
                    blockedReason: nil,
                    phoneEvaluatedPhase: WatchPhaseCode(expectedContext.phase),
                    recentAcks: []
                )

                let presentation = WatchNightPresentation.make(
                    snapshot: snapshot,
                    now: now,
                    link: WatchLinkState(
                        isReachable: true,
                        companionInstalled: true,
                        lastSnapshotReceivedAt: now,
                        awaitingRefresh: false,
                        refreshedDuringCurrentActivation: true
                    ),
                    watchTimeZone: utc,
                    queue: WatchPendingQueue(),
                    localLastBathroom: nil
                )

                XCTAssertEqual(presentation.phase, expectedContext.phase, "Phase mismatch at offset \(offset)m")
                XCTAssertEqual(presentation.canonicalContext, expectedContext, "Context mismatch at offset \(offset)m")

                if case .allowed = policySnooze {
                    XCTAssertEqual(presentation.snoozeControl, .enabled(durationMinutes: 10), "Snooze should be enabled at offset \(offset)m count \(snoozeCount)")
                } else {
                    if case .enabled = presentation.snoozeControl {
                        XCTFail("Snooze must not be enabled when policy denies at offset \(offset)m count \(snoozeCount)")
                    }
                }

                if case .allowed = policySkip {
                    if case .enabled = presentation.skipControl { } else {
                        XCTFail("Skip should be enabled when policy allows at offset \(offset)m")
                    }
                } else {
                    if case .enabled = presentation.skipControl {
                        XCTFail("Skip must not be enabled when policy denies at offset \(offset)m")
                    }
                }
            }
        }
    }
}
