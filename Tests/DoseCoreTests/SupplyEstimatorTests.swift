import XCTest
@testable import DoseCore

final class SupplyEstimatorTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let iso = ISO8601DateFormatter()

    func testHeroExampleOneBottleZeroSealedAt9gNight() throws {
        let jul1 = iso.date(from: "2026-07-01T14:00:00Z")!
        var supply = SupplyBackup()
        try supply.recordShelfCheck(
            SupplyShelfCheck(checkedAt: jul1, checkedDay: "2026-07-01", recordedAt: jul1, sealedBottleCount: 0, openBottle: .full),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: jul1),
            now: jul1
        )
        let est = SupplyEstimateEngine.estimate(
            supply: supply,
            nightRecords: [],
            todayDay: "2026-07-01",
            now: jul1,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertEqual(est.status, .available)
        XCTAssertEqual(est.estimatedTotalMg, 90_000)
        XCTAssertEqual(est.nightsLeft, 10)
        XCTAssertEqual(est.firstShortDay, "2026-07-11")
        XCTAssertEqual(est.callByDay, "2026-07-04")
        XCTAssertFalse(est.isCallDueToday)
    }

    func testWorkedExampleOneSealedPlus18gOpen() throws {
        let jul1 = iso.date(from: "2026-07-01T14:00:00Z")!
        var supply = SupplyBackup()
        try supply.recordShelfCheck(
            SupplyShelfCheck(checkedAt: jul1, checkedDay: "2026-07-01", recordedAt: jul1, sealedBottleCount: 1, openBottle: .exact(mg: 18_000)),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: jul1),
            now: jul1
        )
        let est = SupplyEstimateEngine.estimate(
            supply: supply,
            nightRecords: [],
            todayDay: "2026-07-01",
            now: jul1,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertEqual(est.nightsLeft, 12)
        XCTAssertEqual(est.firstShortDay, "2026-07-13")
        XCTAssertEqual(est.callByDay, "2026-07-06")
    }

    func testD1UnloggedNightsCountAsUsedWhileExplicitSkipGivesDoseBack() throws {
        let jul1 = iso.date(from: "2026-07-01T14:00:00Z")!
        let jul4 = iso.date(from: "2026-07-04T14:00:00Z")!
        var supply = SupplyBackup()
        try supply.recordShelfCheck(
            SupplyShelfCheck(checkedAt: jul1, checkedDay: "2026-07-01", recordedAt: jul1, sealedBottleCount: 0, openBottle: .full),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: jul1),
            now: jul1
        )
        // Jul 1: logged Dose 1 + Dose 2 skipped -> 4.5 g used
        // Jul 2: NO record -> assumed 9 g used (D1)
        // Jul 3: logged Dose 1 (3 g) + Dose 2 (3 g) -> 6 g used
        // Total deducted: 19.5 g -> 70.5 g remaining -> 7 whole nights left!
        let records = [
            SupplyNightDoseRecord(sessionDay: "2026-07-01", dose1Taken: true, dose2Taken: false, dose2Skipped: true),
            SupplyNightDoseRecord(sessionDay: "2026-07-03", dose1Taken: true, dose1AmountMg: 3_000, dose2Taken: true, dose2AmountMg: 3_000)
        ]
        let est = SupplyEstimateEngine.estimate(
            supply: supply,
            nightRecords: records,
            todayDay: "2026-07-04",
            now: jul4,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertEqual(est.estimatedTotalMg, 70_500)
        XCTAssertEqual(est.nightsLeft, 7)
        XCTAssertEqual(est.unloggedNightsAssumedUsed, 1)
        XCTAssertEqual(est.loggedNightsCounted, 2)
        XCTAssertTrue(est.isAtLeast)
        XCTAssertTrue(est.isCallDueToday) // 7 nights left with 7-day lead -> call due today!
    }

    func testUnknownOpenBottleExcludesOpenFromCallByAndSetsAtLeast() throws {
        let jul1 = iso.date(from: "2026-07-01T14:00:00Z")!
        var supply = SupplyBackup()
        try supply.recordShelfCheck(
            SupplyShelfCheck(checkedAt: jul1, checkedDay: "2026-07-01", recordedAt: jul1, sealedBottleCount: 2, openBottle: .notSure),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: jul1),
            now: jul1
        )
        let est = SupplyEstimateEngine.estimate(
            supply: supply,
            nightRecords: [],
            todayDay: "2026-07-01",
            now: jul1,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertNil(est.estimatedOpenBottleMg)
        XCTAssertEqual(est.estimatedSealedBottles, 2)
        XCTAssertEqual(est.estimatedTotalMg, 180_000)
        XCTAssertEqual(est.nightsLeft, 20)
        XCTAssertTrue(est.isAtLeast)
        XCTAssertFalse(est.missingNotes.isEmpty)
    }

    func testExhaustedOpenBottleTriggersShouldBeEmptyPromptAndStaleAfter14Days() throws {
        let jul1 = iso.date(from: "2026-07-01T14:00:00Z")!
        let jul16 = iso.date(from: "2026-07-16T14:00:00Z")!
        var supply = SupplyBackup()
        try supply.recordShelfCheck(
            SupplyShelfCheck(checkedAt: jul1, checkedDay: "2026-07-01", recordedAt: jul1, sealedBottleCount: 2, openBottle: .full),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: jul1),
            now: jul1
        )
        let est = SupplyEstimateEngine.estimate(
            supply: supply,
            nightRecords: [],
            todayDay: "2026-07-16",
            now: jul16,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertTrue(est.openBottleShouldBeEmpty)
        XCTAssertTrue(est.isStale)
        XCTAssertTrue(est.isAtLeast)
        XCTAssertEqual(est.unloggedNightsAssumedUsed, 15)
        XCTAssertEqual(est.nightsLeft, 15) // 270g - 135g = 135g = 15 nights
    }

    func testLossesAndDeliveriesMoveCallByAndRefillWorkflowTracksLateDelivery() throws {
        let jul1 = iso.date(from: "2026-07-01T14:00:00Z")!
        var supply = SupplyBackup()
        try supply.recordShelfCheck(
            SupplyShelfCheck(checkedAt: jul1, checkedDay: "2026-07-01", recordedAt: jul1, sealedBottleCount: 1, openBottle: .full),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 0, effectiveDay: "2026-07-01", recordedAt: jul1),
            now: jul1
        )
        // Single-dose 4.5g/night: 180g = 40 nights.
        let estBefore = SupplyEstimateEngine.estimate(supply: supply, nightRecords: [], todayDay: "2026-07-01", now: jul1, leadDays: 7, timeZone: utc)
        XCTAssertEqual(estBefore.nightsLeft, 40)

        // Spill 9 g -> 171 g = 38 nights.
        try supply.recordLoss(
            SupplyLossEntry(kind: .bottleSpill, amountMg: 9_000, reason: "Spilled while measuring",
                            occurredAt: jul1.addingTimeInterval(60), occurredDay: "2026-07-01", recordedAt: jul1.addingTimeInterval(60)),
            now: jul1.addingTimeInterval(60)
        )
        let estAfterSpill = SupplyEstimateEngine.estimate(supply: supply, nightRecords: [], todayDay: "2026-07-01", now: jul1.addingTimeInterval(60), leadDays: 7, timeZone: utc)
        XCTAssertEqual(estAfterSpill.nightsLeft, 38)
        XCTAssertEqual(estAfterSpill.lossesSubtractedMg, 9_000)

        // Pharmacy call -> expected delivery Jul 9 -> on Jul 10 it is late -> delivery arrived adds 4 bottles!
        let jul6 = iso.date(from: "2026-07-06T14:00:00Z")!
        try supply.markPharmacyCalled(at: jul6, expectedDeliveryDay: "2026-07-09", now: jul6)
        XCTAssertEqual(supply.refillWorkflow?.phase, .deliveryExpected)
        let jul10 = iso.date(from: "2026-07-10T14:00:00Z")!
        let lateEst = SupplyEstimateEngine.estimate(supply: supply, nightRecords: [], todayDay: "2026-07-10", now: jul10, leadDays: 7, timeZone: utc)
        XCTAssertTrue(lateEst.isDeliveryLate)

        try supply.recordDeliveryArrived(count: 4, receivedAt: jul10, recordedAt: jul10, now: jul10)
        XCTAssertEqual(supply.refillWorkflow?.phase, .idle)
        let arrivedEst = SupplyEstimateEngine.estimate(supply: supply, nightRecords: [], todayDay: "2026-07-10", now: jul10, leadDays: 7, timeZone: utc)
        XCTAssertFalse(arrivedEst.isDeliveryLate)
        XCTAssertEqual(arrivedEst.estimatedSealedBottles, 5)
    }

    func testPinnedTimezoneReminderKeepsEnteredTimezoneDuringTravel() {
        var entry = SupplyReminderEntry(year: 2026, month: 7, day: 6, hour: 9, minute: 0)
        entry.mode = .beforeRunningOut
        entry.timeZonePolicy = "entered-time-zone-v1"
        entry.enteredTimeZoneIdentifier = "America/New_York"
        let la = TimeZone(identifier: "America/Los_Angeles")!
        // 9:00 AM EDT (UTC-4) = 13:00 UTC, regardless of device currently being in LA.
        XCTAssertEqual(entry.fireDate(in: la), iso.date(from: "2026-07-06T13:00:00Z"))
    }
}
