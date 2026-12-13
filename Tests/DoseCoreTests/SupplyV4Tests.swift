import XCTest
@testable import DoseCore

final class SupplyV4Tests: XCTestCase {
    private let utc: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()
    private let t0 = ISO8601DateFormatter().date(from: "2026-07-01T14:00:00Z")!

    func testFirstUseShelfCheckRecordsOpenNotSureAndTwoSealedWithoutInventingDelivery() throws {
        var backup = SupplyBackup()
        let check = SupplyShelfCheck(
            checkedAt: t0,
            checkedDay: "2026-07-01",
            recordedAt: t0,
            sealedBottleCount: 2,
            openBottle: .notSure
        )
        let plan = SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: t0)
        try backup.recordShelfCheck(check, plan: plan, now: t0)

        XCTAssertEqual(backup.version, 4)
        XCTAssertTrue(backup.isValid)
        XCTAssertEqual(backup.effectiveSealedBottleCount, 2)
        XCTAssertEqual(backup.latestShelfCheck?.openBottle, .notSure)
        XCTAssertNil(backup.latestShelfCheck?.openBottle.knownMg)
        XCTAssertEqual(backup.receipts?.count, 0)
        XCTAssertEqual(backup.bottleStarts.count, 0)
        XCTAssertEqual(backup.currentDosePlan?.nightlyTotalMg, 9_000)

        let roundTripped = try JSONDecoder().decode(SupplyBackup.self, from: JSONEncoder().encode(backup))
        XCTAssertEqual(roundTripped, backup)
        XCTAssertTrue(roundTripped.isValid)
    }

    func testShelfCheckRecountCorrectsDriftWithoutInventingOpeningsAndAllowsUnknownSealed() throws {
        var backup = SupplyBackup()
        let r1 = UUID()
        try backup.receiveBottles(id: r1, count: 4, receivedAt: t0, recordedAt: t0, now: t0)
        XCTAssertEqual(backup.effectiveSealedBottleCount, 4)

        // User opened 2 bottles without recording them, then does a shelf check showing 1 sealed + half open.
        let later = t0.addingTimeInterval(10 * 86_400)
        try backup.recordShelfCheck(
            SupplyShelfCheck(checkedAt: later, checkedDay: "2026-07-11", recordedAt: later, sealedBottleCount: 1, openBottle: .half),
            now: later
        )
        XCTAssertEqual(backup.effectiveSealedBottleCount, 1)
        XCTAssertEqual(backup.bottleStarts.count, 0, "Shelf check must not invent fake openings")
        XCTAssertEqual(backup.receipts?.count, 1, "Prior receipt history must remain intact")

        // A later delivery adds onto the shelf-checked sealed count.
        let delivery = later.addingTimeInterval(86_400)
        try backup.receiveBottles(id: UUID(), count: 3, receivedAt: delivery, recordedAt: delivery, now: delivery)
        XCTAssertEqual(backup.effectiveSealedBottleCount, 4)

        // A shelf check with unknown sealed count returns nil.
        let unknown = delivery.addingTimeInterval(86_400)
        try backup.recordShelfCheck(
            SupplyShelfCheck(checkedAt: unknown, checkedDay: "2026-07-13", recordedAt: unknown, sealedBottleCount: nil, openBottle: .quarter),
            now: unknown
        )
        XCTAssertNil(backup.effectiveSealedBottleCount)
    }

    func testEffectiveDatedDosePlanSupportsSingleDoseAndDateLookup() throws {
        var backup = SupplyBackup()
        let p1 = SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: t0)
        let p2 = SupplyDosePlanEntry(dose1Mg: 3_750, dose2Mg: 0, effectiveDay: "2026-07-10", recordedAt: t0.addingTimeInterval(60))
        try backup.recordDosePlan(p1, now: t0)
        try backup.recordDosePlan(p2, now: t0.addingTimeInterval(60))

        XCTAssertEqual(backup.activeDosePlan(on: "2026-07-05")?.nightlyTotalMg, 9_000)
        XCTAssertEqual(backup.activeDosePlan(on: "2026-07-10")?.nightlyTotalMg, 3_750)
        XCTAssertEqual(backup.activeDosePlan(on: "2026-07-10")?.dose2Mg, 0)
        XCTAssertEqual(backup.currentDosePlan?.id, p2.id)

        // Invalid dose plan (0 mg dose 1) fails closed.
        let bad = SupplyDosePlanEntry(dose1Mg: 0, dose2Mg: 4_500, effectiveDay: "2026-07-11", recordedAt: t0.addingTimeInterval(120))
        XCTAssertThrowsError(try backup.recordDosePlan(bad, now: t0.addingTimeInterval(120)))
    }

    func testLossReportingReducesSealedOrAmountAndCanBeVoided() throws {
        var backup = SupplyBackup()
        try backup.recordShelfCheck(
            SupplyShelfCheck(checkedAt: t0, checkedDay: "2026-07-01", recordedAt: t0, sealedBottleCount: 3, openBottle: .full),
            now: t0
        )
        let damaged = SupplyLossEntry(
            kind: .damagedSealedBottle,
            bottleCount: 1,
            amountMg: SupplyQuantity.xywavBottleMg,
            reason: "Dropped",
            occurredAt: t0.addingTimeInterval(60),
            occurredDay: "2026-07-01",
            recordedAt: t0.addingTimeInterval(60)
        )
        try backup.recordLoss(damaged, now: t0.addingTimeInterval(60))
        XCTAssertEqual(backup.effectiveSealedBottleCount, 2)

        let spill = SupplyLossEntry(
            kind: .bottleSpill,
            amountMg: 9_000,
            reason: "Spilled while measuring",
            occurredAt: t0.addingTimeInterval(120),
            occurredDay: "2026-07-01",
            recordedAt: t0.addingTimeInterval(120)
        )
        try backup.recordLoss(spill, now: t0.addingTimeInterval(120))
        XCTAssertEqual(backup.activeLosses.count, 2)

        try backup.voidLoss(id: damaged.id, at: t0.addingTimeInterval(180), now: t0.addingTimeInterval(180))
        XCTAssertEqual(backup.effectiveSealedBottleCount, 3)
        XCTAssertEqual(backup.activeLosses.count, 1)
    }

    func testCorrectOpeningDateRetainsHistoryAndValidatesBounds() throws {
        var backup = SupplyBackup()
        let receipt = UUID(), bottle = UUID()
        let day1 = ISO8601DateFormatter().date(from: "2026-07-01T12:00:00Z")!
        let day2 = ISO8601DateFormatter().date(from: "2026-07-02T22:00:00Z")!
        let day3 = ISO8601DateFormatter().date(from: "2026-07-03T22:00:00Z")!
        try backup.receiveBottles(id: receipt, count: 2, receivedAt: day1, recordedAt: day1, now: day3)
        try backup.startFullXYWAVBottle(id: bottle, receiptID: receipt, openedAt: day3, recordedAt: day3, now: day3, calendar: utc)

        // Move opening earlier to day2.
        try backup.correctOpeningDate(bottleID: bottle, newOpenedAt: day2, recordedAt: day3.addingTimeInterval(60), now: day3.addingTimeInterval(60), calendar: utc)
        XCTAssertEqual(backup.activeBottleStart?.openedAt, day2)
        XCTAssertEqual(backup.openingCorrections?.count, 1)
        XCTAssertEqual(backup.openingCorrections?.first?.previousOpenedAt, day3)
        XCTAssertEqual(backup.openingCorrections?.first?.correctedOpenedAt, day2)
        XCTAssertEqual(backup.remainingBottleMg(bottle), 90_000)

        // Reject moving opening before receipt calendar day.
        let beforeReceipt = ISO8601DateFormatter().date(from: "2026-06-30T22:00:00Z")!
        XCTAssertThrowsError(try backup.correctOpeningDate(bottleID: bottle, newOpenedAt: beforeReceipt, recordedAt: day3.addingTimeInterval(120), now: day3.addingTimeInterval(120), calendar: utc))
    }

    func testFlexibleV4OpeningSupportsPartialAndNotSureLevels() throws {
        var backup = SupplyBackup()
        let b1 = UUID(), b2 = UUID()
        try backup.startBottleV4(
            id: b1,
            receiptID: nil,
            openedAt: t0,
            recordedAt: t0,
            startingLevel: .half,
            previousBottleState: "empty",
            now: t0,
            calendar: utc
        )
        XCTAssertEqual(backup.version, 4)
        XCTAssertEqual(backup.remainingBottleMg(b1), 45_000)

        let t1 = t0.addingTimeInterval(86_400)
        try backup.startBottleV4(
            id: b2,
            receiptID: nil,
            openedAt: t1,
            recordedAt: t1,
            startingLevel: .notSure,
            previousBottleState: "some_left",
            openingDateUnknown: true,
            now: t1,
            calendar: utc
        )
        XCTAssertEqual(backup.activeBottleStart?.id, b2)
        XCTAssertNil(backup.remainingBottleMg(b2))
        XCTAssertEqual(backup.activeBottleStart?.openingDateUnknown, true)
    }

    func testVersionForwardRefusalAndDowngradeRejection() throws {
        var backup = SupplyBackup()
        try backup.recordShelfCheck(
            SupplyShelfCheck(checkedAt: t0, checkedDay: "2026-07-01", recordedAt: t0, sealedBottleCount: 1, openBottle: .full),
            now: t0
        )
        XCTAssertTrue(backup.isValid)

        var downgraded = backup
        downgraded.version = 3
        XCTAssertFalse(downgraded.isValid)

        var future = backup
        future.version = 5
        XCTAssertFalse(future.isValid)
    }

    func testResetSupplyInventoryClearsBottlesAndQuantitiesWhilePreservingReminder() throws {
        var backup = SupplyBackup(reminder: SupplyReminderDocument(
            current: SupplyReminderEntry(year: 2035, month: 12, day: 24, hour: 9, minute: 0)
        ))
        let receipt = UUID(), bottle = UUID()
        try backup.receiveBottles(id: receipt, count: 4, receivedAt: t0, recordedAt: t0, now: t0)
        try backup.startFullXYWAVBottle(id: bottle, receiptID: receipt, openedAt: t0, recordedAt: t0, now: t0, calendar: utc)
        try backup.recordShelfCheck(
            SupplyShelfCheck(checkedAt: t0, checkedDay: "2026-07-01", recordedAt: t0, sealedBottleCount: 2, openBottle: .full),
            plan: SupplyDosePlanEntry(dose1Mg: 4_500, dose2Mg: 4_500, effectiveDay: "2026-07-01", recordedAt: t0),
            now: t0
        )

        let originalReminder = backup.reminder
        backup.resetSupplyInventory(keepReminder: true)
        XCTAssertTrue(backup.isValid)
        XCTAssertEqual(backup.version, 1)
        XCTAssertEqual(backup.reminder, originalReminder)
        XCTAssertTrue(backup.bottleStarts.isEmpty)
        XCTAssertNil(backup.receipts)
        XCTAssertNil(backup.quantityEntries)
        XCTAssertNil(backup.shelfChecks)
        XCTAssertNil(backup.dosePlans)
        XCTAssertNil(backup.losses)
        XCTAssertNil(backup.effectiveSealedBottleCount)

        backup.resetSupplyInventory(keepReminder: false)
        XCTAssertNil(backup.reminder)
        XCTAssertTrue(backup.isValid)
    }
}
