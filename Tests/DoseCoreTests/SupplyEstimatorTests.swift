import XCTest
@testable import DoseCore

final class SupplyEstimatorTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let iso = ISO8601DateFormatter()

    func testEstimateRequiresEffectivePlanAndKnownStock() throws {
        let now = try XCTUnwrap(iso.date(from: "2026-07-01T14:00:00Z"))
        var supply = SupplyBackup()
        func estimate(_ day: String) -> SupplyEstimate {
            SupplyEstimateEngine.estimate(supply: supply, nightRecords: [], todayDay: day, now: now, timeZone: utc)
        }
        try supply.startFullXYWAVBottle(id: UUID(), receiptID: nil, openedAt: now, recordedAt: now, now: now)
        let noPlan = estimate("2026-07-01")
        XCTAssertEqual(noPlan.status, .needsCheck)
        XCTAssertFalse(noPlan.isCallDueToday)
        XCTAssertNil(noPlan.openBottleNightsLeft)
        XCTAssertEqual(noPlan.nightlyPlanMg, 0)
        try supply.recordDosePlan(.init(dose1Mg: 3_125, dose2Mg: 0, effectiveDay: "2026-07-02", recordedAt: now), now: now)
        XCTAssertNil(supply.activeDosePlan(on: "2026-07-01"))
        XCTAssertEqual(estimate("2026-07-01").status, .needsCheck)
        XCTAssertEqual(estimate("2026-07-02").status, .needsCheck, "Do not backfill the missing first night")
        try supply.recordShelfCheck(.init(checkedAt: now, checkedDay: "2026-07-01", recordedAt: now,
            sealedBottleCount: 0, openBottle: .notSure),
            plan: .init(dose1Mg: 3_125, dose2Mg: 0, effectiveDay: "2026-07-01", recordedAt: now), now: now)
        XCTAssertEqual(estimate("2026-07-01").status, .needsCheck)
    }

    func testOpeningDoesNotChargeBothPreparationAndOverlappingNightlyUse() throws {
        let start = try XCTUnwrap(iso.date(from: "2026-07-01T22:00:00Z"))
        let prepTime = start.addingTimeInterval(60), doseTime = start.addingTimeInterval(120)
        let bottle = UUID(), receipt = UUID()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        var supply = SupplyBackup()
        try supply.recordDosePlan(.init(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: start), now: start)
        try supply.receiveBottles(id: receipt, count: 1, receivedAt: start, recordedAt: start, now: start)
        try supply.startFullXYWAVBottle(id: bottle, receiptID: receipt, openedAt: start,
            recordedAt: start, now: start, calendar: calendar)
        let prep = SupplyQuantityEntry(id: UUID(), bottleID: bottle, kind: .preparation, amountMg: 4500,
            occurredAt: prepTime, recordedAt: prepTime, reason: "Prepared", preparationID: nil, dose: nil)
        try supply.recordQuantity(prep, now: prepTime)
        let one = SupplyNightDoseRecord(sessionDay: "2026-07-01", dose1Taken: true,
            dose1AmountMg: 4500, dose1OccurredAt: doseTime)
        func remaining(_ records: [SupplyNightDoseRecord], nextDay: Bool = false) -> Int {
            SupplyEstimateEngine.estimate(supply: supply, nightRecords: records,
                todayDay: nextDay ? "2026-07-02" : "2026-07-01",
                now: doseTime.addingTimeInterval(nextDay ? 86400 : 0), timeZone: utc).estimatedTotalMg
        }
        XCTAssertEqual(remaining([]), 85_500)
        XCTAssertEqual(remaining([one]), 85_500)
        XCTAssertEqual(remaining([], nextDay: true), 81_000)
        let dose = SupplyDoseEvidence(eventID: "dose-1", sessionID: "night", eventType: "dose1", occurredAt: doseTime)
        let link = SupplyQuantityEntry(id: UUID(), bottleID: bottle, kind: .doseLink, amountMg: 0,
            occurredAt: doseTime, recordedAt: doseTime, reason: "Linked", preparationID: prep.id, dose: dose)
        try supply.recordQuantity(link, now: doseTime)
        XCTAssertEqual(remaining([one]), 85_500)
        XCTAssertEqual(remaining([one], nextDay: true), 81_000)
        try supply.voidQuantity(id: link.id, at: doseTime, now: doseTime)
        let discarded = SupplyQuantityEntry(id: UUID(), bottleID: bottle, kind: .discard, amountMg: 0,
            occurredAt: doseTime, recordedAt: doseTime, reason: "Discarded", preparationID: prep.id, dose: nil)
        try supply.recordQuantity(discarded, now: doseTime)
        XCTAssertEqual(remaining([one]), 81_000, "A discarded preparation cannot cover a recorded dose")
        XCTAssertEqual(supply.remainingBottleMg(bottle), 85_500)

        try supply.voidQuantity(id: discarded.id, at: doseTime, now: doseTime)
        try supply.voidQuantity(id: prep.id, at: doseTime, now: doseTime)
        XCTAssertEqual(remaining([]), 90_000)
        XCTAssertEqual(remaining([one]), 85_500)
    }

    func testPreparationCannotOffsetOtherNightsAndBalanceCorrectionsResetEstimate() throws {
        let start = try XCTUnwrap(iso.date(from: "2026-07-01T22:00:00Z"))
        let next = start.addingTimeInterval(86400)
        let bottle = UUID(), receipt = UUID()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        var supply = SupplyBackup()
        try supply.recordDosePlan(.init(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: start), now: start)
        try supply.receiveBottles(id: receipt, count: 1, receivedAt: start, recordedAt: start, now: start)
        try supply.startFullXYWAVBottle(id: bottle, receiptID: receipt, openedAt: start,
            recordedAt: start, now: start, calendar: calendar)
        let prep = SupplyQuantityEntry(id: UUID(), bottleID: bottle, kind: .preparation, amountMg: 4500,
            occurredAt: start, recordedAt: start, reason: "Prepared", preparationID: nil, dose: nil)
        try supply.recordQuantity(prep, now: start)
        let skipped = SupplyNightDoseRecord(sessionDay: "2026-07-01", dose1Skipped: true)
        let taken = SupplyNightDoseRecord(sessionDay: "2026-07-02", dose1Taken: true,
            dose1AmountMg: 4500, dose1OccurredAt: next)
        func remaining() -> Int {
            SupplyEstimateEngine.estimate(supply: supply, nightRecords: [skipped, taken],
                todayDay: "2026-07-02", now: next.addingTimeInterval(60), timeZone: utc).estimatedTotalMg
        }
        XCTAssertEqual(remaining(), 81_000)
        let dose = SupplyDoseEvidence(eventID: "dose-1", sessionID: "next", eventType: "dose1", occurredAt: next)
        let link = SupplyQuantityEntry(id: UUID(), bottleID: bottle, kind: .doseLink, amountMg: 0,
            occurredAt: next, recordedAt: next, reason: "Linked", preparationID: prep.id, dose: dose)
        try supply.recordQuantity(link, now: next)
        XCTAssertEqual(remaining(), 85_500)
        let check = SupplyQuantityEntry(id: UUID(), bottleID: bottle, kind: .baseline, amountMg: 70_000,
            occurredAt: next.addingTimeInterval(60), recordedAt: next.addingTimeInterval(60),
            reason: "Balance confirmed", preparationID: nil, dose: nil)
        try supply.recordQuantity(check, now: check.recordedAt)
        XCTAssertEqual(remaining(), 70_000)
    }

    func testLaterActiveBalanceSupersedesShelfAmountButKeepsSealedCountUntilVoided() throws {
        let opened = try XCTUnwrap(iso.date(from: "2026-07-01T14:00:00Z"))
        let checked = try XCTUnwrap(iso.date(from: "2026-07-03T14:00:00Z"))
        let confirmed = try XCTUnwrap(iso.date(from: "2026-07-05T14:00:00Z"))
        let bottle = UUID()
        var supply = SupplyBackup()
        try supply.startFullXYWAVBottle(id: bottle, receiptID: nil, openedAt: opened, recordedAt: opened, now: opened)
        try supply.recordShelfCheck(.init(checkedAt: checked, checkedDay: "2026-07-03", recordedAt: checked,
            sealedBottleCount: 1, openBottle: .half),
            plan: .init(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-03", recordedAt: checked), now: checked)
        let correction = SupplyQuantityEntry(id: UUID(), bottleID: bottle, kind: .baseline, amountMg: 20_000,
            occurredAt: confirmed, recordedAt: confirmed, reason: "Reconciled balance")
        try supply.recordQuantity(correction, now: confirmed)
        func estimate() -> SupplyEstimate {
            SupplyEstimateEngine.estimate(supply: supply, nightRecords: [], todayDay: "2026-07-05",
                now: confirmed, timeZone: utc)
        }
        let result = estimate()
        XCTAssertEqual(result.anchorDate, confirmed)
        XCTAssertEqual(result.estimatedOpenBottleMg, 20_000)
        XCTAssertEqual(result.estimatedSealedBottles, 1)
        XCTAssertEqual(result.estimatedTotalMg, 110_000)
        XCTAssertEqual(result.unloggedNightsAssumedUsed, 0)
        XCTAssertEqual(result.nightsLeft, 12)
        XCTAssertEqual(result.callByDay, "2026-07-10")

        try supply.voidQuantity(id: correction.id, at: confirmed, now: confirmed)
        XCTAssertEqual(estimate().anchorDate, checked)
        XCTAssertEqual(estimate().estimatedOpenBottleMg, 27_000)
        try supply.recordQuantity(.init(id: UUID(), bottleID: bottle, kind: .preparation, amountMg: 4_500,
            occurredAt: confirmed, recordedAt: confirmed, reason: "Prepared"), now: confirmed)
        XCTAssertEqual(estimate().anchorDate, checked, "A preparation is not a balance confirmation")
    }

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

    func testS1S2S3OvernightRolloverBetweenDoseOpeningAndUnresolvedPartialNight() throws {
        // S1: At 00:30 AM on Jul 2, dosingNightDay is still "2026-07-01" so tonight is NOT deducted as past unlogged.
        let halfPastMidnight = iso.date(from: "2026-07-02T00:30:00Z")!
        XCTAssertEqual(SupplyCivilDay.dosingNightDay(for: halfPastMidnight, in: utc), "2026-07-01")
        let morningJul2 = iso.date(from: "2026-07-02T07:00:00Z")!
        XCTAssertEqual(SupplyCivilDay.dosingNightDay(for: morningJul2, in: utc), "2026-07-02")

        // S2: Bottle opened at 02:30 AM on Jul 2 (between Dose 1 at 22:00 Jul 1 and Dose 2 at 02:35 Jul 2)
        // must deduct Dose 2 (4.5 g) and NOT Dose 1 from the previous bottle.
        let openedAt230 = iso.date(from: "2026-07-02T02:30:00Z")!
        let dose1Time = iso.date(from: "2026-07-01T22:00:00Z")!
        let dose2Time = iso.date(from: "2026-07-02T02:35:00Z")!
        var supply = SupplyBackup()
        try supply.recordDosePlan(.init(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: dose1Time), now: dose2Time)
        try supply.startFullXYWAVBottle(id: UUID(), receiptID: nil, openedAt: openedAt230, recordedAt: openedAt230, now: dose2Time)
        let records = [
            SupplyNightDoseRecord(sessionDay: "2026-07-01", dose1Taken: true, dose1OccurredAt: dose1Time, dose2Taken: true, dose2OccurredAt: dose2Time)
        ]
        let s2Est = SupplyEstimateEngine.estimate(
            supply: supply,
            nightRecords: records,
            todayDay: SupplyCivilDay.dosingNightDay(for: morningJul2, in: utc),
            now: morningJul2,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertEqual(s2Est.estimatedOpenBottleMg, 85_500, "Only Dose 2 poured after 02:30 AM should be deducted from the new bottle")

        // S3: Completed past night with Dose 1 logged and Dose 2 unresolved must conservatively assume Dose 2 used.
        let jul1Afternoon = iso.date(from: "2026-07-01T14:00:00Z")!
        var s3Supply = SupplyBackup()
        try s3Supply.recordShelfCheck(
            SupplyShelfCheck(checkedAt: jul1Afternoon, checkedDay: "2026-07-01", recordedAt: jul1Afternoon, sealedBottleCount: 0, openBottle: .full),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: jul1Afternoon),
            now: jul1Afternoon
        )
        let partialRecord = [
            SupplyNightDoseRecord(sessionDay: "2026-07-01", dose1Taken: true, dose2Taken: false, dose2Skipped: false)
        ]
        let s3Est = SupplyEstimateEngine.estimate(
            supply: s3Supply,
            nightRecords: partialRecord,
            todayDay: "2026-07-02",
            now: morningJul2,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertEqual(s3Est.estimatedTotalMg, 81_000, "Unresolved Dose 2 on a completed past night must assume 4.5 g used (errs early)")
        XCTAssertTrue(s3Est.isAtLeast)

        // Explicit Dose 1 skipped (off-medication night) deducts 0 g for both doses!
        let skippedNight = [
            SupplyNightDoseRecord(sessionDay: "2026-07-01", dose1Taken: false, dose1Skipped: true, dose2Taken: false, dose2Skipped: false)
        ]
        let skippedEst = SupplyEstimateEngine.estimate(
            supply: s3Supply,
            nightRecords: skippedNight,
            todayDay: "2026-07-02",
            now: morningJul2,
            leadDays: 7,
            timeZone: utc
        )
        XCTAssertEqual(skippedEst.estimatedTotalMg, 90_000, "Explicit off-medication night must deduct 0 g")
    }
}
