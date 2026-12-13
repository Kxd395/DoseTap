import Foundation

/// Pure civil calendar helpers for YYYY-MM-DD treatment dates (no DST drift).
public enum SupplyCivilDay {
    private static var utcGregorian: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    public static func isValid(_ value: String) -> Bool {
        dateComponents(from: value) != nil
    }

    public static func dateComponents(from value: String) -> (year: Int, month: Int, day: Int)? {
        let parts = value.split(separator: "-")
        guard value.count == 10, parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (2000...9999).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        let cal = utcGregorian
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) else { return nil }
        let actual = cal.dateComponents([.year, .month, .day], from: date)
        guard actual.year == y, actual.month == m, actual.day == d else { return nil }
        return (y, m, d)
    }

    public static func string(year: Int, month: Int, day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func dayString(for date: Date, in timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return string(year: c.year ?? 2000, month: c.month ?? 1, day: c.day ?? 1)
    }

    /// Maps an instant to the dosing treatment night (`YYYY-MM-DD`):
    /// - 00:00–05:59 belongs to the night that started the previous evening (aligns with 18:00 rollover).
    /// - 06:00–23:59 belongs to the current calendar day's upcoming/active night.
    public static func dosingNightDay(for date: Date, in timeZone: TimeZone = .current, morningCutoffHour: Int = 6) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let hour = cal.component(.hour, from: date)
        let target: Date
        if hour < morningCutoffHour {
            target = cal.date(byAdding: .day, value: -1, to: date) ?? date
        } else {
            target = date
        }
        return dayString(for: target, in: timeZone)
    }

    public static func addDays(_ offset: Int, to day: String) -> String? {
        guard let (y, m, d) = dateComponents(from: day) else { return nil }
        let cal = utcGregorian
        guard let noon = cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)),
              let shifted = cal.date(byAdding: .day, value: offset, to: noon) else { return nil }
        let c = cal.dateComponents([.year, .month, .day], from: shifted)
        guard let sy = c.year, let sm = c.month, let sd = c.day else { return nil }
        return string(year: sy, month: sm, day: sd)
    }

    public static func daysBetween(_ startDay: String, and endDay: String) -> Int? {
        guard let s = dateComponents(from: startDay), let e = dateComponents(from: endDay) else { return nil }
        let cal = utcGregorian
        guard let d1 = cal.date(from: DateComponents(year: s.year, month: s.month, day: s.day, hour: 12)),
              let d2 = cal.date(from: DateComponents(year: e.year, month: e.month, day: e.day, hour: 12)) else { return nil }
        return cal.dateComponents([.day], from: d1, to: d2).day
    }
}

public enum SupplyOpenBottleLevel: Codable, Equatable {
    case none
    case full
    case threeQuarters
    case half
    case quarter
    case exact(mg: Int)
    case notSure

    public var hasOpenBottle: Bool {
        self != .none
    }

    public var knownMg: Int? {
        switch self {
        case .none, .notSure: return nil
        case .full: return SupplyQuantity.xywavBottleMg
        case .threeQuarters: return 67_500
        case .half: return 45_000
        case .quarter: return 22_500
        case .exact(let mg): return mg
        }
    }

    public var isValid: Bool {
        switch self {
        case .exact(let mg): return (0...SupplyQuantity.xywavBottleMg).contains(mg)
        default: return true
        }
    }

    public var displayLabel: String {
        switch self {
        case .none: return "None"
        case .full: return "Full (90 g)"
        case .threeQuarters: return "About ¾ (67.5 g)"
        case .half: return "About ½ (45 g)"
        case .quarter: return "About ¼ (22.5 g)"
        case .exact(let mg):
            let grams = Double(mg) / 1000.0
            let formatted = grams.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(grams))" : String(format: "%.2f", grams).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            return "\(formatted) g"
        case .notSure: return "Not sure"
        }
    }
}

public struct SupplyShelfCheck: Codable, Equatable, Identifiable {
    public var id: UUID
    public var checkedAt: Date
    public var checkedDay: String
    public var recordedAt: Date
    public var sealedBottleCount: Int?
    public var openBottle: SupplyOpenBottleLevel
    public var openBottleOpenedAt: Date?
    public var voidedAt: Date?

    public init(
        id: UUID = UUID(),
        checkedAt: Date,
        checkedDay: String,
        recordedAt: Date,
        sealedBottleCount: Int?,
        openBottle: SupplyOpenBottleLevel,
        openBottleOpenedAt: Date? = nil,
        voidedAt: Date? = nil
    ) {
        self.id = id
        self.checkedAt = checkedAt
        self.checkedDay = checkedDay
        self.recordedAt = recordedAt
        self.sealedBottleCount = sealedBottleCount
        self.openBottle = openBottle
        self.openBottleOpenedAt = openBottleOpenedAt
        self.voidedAt = voidedAt
    }

    public var isValid: Bool {
        checkedAt.timeIntervalSince1970.isFinite
            && recordedAt.timeIntervalSince1970.isFinite
            && checkedAt <= recordedAt
            && SupplyCivilDay.isValid(checkedDay)
            && (sealedBottleCount.map { (0...100).contains($0) } ?? true)
            && openBottle.isValid
            && (openBottleOpenedAt.map { $0.timeIntervalSince1970.isFinite && $0 <= checkedAt } ?? true)
            && (openBottle != .none || openBottleOpenedAt == nil)
            && (voidedAt.map { $0.timeIntervalSince1970.isFinite && $0 >= recordedAt } ?? true)
    }
}

public struct SupplyDosePlanEntry: Codable, Equatable, Identifiable {
    public var id: UUID
    public var dose1Mg: Int
    public var dose2Mg: Int
    public var effectiveDay: String
    public var recordedAt: Date
    public var voidedAt: Date?

    public init(
        id: UUID = UUID(),
        dose1Mg: Int,
        dose2Mg: Int,
        effectiveDay: String,
        recordedAt: Date,
        voidedAt: Date? = nil
    ) {
        self.id = id
        self.dose1Mg = dose1Mg
        self.dose2Mg = dose2Mg
        self.effectiveDay = effectiveDay
        self.recordedAt = recordedAt
        self.voidedAt = voidedAt
    }

    public var nightlyTotalMg: Int { dose1Mg + dose2Mg }

    public var isValid: Bool {
        (250...9_000).contains(dose1Mg)
            && (0...9_000).contains(dose2Mg)
            && (250...18_000).contains(nightlyTotalMg)
            && SupplyCivilDay.isValid(effectiveDay)
            && recordedAt.timeIntervalSince1970.isFinite
            && (voidedAt.map { $0.timeIntervalSince1970.isFinite && $0 >= recordedAt } ?? true)
    }
}

public enum SupplyLossKind: String, Codable, CaseIterable {
    case damagedSealedBottle
    case bottleSpill
    case discardedMixedDose

    public var title: String {
        switch self {
        case .damagedSealedBottle: return "Damaged sealed bottle"
        case .bottleSpill: return "Spill from bottle"
        case .discardedMixedDose: return "Mixed dose thrown away"
        }
    }
}

public struct SupplyLossEntry: Codable, Equatable, Identifiable {
    public var id: UUID
    public var kind: SupplyLossKind
    public var bottleCount: Int
    public var amountMg: Int
    public var bottleID: UUID?
    public var reason: String
    public var occurredAt: Date
    public var occurredDay: String
    public var recordedAt: Date
    public var voidedAt: Date?

    public init(
        id: UUID = UUID(),
        kind: SupplyLossKind,
        bottleCount: Int = 0,
        amountMg: Int,
        bottleID: UUID? = nil,
        reason: String,
        occurredAt: Date,
        occurredDay: String,
        recordedAt: Date,
        voidedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.bottleCount = bottleCount
        self.amountMg = amountMg
        self.bottleID = bottleID
        self.reason = reason
        self.occurredAt = occurredAt
        self.occurredDay = occurredDay
        self.recordedAt = recordedAt
        self.voidedAt = voidedAt
    }

    public var isValid: Bool {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200,
              occurredAt.timeIntervalSince1970.isFinite,
              recordedAt.timeIntervalSince1970.isFinite,
              occurredAt <= recordedAt,
              SupplyCivilDay.isValid(occurredDay),
              voidedAt.map({ $0.timeIntervalSince1970.isFinite && $0 >= recordedAt }) ?? true
        else { return false }
        switch kind {
        case .damagedSealedBottle:
            return (1...100).contains(bottleCount)
                && amountMg == bottleCount * SupplyQuantity.xywavBottleMg
        case .bottleSpill, .discardedMixedDose:
            return bottleCount == 0
                && (1...SupplyQuantity.xywavBottleMg).contains(amountMg)
        }
    }
}

public struct SupplyOpeningDateCorrection: Codable, Equatable, Identifiable {
    public var id: UUID
    public var bottleID: UUID
    public var previousOpenedAt: Date
    public var correctedOpenedAt: Date
    public var recordedAt: Date

    public init(
        id: UUID = UUID(),
        bottleID: UUID,
        previousOpenedAt: Date,
        correctedOpenedAt: Date,
        recordedAt: Date
    ) {
        self.id = id
        self.bottleID = bottleID
        self.previousOpenedAt = previousOpenedAt
        self.correctedOpenedAt = correctedOpenedAt
        self.recordedAt = recordedAt
    }

    public var isValid: Bool {
        previousOpenedAt.timeIntervalSince1970.isFinite
            && correctedOpenedAt.timeIntervalSince1970.isFinite
            && recordedAt.timeIntervalSince1970.isFinite
            && correctedOpenedAt <= recordedAt
    }
}

public enum SupplyRefillPhase: String, Codable, Equatable {
    case idle
    case called
    case deliveryExpected
}

public struct SupplyRefillEvent: Codable, Equatable, Identifiable {
    public var id: UUID
    public var phase: SupplyRefillPhase
    public var action: String
    public var expectedDeliveryDay: String?
    public var receiptID: UUID?
    public var occurredAt: Date

    public init(
        id: UUID = UUID(),
        phase: SupplyRefillPhase,
        action: String,
        expectedDeliveryDay: String? = nil,
        receiptID: UUID? = nil,
        occurredAt: Date
    ) {
        self.id = id
        self.phase = phase
        self.action = action
        self.expectedDeliveryDay = expectedDeliveryDay
        self.receiptID = receiptID
        self.occurredAt = occurredAt
    }

    public var isValid: Bool {
        !action.isEmpty && action.count <= 100
            && occurredAt.timeIntervalSince1970.isFinite
            && (expectedDeliveryDay.map(SupplyCivilDay.isValid) ?? true)
    }
}

public struct SupplyRefillWorkflow: Codable, Equatable {
    public var phase: SupplyRefillPhase
    public var calledAt: Date?
    public var expectedDeliveryDay: String?
    public var snoozedUntilDay: String?
    public var updatedAt: Date
    public var history: [SupplyRefillEvent]

    public init(
        phase: SupplyRefillPhase = .idle,
        calledAt: Date? = nil,
        expectedDeliveryDay: String? = nil,
        snoozedUntilDay: String? = nil,
        updatedAt: Date,
        history: [SupplyRefillEvent] = []
    ) {
        self.phase = phase
        self.calledAt = calledAt
        self.expectedDeliveryDay = expectedDeliveryDay
        self.snoozedUntilDay = snoozedUntilDay
        self.updatedAt = updatedAt
        self.history = history
    }

    public var isValid: Bool {
        guard updatedAt.timeIntervalSince1970.isFinite,
              calledAt.map({ $0.timeIntervalSince1970.isFinite }) ?? true,
              expectedDeliveryDay.map(SupplyCivilDay.isValid) ?? true,
              snoozedUntilDay.map(SupplyCivilDay.isValid) ?? true,
              history.count <= SupplyBackup.maximumRecordCount,
              Set(history.map(\.id)).count == history.count,
              history.allSatisfy(\.isValid)
        else { return false }
        switch phase {
        case .idle:
            return true
        case .called:
            return calledAt != nil
        case .deliveryExpected:
            return calledAt != nil && expectedDeliveryDay != nil
        }
    }
}

public enum SupplyV4Error: LocalizedError, Equatable {
    case invalid
    case conflict
    case bottleNotFound
    case correctionConflict

    public var errorDescription: String? {
        switch self {
        case .invalid: return "Check the amounts and dates. No supply changes were saved."
        case .conflict: return "This supply record already exists with different details. Reload and try again."
        case .bottleNotFound: return "Could not find that bottle opening."
        case .correctionConflict: return "That date conflicts with another bottle opening or later quantity entry."
        }
    }
}
