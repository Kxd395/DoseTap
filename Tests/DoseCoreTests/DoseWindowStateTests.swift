import XCTest
@testable import DoseCore

final class DoseWindowStateTests: XCTestCase {
    func makeDate(_ base: Date, addMinutes: Int) -> Date { base.addingTimeInterval(Double(addMinutes) * 60) }

    func test_noDose1() {
        let calc = DoseWindowCalculator(now: { Date() })
        let ctx = calc.context(dose1At: nil, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0)
        XCTAssertEqual(ctx.phase, .noDose1)
        XCTAssertTrue(ctx.errors.contains(.dose1Required))
    }

    func test_beforeWindow() {
        let anchor = Date(); let now = makeDate(anchor, addMinutes: 120)
        let calc = DoseWindowCalculator(now: { now })
        let ctx = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0)
        XCTAssertEqual(ctx.phase, .beforeWindow)
        if case .waitingUntilEarliest(let rem) = ctx.primary { XCTAssert(rem > 0) } else { XCTFail() }
    }

    func test_activeWindowJustOpened() {
        let anchor = Date(); let now = makeDate(anchor, addMinutes: 151)
        let calc = DoseWindowCalculator(now: { now })
        let ctx = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0)
        XCTAssertEqual(ctx.phase, .active)
        XCTAssertEqual(ctx.primary, .takeNow)
    }

    func test_nearClose239Minutes() {
        let anchor = Date(); let now = makeDate(anchor, addMinutes: 239)
        let calc = DoseWindowCalculator(now: { now })
        let ctx = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 1)
        XCTAssertEqual(ctx.phase, .nearClose)
        if case .takeBeforeWindowEnds(let rem) = ctx.primary { XCTAssert(rem <= 60 * 15) } else { XCTFail() }
        if case .snoozeDisabled = ctx.snooze { } else { XCTFail("Snooze should be disabled near close") }
    }

    func test_windowClosedAfter240() {
        let anchor = Date(); let now = makeDate(anchor, addMinutes: 241)
        let calc = DoseWindowCalculator(now: { now })
        let ctx = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0)
        XCTAssertEqual(ctx.phase, .closed)
        XCTAssertTrue(ctx.errors.contains(.windowExceeded))
        // A closed timing phase remains resolvable without becoming a take-now action.
        if case .resolveExpiredRecord(let reason) = ctx.primary {
            XCTAssertTrue(reason.lowercased().contains("unresolved"))
        } else {
            XCTFail("Expected resolveExpiredRecord, got \(ctx.primary)")
        }
    }

    func test_completedTaken() {
        let anchor = Date(); let d2 = makeDate(anchor, addMinutes: 170); let now = makeDate(anchor, addMinutes: 200)
        let calc = DoseWindowCalculator(now: { now })
        let ctx = calc.context(dose1At: anchor, dose2TakenAt: d2, dose2Skipped: false, snoozeCount: 2)
        XCTAssertEqual(ctx.phase, .completed)
        if case .disabled(let r) = ctx.primary { XCTAssertEqual(r, "Completed") } else { XCTFail() }
    }

    func test_snoozeLimitReached() {
        let anchor = Date(); let now = makeDate(anchor, addMinutes: 170); var config = DoseWindowConfig(); config.maxSnoozes = 2
        let calc = DoseWindowCalculator(config: config, now: { now })
        let ctx = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 2)
        if case .snoozeDisabled(let reason) = ctx.snooze { XCTAssert(reason.lowercased().contains("limit")) } else { XCTFail() }
    }

    // MARK: - DOSETAP-129 / P0-01 Unknown Dose 1 & Dose 2 Time States

    func test_unknownDose1Time_staysDistinctAcrossAllNominalBoundaries() {
        let anchor = Date(timeIntervalSince1970: 1_798_063_200)
        for offset in [-30, 0, 120, 149, 150, 180, 225, 240, 241, 300] {
            let now = makeDate(anchor, addMinutes: offset)
            let calc = DoseWindowCalculator(now: { now })
            for suppliedDose1 in [Optional(anchor), nil] {
                let ctx = calc.context(
                    dose1At: suppliedDose1,
                    dose2TakenAt: nil,
                    dose2Skipped: false,
                    snoozeCount: 0,
                    dose1TimeUnknown: true
                )
                XCTAssertEqual(ctx.phase, .dose1TimeUnknown, "Unknown Dose 1 must remain .dose1TimeUnknown at \(offset)m")
                XCTAssertNil(ctx.elapsedSinceDose1)
                XCTAssertNil(ctx.remainingToMax)
                XCTAssertTrue(ctx.errors.isEmpty)
                if case .disabled = ctx.primary { } else { XCTFail("Expected .disabled at \(offset)m, got \(ctx.primary)") }
                if case .snoozeDisabled = ctx.snooze { } else { XCTFail("Expected .snoozeDisabled at \(offset)m") }
                if case .skipDisabled = ctx.skip { } else { XCTFail("Expected .skipDisabled at \(offset)m") }
                XCTAssertFalse(calc.shouldPromptForUnresolvedDose2(dose1At: suppliedDose1, dose2TakenAt: nil, dose2Skipped: false, dose1TimeUnknown: true))
                XCTAssertNil(calc.remainingMinutes(dose1At: suppliedDose1, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0, dose1TimeUnknown: true))
            }
        }
    }

    func test_unknownDose1AndDose2_completedAndFinalizingNeverFabricateElapsed() {
        let anchor = Date(timeIntervalSince1970: 1_798_063_200)
        let now = makeDate(anchor, addMinutes: 300)
        let calc = DoseWindowCalculator(now: { now })

        let bothUnknown = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0, dose1TimeUnknown: true, dose2TimeUnknown: true)
        XCTAssertEqual(bothUnknown.phase, .completed)
        XCTAssertNil(bothUnknown.elapsedSinceDose1)
        XCTAssertNil(bothUnknown.remainingToMax)

        let dose2Unknown = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0, dose1TimeUnknown: false, dose2TimeUnknown: true)
        XCTAssertEqual(dose2Unknown.phase, .completed)

        let finalizing = calc.context(dose1At: anchor, dose2TakenAt: nil, dose2Skipped: false, snoozeCount: 0, wakeFinalAt: now, checkInCompleted: false, dose1TimeUnknown: true)
        XCTAssertEqual(finalizing.phase, .finalizing)
        XCTAssertNil(finalizing.elapsedSinceDose1)
        XCTAssertNil(finalizing.remainingToMax)
    }
}
