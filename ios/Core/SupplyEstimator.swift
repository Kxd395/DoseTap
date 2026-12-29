import Foundation

/// Per-night medication dose summary used as read-only input to the supply estimator.
public struct SupplyNightDoseRecord: Equatable {
    public var sessionDay: String
    public var dose1Taken: Bool
    public var dose1Skipped: Bool
    public var dose1AmountMg: Int?
    public var dose1OccurredAt: Date?
    public var dose2Taken: Bool
    public var dose2AmountMg: Int?
    public var dose2OccurredAt: Date?
    public var dose2Skipped: Bool
    public var extraDosesMg: [Int?]

    public init(
        sessionDay: String,
        dose1Taken: Bool = false,
        dose1Skipped: Bool = false,
        dose1AmountMg: Int? = nil,
        dose1OccurredAt: Date? = nil,
        dose2Taken: Bool = false,
        dose2AmountMg: Int? = nil,
        dose2OccurredAt: Date? = nil,
        dose2Skipped: Bool = false,
        extraDosesMg: [Int?] = []
    ) {
        self.sessionDay = sessionDay
        self.dose1Taken = dose1Taken
        self.dose1Skipped = dose1Skipped
        self.dose1AmountMg = dose1AmountMg
        self.dose1OccurredAt = dose1OccurredAt
        self.dose2Taken = dose2Taken
        self.dose2AmountMg = dose2AmountMg
        self.dose2OccurredAt = dose2OccurredAt
        self.dose2Skipped = dose2Skipped
        self.extraDosesMg = extraDosesMg
    }

    public var hasAnyRecord: Bool {
        dose1Taken || dose1Skipped || dose2Taken || dose2Skipped || !extraDosesMg.isEmpty
    }
}

public enum SupplyEstimateStatus: Equatable {
    case available
    case needsCheck
}

public struct SupplyEstimate: Equatable {
    public var status: SupplyEstimateStatus
    public var estimatedOpenBottleMg: Int?
    public var estimatedSealedBottles: Int?
    public var estimatedTotalMg: Int
    public var nightsLeft: Int
    public var openBottleNightsLeft: Int?
    public var firstShortDay: String
    public var callByDay: String
    public var leadDays: Int
    public var isCallDueToday: Bool
    public var isAtLeast: Bool
    public var isStale: Bool
    public var openBottleShouldBeEmpty: Bool
    public var isDeliveryLate: Bool
    public var unloggedNightsAssumedUsed: Int
    public var loggedNightsCounted: Int
    public var lossesSubtractedMg: Int
    public var anchorDay: String?
    public var anchorDate: Date?
    public var anchorDescription: String
    public var missingNotes: [String]
    public var planDose1Mg: Int
    public var planDose2Mg: Int
    public var usesDefaultPlan: Bool

    public var nightlyPlanMg: Int { planDose1Mg + planDose2Mg }
}

/// Pure, deterministic supply estimator (D1: unlogged nights count as used; D2: 7-day default lead).
public enum SupplyEstimateEngine {
    public static let defaultLeadDays = 7
    public static let staleThresholdDays = 14

    public static func estimate(
        supply: SupplyBackup,
        nightRecords: [SupplyNightDoseRecord],
        todayDay: String,
        now: Date,
        leadDays: Int = defaultLeadDays,
        timeZone: TimeZone = .current
    ) -> SupplyEstimate {
        let clampedLead = max(0, min(365, leadDays))
        let currentPlan = supply.activeDosePlan(on: todayDay)
        // Nonoptional result fields stay zero for .needsCheck and never drive a forecast.
        let planD1 = currentPlan?.dose1Mg ?? 0
        let planD2 = currentPlan?.dose2Mg ?? 0
        let usesDefaultPlan = false

        let isDeliveryLate: Bool = {
            guard let wf = supply.refillWorkflow, wf.phase == .deliveryExpected,
                  let expected = wf.expectedDeliveryDay else { return false }
            return expected < todayDay
        }()

        // Determine the latest known anchor: shelf check vs active opening with a known balance.
        let latestCheck = supply.latestShelfCheck
        let activeOpening = supply.activeBottleStart
        let activeOpeningBalance = activeOpening.flatMap { supply.remainingBottleMg($0.id) }

        enum Anchor {
            case shelfCheck(SupplyShelfCheck)
            case opening(SupplyBottleStart, Int)
            case sealedOnly(Int, Date, String)
        }

        let anchor: Anchor? = {
            if let check = latestCheck, let opening = activeOpening, let openingMg = activeOpeningBalance {
                // Quantity entries are recorded in order. Only an explicit balance
                // for this bottle can supersede the shelf check after opening.
                let baseline = supply.quantityEntries?.last {
                    $0.bottleID == opening.id && $0.kind == .baseline && $0.voidedAt == nil
                }
                if max(opening.recordedAt, baseline?.recordedAt ?? opening.recordedAt) > check.recordedAt {
                    return .opening(opening, openingMg)
                }
                return .shelfCheck(check)
            }
            if let check = latestCheck {
                return .shelfCheck(check)
            }
            if let opening = activeOpening, let openingMg = activeOpeningBalance {
                return .opening(opening, openingMg)
            }
            if let sealed = supply.effectiveSealedBottleCount, sealed > 0,
               let lastReceipt = (supply.receipts ?? []).filter({ $0.voidedAt == nil }).max(by: { $0.recordedAt < $1.recordedAt }) {
                return .sealedOnly(sealed, lastReceipt.recordedAt, SupplyCivilDay.dayString(for: lastReceipt.receivedAt, in: timeZone))
            }
            return nil
        }()

        func needsCheck(_ reason: String) -> SupplyEstimate {
            return SupplyEstimate(
                status: .needsCheck,
                estimatedOpenBottleMg: nil,
                estimatedSealedBottles: supply.effectiveSealedBottleCount,
                estimatedTotalMg: 0,
                nightsLeft: 0,
                openBottleNightsLeft: nil,
                firstShortDay: "",
                callByDay: "",
                leadDays: clampedLead,
                isCallDueToday: false,
                isAtLeast: true,
                isStale: false,
                openBottleShouldBeEmpty: false,
                isDeliveryLate: isDeliveryLate,
                unloggedNightsAssumedUsed: 0,
                loggedNightsCounted: 0,
                lossesSubtractedMg: 0,
                anchorDay: nil,
                anchorDate: nil,
                anchorDescription: reason,
                missingNotes: [reason],
                planDose1Mg: planD1,
                planDose2Mg: planD2,
                usesDefaultPlan: usesDefaultPlan
            )
        }

        guard let currentPlan, currentPlan.isValid else { return needsCheck("Enter your prescribed amounts to estimate supply.") }
        guard let anchor else { return needsCheck("Check your supply to start an estimate.") }
        let nightlyCurrent = currentPlan.nightlyTotalMg

        var anchorDay: String
        var anchorDate: Date
        var anchorRecordedAt: Date
        var anchorDescription: String
        var sealedCount: Int?
        var openMg: Int?
        var hasOpenBottle: Bool
        var openIsNotSure = false
        var balanceBottleID: UUID?

        switch anchor {
        case .shelfCheck(let check):
            anchorDay = check.checkedDay
            anchorDate = check.checkedAt
            anchorRecordedAt = check.recordedAt
            anchorDescription = "Supply check on \(check.checkedDay)"
            sealedCount = check.sealedBottleCount
            hasOpenBottle = check.openBottle.hasOpenBottle
            openMg = check.openBottle.knownMg
            openIsNotSure = (check.openBottle == .notSure)
        case .opening(let opening, let startingMg):
            anchorDay = SupplyCivilDay.dosingNightDay(for: opening.openedAt, in: timeZone)
            anchorDate = opening.openedAt
            anchorRecordedAt = opening.recordedAt
            anchorDescription = "Bottle opened on \(anchorDay)"
            sealedCount = supply.effectiveSealedBottleCount
            hasOpenBottle = true
            openMg = startingMg
            balanceBottleID = opening.id
            // This anchor requires a confirmed balance even if the opening level was unknown.
            openIsNotSure = false
        case .sealedOnly(let count, let recDate, let day):
            anchorDay = day
            anchorDate = recDate
            anchorRecordedAt = recDate
            anchorDescription = "Delivery on \(day)"
            sealedCount = count
            hasOpenBottle = false
            openMg = nil
        }

        // Apply post-anchor receipts, openings, and losses cleanly.
        if case .shelfCheck = anchor {
            if let base = sealedCount {
                let added = (supply.receipts ?? [])
                    .filter { $0.voidedAt == nil && $0.recordedAt > anchorRecordedAt }
                    .reduce(0) { $0 + $1.count }
                let openedAfter = supply.bottleStarts
                    .filter { $0.voidedAt == nil && $0.recordedAt > anchorRecordedAt && ($0.receiptID != nil || $0.startingLevel != nil) }
                    .count
                let damagedAfter = supply.activeLosses
                    .filter { $0.kind == .damagedSealedBottle && $0.recordedAt > anchorRecordedAt }
                    .reduce(0) { $0 + $1.bottleCount }
                sealedCount = max(0, base + added - openedAfter - damagedAfter)
            }
            if let newerOpening = supply.bottleStarts
                .filter({ $0.voidedAt == nil && $0.recordedAt > anchorRecordedAt })
                .max(by: { $0.openedAt < $1.openedAt }) {
                hasOpenBottle = true
                if let level = newerOpening.startingLevel {
                    openMg = level.knownMg
                    openIsNotSure = (level == .notSure)
                } else {
                    let balance = supply.remainingBottleMg(newerOpening.id)
                    openMg = balance
                    if balance != nil { balanceBottleID = newerOpening.id }
                    openIsNotSure = balance == nil
                }
                anchorDay = SupplyCivilDay.dosingNightDay(for: newerOpening.openedAt, in: timeZone)
                anchorDate = newerOpening.openedAt
                anchorRecordedAt = newerOpening.recordedAt
                anchorDescription = "Bottle opened on \(anchorDay)"
            }
        }

        var missingNotes: [String] = []
        if openIsNotSure { missingNotes.append("Open bottle amount not sure (excluded from call-by)") }
        if sealedCount == nil { missingNotes.append("Sealed bottle count not sure (excluded from call-by)") }

        if (sealedCount == nil || openIsNotSure) && (sealedCount ?? 0) == 0 && (openMg ?? 0) == 0 {
            return SupplyEstimate(
                status: .needsCheck,
                estimatedOpenBottleMg: nil,
                estimatedSealedBottles: sealedCount,
                estimatedTotalMg: 0,
                nightsLeft: 0,
                openBottleNightsLeft: nil,
                firstShortDay: "",
                callByDay: "",
                leadDays: clampedLead,
                isCallDueToday: false,
                isAtLeast: true,
                isStale: false,
                openBottleShouldBeEmpty: false,
                isDeliveryLate: isDeliveryLate,
                unloggedNightsAssumedUsed: 0,
                loggedNightsCounted: 0,
                lossesSubtractedMg: 0,
                anchorDay: anchorDay,
                anchorDate: anchorDate,
                anchorDescription: anchorDescription,
                missingNotes: missingNotes,
                planDose1Mg: planD1,
                planDose2Mg: planD2,
                usesDefaultPlan: usesDefaultPlan
            )
        }

        // The confirmed balance already excludes prepared amounts. Subtract
        // only additional usage for each night when estimating supply.
        var preparedByNight: [String: Int] = [:]
        if let balanceBottleID {
            let entries = (supply.quantityEntries ?? []).filter { $0.bottleID == balanceBottleID && $0.voidedAt == nil }
            if let index = entries.lastIndex(where: { $0.kind == .baseline }) {
                let baseline = entries[index]
                if baseline.occurredAt > anchorDate || baseline.recordedAt > anchorRecordedAt {
                    anchorDate = baseline.occurredAt
                    anchorRecordedAt = baseline.recordedAt
                    anchorDay = SupplyCivilDay.dosingNightDay(for: anchorDate, in: timeZone)
                    anchorDescription = "Balance confirmed on \(anchorDay)"
                }
                let subsequent = entries.dropFirst(index + 1)
                var resolutions: [UUID: SupplyQuantityEntry] = [:]
                for entry in subsequent {
                    if let preparationID = entry.preparationID { resolutions[preparationID] = entry }
                }
                for prep in subsequent where prep.kind == .preparation {
                    let resolution = resolutions[prep.id]
                    guard resolution?.kind != .discard else { continue }
                    let occurrence = resolution?.dose?.occurredAt ?? prep.occurredAt
                    let night = SupplyCivilDay.dosingNightDay(for: occurrence, in: timeZone)
                    preparedByNight[night, default: 0] += prep.amountMg
                }
            }
        }

        // Subtract non-sealed losses recorded after anchor (or on/after anchorDay), once.
        let spillLossesMg = supply.activeLosses
            .filter { $0.kind != .damagedSealedBottle && $0.recordedAt > anchorRecordedAt }
            .reduce(0) { $0 + $1.amountMg }

        // Index night records by sessionDay.
        let recordsByDay = Dictionary(uniqueKeysWithValues: nightRecords.map { ($0.sessionDay, $0) })

        // Walk night-by-night from anchorDay through todayDay.
        var consumedMg = 0
        var unloggedNights = 0
        var unresolvedPartialNights = 0
        var loggedNights = 0
        let elapsedDays = max(0, SupplyCivilDay.daysBetween(anchorDay, and: todayDay) ?? 0)

        for offset in 0...elapsedDays {
            guard let day = SupplyCivilDay.addDays(offset, to: anchorDay) else { break }
            guard let dayPlan = supply.activeDosePlan(on: day), dayPlan.isValid else {
                return needsCheck("Check supply again. The plan does not cover every night since the last check.")
            }
            let d1Plan = dayPlan.dose1Mg
            let d2Plan = dayPlan.dose2Mg

            var nightUsageMg = 0
            if let record = recordsByDay[day], record.hasAnyRecord {
                loggedNights += 1
                // On the anchor day itself, only deduct doses that occurred at or after the anchor instant
                // (so a bottle opened at 02:30 AM does not subtract the 22:00 Dose 1 poured from the old bottle).
                let isAnchorDay = (day == anchorDay)
                if record.dose1Taken {
                    let countsForAnchor = !isAnchorDay || record.dose1OccurredAt.map { $0 >= anchorDate } ?? true
                    if countsForAnchor { nightUsageMg += record.dose1AmountMg ?? d1Plan }
                }
                if record.dose2Taken {
                    let countsForAnchor = !isAnchorDay || record.dose2OccurredAt.map { $0 >= anchorDate } ?? true
                    if countsForAnchor {
                        guard record.dose2AmountMg != nil || d2Plan > 0 else { return needsCheck("Dose 2 amount unknown.") }
                        nightUsageMg += record.dose2AmountMg ?? d2Plan
                    }
                } else if !record.dose2Skipped && !record.dose1Skipped && day < todayDay && d2Plan > 0 {
                    // S3: completed past night with Dose 1 logged and Dose 2 unresolved -> assume Dose 2 used (errs early).
                    nightUsageMg += d2Plan
                    unresolvedPartialNights += 1
                }
                // Explicit dose1Skipped / dose2Skipped subtracts 0 mg.
                for extra in record.extraDosesMg {
                    guard let extra else { return needsCheck("Extra dose amount unknown.") }
                    nightUsageMg += extra
                }
            } else if day < todayDay {
                // D1: completed night with no record at all -> assume planned doses used (errs early).
                nightUsageMg += (d1Plan + d2Plan)
                unloggedNights += 1
            }
            consumedMg += max(0, nightUsageMg - (preparedByNight[day] ?? 0))
        }
        if unresolvedPartialNights > 0 {
            missingNotes.append("\(unresolvedPartialNights) past night(s) had an unlogged Dose 2 (assumed used)")
        }

        let totalDeductionMg = consumedMg + spillLossesMg
        let openRawRemaining: Int? = openMg.map { $0 - totalDeductionMg }
        let openShouldBeEmpty = hasOpenBottle && (openRawRemaining.map { $0 <= 0 } ?? false)

        let conservativeStartMg = (sealedCount ?? 0) * SupplyQuantity.xywavBottleMg + (openMg ?? 0)
        let remainingTotalMg = max(0, conservativeStartMg - totalDeductionMg)
        let remainingOpenClamped: Int? = openRawRemaining.map { max(0, $0) }

        let nightsLeft = remainingTotalMg / nightlyCurrent
        let openNightsLeft: Int? = remainingOpenClamped.map { $0 / nightlyCurrent }
        let firstShortDay = SupplyCivilDay.addDays(nightsLeft, to: todayDay) ?? todayDay
        let callByDay = SupplyCivilDay.addDays(-clampedLead, to: firstShortDay) ?? todayDay
        let isCallDueToday = callByDay <= todayDay
        let isStale = elapsedDays > staleThresholdDays
        if isStale { missingNotes.append("Last checked over \(staleThresholdDays) days ago") }
        let isAtLeast = openIsNotSure || (sealedCount == nil) || isStale || unloggedNights > 0 || unresolvedPartialNights > 0

        return SupplyEstimate(
            status: .available,
            estimatedOpenBottleMg: remainingOpenClamped,
            estimatedSealedBottles: sealedCount,
            estimatedTotalMg: remainingTotalMg,
            nightsLeft: nightsLeft,
            openBottleNightsLeft: openNightsLeft,
            firstShortDay: firstShortDay,
            callByDay: callByDay,
            leadDays: clampedLead,
            isCallDueToday: isCallDueToday,
            isAtLeast: isAtLeast,
            isStale: isStale,
            openBottleShouldBeEmpty: openShouldBeEmpty,
            isDeliveryLate: isDeliveryLate,
            unloggedNightsAssumedUsed: unloggedNights,
            loggedNightsCounted: loggedNights,
            lossesSubtractedMg: spillLossesMg,
            anchorDay: anchorDay,
            anchorDate: anchorDate,
            anchorDescription: anchorDescription,
            missingNotes: missingNotes,
            planDose1Mg: planD1,
            planDose2Mg: planD2,
            usesDefaultPlan: usesDefaultPlan
        )
    }
}

// MARK: - Pharmacy Call / Refill Workflow Commands (v4)

extension SupplyBackup {
    public mutating func markPharmacyCalled(
        at time: Date,
        expectedDeliveryDay: String? = nil,
        now: Date
    ) throws {
        guard isValid, time.timeIntervalSince1970.isFinite, time <= now,
              expectedDeliveryDay.map(SupplyCivilDay.isValid) ?? true
        else { throw SupplyV4Error.invalid }

        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []
        let nextPhase: SupplyRefillPhase = expectedDeliveryDay != nil ? .deliveryExpected : .called
        var history = candidate.refillWorkflow?.history ?? []
        history.append(SupplyRefillEvent(
            phase: nextPhase,
            action: expectedDeliveryDay != nil ? "called_with_expected_delivery" : "called_pharmacy",
            expectedDeliveryDay: expectedDeliveryDay,
            occurredAt: time
        ))
        candidate.refillWorkflow = SupplyRefillWorkflow(
            phase: nextPhase,
            calledAt: time,
            expectedDeliveryDay: expectedDeliveryDay,
            snoozedUntilDay: nil,
            updatedAt: time,
            history: history
        )
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    public mutating func setExpectedDelivery(day: String, at time: Date, now: Date) throws {
        guard isValid, time.timeIntervalSince1970.isFinite, time <= now,
              SupplyCivilDay.isValid(day)
        else { throw SupplyV4Error.invalid }

        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []
        let calledAt = candidate.refillWorkflow?.calledAt ?? time
        var history = candidate.refillWorkflow?.history ?? []
        history.append(SupplyRefillEvent(
            phase: .deliveryExpected,
            action: "expected_delivery_set",
            expectedDeliveryDay: day,
            occurredAt: time
        ))
        candidate.refillWorkflow = SupplyRefillWorkflow(
            phase: .deliveryExpected,
            calledAt: calledAt,
            expectedDeliveryDay: day,
            snoozedUntilDay: nil,
            updatedAt: time,
            history: history
        )
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    public mutating func snoozeRefillCall(untilDay: String, at time: Date, now: Date) throws {
        guard isValid, time.timeIntervalSince1970.isFinite, time <= now,
              SupplyCivilDay.isValid(untilDay)
        else { throw SupplyV4Error.invalid }

        var candidate = self
        candidate.version = max(version, 4)
        candidate.receipts = receipts ?? []
        var wf = candidate.refillWorkflow ?? SupplyRefillWorkflow(phase: .idle, updatedAt: time)
        wf.snoozedUntilDay = untilDay
        wf.updatedAt = time
        wf.history.append(SupplyRefillEvent(phase: wf.phase, action: "snoozed_tomorrow", occurredAt: time))
        candidate.refillWorkflow = wf
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }

    public mutating func recordDeliveryArrived(
        receiptID: UUID = UUID(),
        count: Int,
        receivedAt: Date,
        recordedAt: Date,
        now: Date
    ) throws {
        var candidate = self
        try candidate.receiveBottles(id: receiptID, count: count, receivedAt: receivedAt, recordedAt: recordedAt, now: now)
        candidate.version = max(candidate.version, 4)
        var history = candidate.refillWorkflow?.history ?? []
        history.append(SupplyRefillEvent(
            phase: .idle,
            action: "delivery_arrived",
            receiptID: receiptID,
            occurredAt: recordedAt
        ))
        candidate.refillWorkflow = SupplyRefillWorkflow(
            phase: .idle,
            calledAt: nil,
            expectedDeliveryDay: nil,
            snoozedUntilDay: nil,
            updatedAt: recordedAt,
            history: history
        )
        guard candidate.isValid else { throw SupplyV4Error.invalid }
        self = candidate
    }
}
