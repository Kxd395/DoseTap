import Foundation

extension SupplyBackup {
    public var latestShelfCheck: SupplyShelfCheck? {
        (shelfChecks ?? [])
            .filter { $0.voidedAt == nil }
            .max { lhs, rhs in
                lhs.checkedAt == rhs.checkedAt ? lhs.recordedAt < rhs.recordedAt : lhs.checkedAt < rhs.checkedAt
            }
    }

    public var currentDosePlan: SupplyDosePlanEntry? {
        (dosePlans ?? [])
            .filter { $0.voidedAt == nil }
            .max { lhs, rhs in
                lhs.effectiveDay == rhs.effectiveDay ? lhs.recordedAt < rhs.recordedAt : lhs.effectiveDay < rhs.effectiveDay
            }
    }

    public func activeDosePlan(on day: String) -> SupplyDosePlanEntry? {
        let active = (dosePlans ?? []).filter { $0.voidedAt == nil }
        guard !active.isEmpty else { return nil }
        let eligible = active.filter { $0.effectiveDay <= day }
        if let match = eligible.max(by: { lhs, rhs in
            lhs.effectiveDay == rhs.effectiveDay ? lhs.recordedAt < rhs.recordedAt : lhs.effectiveDay < rhs.effectiveDay
        }) {
            return match
        }
        return active.min(by: { lhs, rhs in
            lhs.effectiveDay == rhs.effectiveDay ? lhs.recordedAt < rhs.recordedAt : lhs.effectiveDay < rhs.effectiveDay
        })
    }

    public var activeLosses: [SupplyLossEntry] {
        (losses ?? []).filter { $0.voidedAt == nil }
    }

    /// Authoritative sealed-bottle count combining latest shelf check (if any),
    /// subsequent receipts, subsequent openings, and damaged sealed bottles.
    public var effectiveSealedBottleCount: Int? {
        if let check = latestShelfCheck {
            guard let base = check.sealedBottleCount else { return nil }
            let added = (receipts ?? [])
                .filter { $0.voidedAt == nil && $0.recordedAt > check.recordedAt }
                .reduce(0) { $0 + $1.count }
            let opened = bottleStarts
                .filter { $0.voidedAt == nil && $0.recordedAt > check.recordedAt && ($0.receiptID != nil || $0.startingLevel != nil) }
                .count
            let damaged = activeLosses
                .filter { $0.kind == .damagedSealedBottle && $0.recordedAt > check.recordedAt }
                .reduce(0) { $0 + $1.bottleCount }
            return max(0, base + added - opened - damaged)
        }
        guard let tracked = trackedUnopenedBottleCount else { return nil }
        let damaged = activeLosses
            .filter { $0.kind == .damagedSealedBottle }
            .reduce(0) { $0 + $1.bottleCount }
        return max(0, tracked - damaged)
    }

    var v4IsValid: Bool {
        if version < 4 {
            return shelfChecks == nil
                && dosePlans == nil
                && losses == nil
                && openingCorrections == nil
                && refillWorkflow == nil
                && bottleStarts.allSatisfy {
                    $0.startingLevel == nil && $0.previousBottleState == nil && $0.openingDateUnknown == nil
                }
        }
        guard version == 4 else { return false }
        if let shelfChecks {
            guard shelfChecks.count <= Self.maximumRecordCount,
                  Set(shelfChecks.map(\.id)).count == shelfChecks.count,
                  shelfChecks.allSatisfy(\.isValid) else { return false }
        }
        if let dosePlans {
            guard dosePlans.count <= Self.maximumRecordCount,
                  Set(dosePlans.map(\.id)).count == dosePlans.count,
                  dosePlans.allSatisfy(\.isValid) else { return false }
        }
        if let losses {
            guard losses.count <= Self.maximumRecordCount,
                  Set(losses.map(\.id)).count == losses.count,
                  losses.allSatisfy(\.isValid) else { return false }
        }
        if let openingCorrections {
            let bottleIDs = Set(bottleStarts.map(\.id))
            guard openingCorrections.count <= Self.maximumRecordCount,
                  Set(openingCorrections.map(\.id)).count == openingCorrections.count,
                  openingCorrections.allSatisfy({ $0.isValid && bottleIDs.contains($0.bottleID) }) else { return false }
        }
        if let refillWorkflow, !refillWorkflow.isValid {
            return false
        }
        for start in bottleStarts {
            if let level = start.startingLevel, !level.isValid { return false }
            if let prev = start.previousBottleState, !["empty", "some_left", "not_sure"].contains(prev) { return false }
        }
        return true
    }

    /// Records a shelf check ("Check my supply") and optional effective-dated dose plan.
    /// Keeps all prior history and never invents a delivery or subtracts sealed stock for an open bottle.
    public mutating func recordShelfCheck(
        _ check: SupplyShelfCheck,
        plan: SupplyDosePlanEntry? = nil,
        now: Date
    ) throws {
        guard isValid, now.timeIntervalSince1970.isFinite, check.recordedAt <= now, check.isValid else {
            throw SupplyV4Error.invalid
        }
        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []
        var checks = candidate.shelfChecks ?? []
        if let existing = checks.first(where: { $0.id == check.id }) {
            guard existing == check else { throw SupplyV4Error.conflict }
        } else {
            checks.append(check)
        }
        candidate.shelfChecks = checks
        if let plan {
            try candidate.applyDosePlan(plan, now: now)
        }
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    public mutating func recordDosePlan(_ plan: SupplyDosePlanEntry, now: Date) throws {
        guard isValid, now.timeIntervalSince1970.isFinite else { throw SupplyV4Error.invalid }
        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []
        try candidate.applyDosePlan(plan, now: now)
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    private mutating func applyDosePlan(_ plan: SupplyDosePlanEntry, now: Date) throws {
        guard plan.recordedAt <= now, plan.isValid else { throw SupplyV4Error.invalid }
        var plans = dosePlans ?? []
        if let existing = plans.first(where: { $0.id == plan.id }) {
            guard existing == plan else { throw SupplyV4Error.conflict }
        } else {
            plans.append(plan)
        }
        dosePlans = plans
    }

    public mutating func recordLoss(_ loss: SupplyLossEntry, now: Date) throws {
        guard isValid, now.timeIntervalSince1970.isFinite, loss.recordedAt <= now, loss.isValid else {
            throw SupplyV4Error.invalid
        }
        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []
        var list = candidate.losses ?? []
        if let existing = list.first(where: { $0.id == loss.id }) {
            guard existing == loss else { throw SupplyV4Error.conflict }
        } else {
            list.append(loss)
        }
        candidate.losses = list
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    public mutating func voidLoss(id: UUID, at time: Date, now: Date) throws {
        guard isValid, time <= now, let idx = losses?.firstIndex(where: { $0.id == id }) else {
            throw SupplyV4Error.invalid
        }
        if losses?[idx].voidedAt == time { return }
        var candidate = self
        candidate.losses?[idx].voidedAt = time
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    /// Corrects the opening date of any non-voided bottle start while preserving full correction history.
    public mutating func correctOpeningDate(
        correctionID: UUID = UUID(),
        bottleID: UUID,
        newOpenedAt: Date,
        recordedAt: Date,
        now: Date,
        calendar: Calendar = .current
    ) throws {
        guard isValid, now.timeIntervalSince1970.isFinite,
              newOpenedAt.timeIntervalSince1970.isFinite,
              recordedAt.timeIntervalSince1970.isFinite,
              newOpenedAt <= now, recordedAt <= now,
              let index = bottleStarts.firstIndex(where: { $0.id == bottleID && $0.voidedAt == nil })
        else { throw SupplyV4Error.bottleNotFound }

        let existing = bottleStarts[index]
        if existing.openedAt == newOpenedAt { return }

        if let receiptID = existing.receiptID,
           let receipt = receipts?.first(where: { $0.id == receiptID }) {
            guard calendar.startOfDay(for: newOpenedAt) >= calendar.startOfDay(for: receipt.receivedAt) else {
                throw SupplyV4Error.correctionConflict
            }
        }

        if bottleStarts.contains(where: { $0.id != bottleID && $0.voidedAt == nil && $0.openedAt == newOpenedAt }) {
            throw SupplyV4Error.correctionConflict
        }

        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []
        let correction = SupplyOpeningDateCorrection(
            id: correctionID,
            bottleID: bottleID,
            previousOpenedAt: existing.openedAt,
            correctedOpenedAt: newOpenedAt,
            recordedAt: recordedAt
        )
        candidate.bottleStarts[index].openedAt = newOpenedAt
        candidate.bottleStarts[index].openingDateUnknown = false

        if var entries = candidate.quantityEntries {
            for i in entries.indices where entries[i].bottleID == bottleID && entries[i].voidedAt == nil {
                if entries[i].id == bottleID && entries[i].kind == .baseline && entries[i].occurredAt == existing.openedAt {
                    if newOpenedAt <= entries[i].recordedAt {
                        entries[i].occurredAt = newOpenedAt
                    }
                }
            }
            candidate.quantityEntries = entries
        }

        var corrections = candidate.openingCorrections ?? []
        corrections.append(correction)
        candidate.openingCorrections = corrections
        guard candidate.isValid else { throw SupplyV4Error.correctionConflict }
        self = candidate
    }

    /// Flexible v4 bottle opening: supports full, partly-used, or unknown open amounts,
    /// tracks previous-bottle disposition, and never blocks at zero sealed bottles.
    public mutating func startBottleV4(
        id: UUID,
        receiptID: UUID?,
        openedAt: Date,
        recordedAt: Date,
        startingLevel: SupplyOpenBottleLevel,
        previousBottleState: String = "empty",
        openingDateUnknown: Bool = false,
        now: Date,
        calendar: Calendar = .current
    ) throws {
        guard isValid, now.timeIntervalSince1970.isFinite, recordedAt <= now,
              startingLevel.hasOpenBottle, startingLevel.isValid,
              ["empty", "some_left", "not_sure"].contains(previousBottleState)
        else { throw SupplyV4Error.invalid }

        var opening = SupplyBottleStart(id: id, openedAt: openedAt, recordedAt: recordedAt, receiptID: receiptID)
        opening.startingLevel = startingLevel
        opening.previousBottleState = previousBottleState
        opening.openingDateUnknown = openingDateUnknown

        if let prior = bottleStarts.first(where: { $0.id == id }) {
            guard prior == opening else { throw SupplyTrackingError.conflictingIdentity }
            return
        }

        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []

        if let receiptID {
            guard let receipt = candidate.receipts?.first(where: { $0.id == receiptID && $0.voidedAt == nil }),
                  candidate.bottleStarts.filter({ $0.receiptID == receiptID && $0.voidedAt == nil }).count < receipt.count
            else { throw SupplyTrackingError.noStock }
            guard calendar.startOfDay(for: openedAt) >= calendar.startOfDay(for: receipt.receivedAt) else {
                throw SupplyTrackingError.invalid
            }
        }

        candidate.bottleStarts.append(opening)

        if let mg = startingLevel.knownMg {
            let reason = startingLevel == .full
                ? "User confirmed opening a full XYWAV 180 mL bottle"
                : "User confirmed opening a bottle (\(startingLevel.displayLabel))"
            try candidate.recordQuantity(
                SupplyQuantityEntry(
                    id: id,
                    bottleID: id,
                    kind: .baseline,
                    amountMg: mg,
                    occurredAt: openedAt,
                    recordedAt: recordedAt,
                    reason: reason
                ),
                now: now
            )
        }

        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    /// Clears bottle receipts, openings, prepared quantities, shelf checks, losses,
    /// opening corrections, and refill workflow while optionally keeping the saved
    /// order reminder. Never touches medication or sleep history.
    public mutating func resetSupplyInventory(keepReminder: Bool = true) {
        let preservedReminder = keepReminder ? reminder : nil
        self = SupplyBackup(reminder: preservedReminder)
    }
}
