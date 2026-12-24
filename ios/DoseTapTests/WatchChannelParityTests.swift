import XCTest
@testable import DoseTap
import DoseCore

@MainActor
final class WatchChannelParityTests: XCTestCase {
    func testWatchAndTonightButtonYieldIdenticalPolicyDecisions() {
        let dose1 = Date(timeIntervalSince1970: 1_798_063_200)
        let cases: [(offsetMin: Double, phase: DoseWindowPhase, snoozeCount: Int, dose2: Date?, skipped: Bool)] = [
            (0, .noDose1, 0, nil, false),
            (60, .beforeWindow, 0, nil, false),
            (150, .active, 0, nil, false),
            (180, .active, 3, nil, false),
            (230, .nearClose, 0, nil, false),
            (240, .nearClose, 0, nil, false),
            (245, .closed, 0, nil, false),
            (200, .completed, 0, dose1.addingTimeInterval(170 * 60), false),
            (200, .completed, 0, nil, true)
        ]

        for scenario in cases {
            let now = dose1.addingTimeInterval(scenario.offsetMin * 60)
            let d1: Date? = scenario.phase == .noDose1 ? nil : dose1

            let tonightInput = DoseRegistrationInput(
                dose1Time: d1,
                dose2Time: scenario.dose2,
                dose2Skipped: scenario.skipped,
                snoozeCount: scenario.snoozeCount,
                windowPhase: scenario.phase,
                surface: .tonightButton
            )
            let watchInput = DoseRegistrationInput(
                dose1Time: d1,
                dose2Time: scenario.dose2,
                dose2Skipped: scenario.skipped,
                snoozeCount: scenario.snoozeCount,
                windowPhase: scenario.phase,
                surface: .watch
            )

            XCTAssertEqual(
                DoseRegistrationPolicy.evaluateDose1(input: tonightInput, at: now),
                DoseRegistrationPolicy.evaluateDose1(input: watchInput, at: now)
            )
            XCTAssertEqual(
                DoseRegistrationPolicy.evaluateDose2(input: tonightInput, at: now),
                DoseRegistrationPolicy.evaluateDose2(input: watchInput, at: now)
            )
            XCTAssertEqual(
                DoseRegistrationPolicy.evaluateSnooze(input: tonightInput, at: now),
                DoseRegistrationPolicy.evaluateSnooze(input: watchInput, at: now)
            )
            XCTAssertEqual(
                DoseRegistrationPolicy.evaluateSkip(input: tonightInput, at: now),
                DoseRegistrationPolicy.evaluateSkip(input: watchInput, at: now)
            )
        }
    }
}
