import Foundation

extension StudioWorkbookData {
    static func decodeSupplyState(_ root: SWObject) throws -> SupplyBackup? {
        guard root["supplyStateJSON"] != nil || root["supplyStateEncoding"] != nil else { return nil }
        guard root["supplyStateEncoding"] as? String == "json-date-seconds-since-2001-v1",
              let text = root["supplyStateJSON"] as? String,
              let value = try? JSONDecoder().decode(SupplyBackup.self, from: Data(text.utf8)), value.isValid
        else { throw StudioWorkbookProjectionError.malformedSupply }
        return value
    }

    func bottleSupplySheets() -> [WorkbookSheet] {
        guard let supply = supplyState else { return [] }
        let columns = ["Record type", "Status", "Occurred (UTC)", "Occurred (local)", "Recorded (UTC)",
            "Bottles added", "Record ID", "Linked receipt ID", "Voided (UTC)", "Reminder mode",
            "Entered planning date/time", "Entered timezone", "Lead days", "Enabled", "Handled (UTC)", "Source",
            "Quantity (g)", "Medication volume (mL)", "Bottle opening ID", "Preparation ID", "Dose event ID",
            "Dose session ID", "Dose type", "Dose occurred (UTC)", "Preparation limit (UTC)", "Reason"]
        func date(_ value: Date?) -> WorkbookCell {
            guard let value else { return .blank }
            return SW.validDate(value).map(WorkbookCell.date) ?? .text("Outside Excel date range; see Source Fields")
        }
        func row(_ type: String, _ status: String, _ occurrence: Date?, _ recorded: Date, _ id: UUID) -> [WorkbookCell] {
            var result = [WorkbookCell](repeating: .blank, count: columns.count)
            result[0] = .text(type); result[1] = .text(status); result[2] = date(occurrence)
            result[3] = occurrence.flatMap(SW.validDate).map { timestamps.localCell($0) } ?? date(occurrence)
            result[4] = date(recorded); result[6] = .text(id.uuidString)
            return result
        }
        var rows: [(Date, [WorkbookCell])] = []
        for receipt in supply.receipts ?? [] {
            var cells = row("Unopened stock added", receipt.voidedAt == nil ? "Recorded" : "Voided", receipt.receivedAt, receipt.recordedAt, receipt.id)
            cells[5] = .number(Double(receipt.count)); cells[8] = date(receipt.voidedAt)
            rows.append((receipt.recordedAt, cells))
        }
        for opening in supply.bottleStarts {
            var cells = row("Bottle opened", opening.voidedAt == nil ? "Recorded" : "Voided", opening.openedAt, opening.recordedAt, opening.id)
            cells[7] = SW.text(opening.receiptID?.uuidString); cells[8] = date(opening.voidedAt)
            cells[15] = .text(opening.receiptID == nil ? "Opening without receipt link" : "Linked bottle opening")
            rows.append((opening.recordedAt, cells))
        }
        for entry in supply.quantityEntries ?? [] {
            var cells = row("Quantity: \(entry.kind.rawValue)", entry.voidedAt == nil ? "Recorded" : "Voided",
                            entry.occurredAt, entry.recordedAt, entry.id)
            cells[8] = date(entry.voidedAt)
            cells[15] = .text("XYWAV 0.5 g/mL · supply quantity v1")
            if entry.kind == .baseline || entry.kind == .preparation {
                cells[16] = .number(Double(entry.amountMg) / 1000)
                cells[17] = .number(Double(entry.amountMg) / Double(SupplyQuantity.xywavMgPerML))
            }
            cells[18] = .text(entry.bottleID.uuidString)
            cells[19] = SW.text(entry.preparationID?.uuidString)
            cells[20] = SW.text(entry.dose?.eventID); cells[21] = SW.text(entry.dose?.sessionID)
            cells[22] = SW.text(entry.dose?.eventType); cells[23] = date(entry.dose?.occurredAt)
            if entry.kind == .preparation { cells[24] = date(entry.occurredAt.addingTimeInterval(SupplyQuantity.xywavPreparationLimit)) }
            cells[25] = .text(entry.reason)
            rows.append((entry.recordedAt, cells))
        }
        if let reminder = supply.reminder {
            for entry in reminder.history + [reminder.current] {
                var cells = row("Order reminder", entry.revision == reminder.current.revision ? "Current" : "Previous revision", nil, entry.changedAt, entry.revision)
                cells[9] = .text(entry.mode.rawValue)
                cells[10] = .text(String(format: "%04d-%02d-%02d %02d:%02d", entry.year, entry.month, entry.day, entry.hour, entry.minute))
                cells[11] = SW.text(entry.enteredTimeZoneIdentifier); cells[12] = .number(Double(entry.leadDays))
                cells[13] = .text(entry.enabled ? "true" : "false"); cells[14] = date(entry.handledAt); cells[15] = SW.text(entry.source)
                rows.append((entry.changedAt, cells))
            }
        }
        for check in supply.shelfChecks ?? [] {
            var cells = row("Shelf check", check.voidedAt == nil ? "Recorded" : "Voided", check.checkedAt, check.recordedAt, check.id)
            if let sealed = check.sealedBottleCount { cells[5] = .number(Double(sealed)) }
            cells[8] = date(check.voidedAt)
            cells[15] = .text("Supply v4 · \(check.checkedDay)")
            if let openMg = check.openBottle.knownMg {
                cells[16] = .number(Double(openMg) / 1000)
                cells[17] = .number(Double(openMg) / Double(SupplyQuantity.xywavMgPerML))
            }
            cells[25] = .text("Open bottle: \(check.openBottle.displayLabel)")
            rows.append((check.recordedAt, cells))
        }
        for plan in supply.dosePlans ?? [] {
            var cells = row("Dose plan", plan.voidedAt == nil ? "Recorded" : "Voided", nil, plan.recordedAt, plan.id)
            cells[8] = date(plan.voidedAt)
            cells[10] = .text(plan.effectiveDay)
            cells[15] = .text("Supply v4 dose plan")
            cells[16] = .number(Double(plan.nightlyTotalMg) / 1000)
            cells[25] = .text("Dose 1: \(Double(plan.dose1Mg) / 1000) g · Dose 2: \(Double(plan.dose2Mg) / 1000) g")
            rows.append((plan.recordedAt, cells))
        }
        for loss in supply.losses ?? [] {
            var cells = row("Loss: \(loss.kind.rawValue)", loss.voidedAt == nil ? "Recorded" : "Voided", loss.occurredAt, loss.recordedAt, loss.id)
            if loss.bottleCount > 0 { cells[5] = .number(Double(-loss.bottleCount)) }
            cells[8] = date(loss.voidedAt)
            cells[15] = .text("Supply v4 loss · \(loss.occurredDay)")
            cells[16] = .number(Double(loss.amountMg) / 1000)
            cells[18] = SW.text(loss.bottleID?.uuidString)
            cells[25] = .text(loss.reason)
            rows.append((loss.recordedAt, cells))
        }
        for correction in supply.openingCorrections ?? [] {
            var cells = row("Opening date corrected", "Recorded", correction.correctedOpenedAt, correction.recordedAt, correction.id)
            cells[15] = .text("Supply v4 opening correction")
            cells[18] = .text(correction.bottleID.uuidString)
            cells[25] = .text("Previous: \(ISO8601DateFormatter().string(from: correction.previousOpenedAt))")
            rows.append((correction.recordedAt, cells))
        }
        if let workflow = supply.refillWorkflow {
            for event in workflow.history {
                var cells = row("Refill workflow: \(event.action)", event.phase.rawValue, event.occurredAt, event.occurredAt, event.id)
                cells[7] = SW.text(event.receiptID?.uuidString)
                cells[10] = SW.text(event.expectedDeliveryDay)
                cells[15] = .text("Supply v4 refill workflow")
                rows.append((event.occurredAt, cells))
            }
        }
        let sorted = rows.sorted { a, b in
            a.0 == b.0 ? String(describing: a.1[6]) < String(describing: b.1[6]) : a.0 > b.0
        }.map(\.1)
        return [SW.table("Bottle & Supply", columns, sorted, note: "Reported stock, openings, quantity actions and reminder revisions. Quantity baseline means medication still in the bottle; preparation removes it once. A doseLink allocates an existing dose record and does not create medication or deduct stock again. Its source snapshot may require review after dose corrections. A preparation limit is not proof of safe use or actual disposal. Voided entries remain in history. Inventory contains separate manual snapshots. Full precision and all fields remain under /supplyStateJSON in Source Fields and the Studio ZIP. \(timezoneNote)")]
    }
}
