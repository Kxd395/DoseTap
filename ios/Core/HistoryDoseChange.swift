import Foundation

/// A retrospective record change, never an instruction to take medication.
public struct HistoryDoseChange: Equatable, Sendable {
    public static let doseTypes = ["dose1", "dose1_skipped", "dose2", "dose2_skipped", "extra_dose"]
    public let eventType: String
    public let timestamp: Date
    public let replacingEventID: String?
    public let remove: Bool
    public let reason: String

    public init(eventType: String, timestamp: Date, replacingEventID: String? = nil,
                remove: Bool = false, reason: String) {
        self.eventType = eventType
        self.timestamp = timestamp
        self.replacingEventID = replacingEventID
        self.remove = remove
        self.reason = reason
    }

    public func validationError(existing: [StoredDoseEvent], now: Date) -> String? {
        guard Self.doseTypes.contains(eventType) else { return "Choose a supported medication record." }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 500 else {
            return "Explain the entry or correction in 1–500 characters."
        }
        guard now.timeIntervalSince1970.isFinite,
              remove || (timestamp.timeIntervalSince1970.isFinite && timestamp <= now) else {
            return "Enter an actual occurrence time, not a future time."
        }
        if remove, eventType == "dose1", existing.contains(where: { $0.eventType == "snooze" }) {
            return "A snoozed session needs its Dose 1 record. Correct its time instead."
        }
        if let id = replacingEventID {
            guard let original = existing.first(where: { $0.id == id }), Self.doseTypes.contains(original.eventType) else {
                return "The original record changed. Reload before editing."
            }
            let firstOutcomes = ["dose1", "dose1_skipped"]
            let secondOutcomes = ["dose2", "dose2_skipped"]
            let validFirstSwap = firstOutcomes.contains(original.eventType) && firstOutcomes.contains(eventType)
            let validSecondSwap = secondOutcomes.contains(original.eventType) && secondOutcomes.contains(eventType)
            guard original.eventType == eventType || validFirstSwap || validSecondSwap else {
                return "Correct this record's time or outcome; use Edit / Switch Doses to move between Dose 1 and Dose 2."
            }
        } else if remove { return "Select the erroneous record before removing it." }
        var rows = existing.filter { $0.id != replacingEventID && Self.doseTypes.contains($0.eventType) }
        if !remove {
            rows.append(StoredDoseEvent(id: "new", eventType: eventType, timestamp: timestamp, sessionDate: ""))
        }
        let first = rows.filter { $0.eventType == "dose1" || $0.eventType == "dose1_skipped" }
        let second = rows.filter { $0.eventType == "dose2" || $0.eventType == "dose2_skipped" }
        let extras = rows.filter { $0.eventType == "extra_dose" }
        guard first.count <= 1, second.count <= 1 else {
            return "A record already exists. Edit that record instead of adding a duplicate outcome."
        }
        if !second.isEmpty || !extras.isEmpty {
            guard let dose1 = first.first, dose1.eventType == "dose1" else {
                return "Record the actual Dose 1 first; its time cannot be inferred."
            }
            if !Self.hasUnknownTime(dose1) {
                guard second.allSatisfy({ Self.hasUnknownTime($0) || $0.timestamp >= dose1.timestamp }) else { return "Dose 2 cannot precede Dose 1." }
            }
        }
        if !extras.isEmpty {
            guard let dose2 = second.first, dose2.eventType == "dose2" else {
                return "Extra doses require a recorded Dose 1 and Dose 2. Correct dependent records first."
            }
            if !Self.hasUnknownTime(dose2) {
                guard extras.allSatisfy({ Self.hasUnknownTime($0) || $0.timestamp >= dose2.timestamp }) else { return "An extra dose cannot precede Dose 2." }
            }
        }
        return nil
    }

    public func needsTimingWarning(existing: [StoredDoseEvent]) -> Bool {
        guard !remove else { return false }
        if eventType == "extra_dose" { return true }
        if eventType == "dose1_skipped" || eventType == "dose2_skipped" { return false }
        let existingFirst = existing.first(where: { $0.eventType == "dose1" })
        let existingSecond = existing.first(where: { $0.eventType == "dose2" })
        let first: Date? = eventType == "dose1" ? timestamp : (existingFirst.flatMap { Self.hasUnknownTime($0) ? nil : $0.timestamp })
        let second: Date? = eventType == "dose2" ? timestamp : (existingSecond.flatMap { Self.hasUnknownTime($0) ? nil : $0.timestamp })
        guard let first, let second else { return false }
        return MedicationTiming.classify(dose1: first, dose2: second) != .inWindow
    }

    private static func hasUnknownTime(_ event: StoredDoseEvent) -> Bool {
        guard let metadata = event.metadata,
              let object = try? JSONSerialization.jsonObject(with: Data(metadata.utf8)) as? [String: Any] else { return false }
        return (object["time_precision"] as? String) == "unknown"
    }
}

/// Unified atomic edit plan for a treatment night's Dose 1 and Dose 2 records.
/// Supports editing either/both times, moving Dose 1 → Dose 2, swapping Dose 1 ↔ Dose 2,
/// recording unknown-time doses, and marking Dose 1 or Dose 2 skipped in one transaction.
public enum NightDose1State: Equatable, Sendable {
    case unrecorded
    case taken(at: Date, approximate: Bool, amountMg: Int?)
    case takenUnknownTime(amountMg: Int?)
    case skipped

    public var concreteTime: Date? {
        if case .taken(let date, _, _) = self { return date }
        return nil
    }

    public var isTaken: Bool {
        switch self {
        case .taken, .takenUnknownTime: return true
        case .unrecorded, .skipped: return false
        }
    }
}

public enum NightDose2State: Equatable, Sendable {
    case unrecorded
    case taken(at: Date, approximate: Bool, amountMg: Int?)
    case takenUnknownTime(amountMg: Int?)
    case skipped

    public var concreteTime: Date? {
        if case .taken(let date, _, _) = self { return date }
        return nil
    }

    public var isTaken: Bool {
        switch self {
        case .taken, .takenUnknownTime: return true
        case .unrecorded, .skipped: return false
        }
    }
}

public struct NightDoseEditPlan: Equatable, Sendable {
    public let dose1: NightDose1State
    public let dose2: NightDose2State
    public let reason: String
    public let outsideWindowConfirmed: Bool

    public init(
        dose1: NightDose1State,
        dose2: NightDose2State,
        reason: String,
        outsideWindowConfirmed: Bool = false
    ) {
        self.dose1 = dose1
        self.dose2 = dose2
        self.reason = reason
        self.outsideWindowConfirmed = outsideWindowConfirmed
    }

    public var timing: MedicationTiming? {
        guard let first = dose1.concreteTime, let second = dose2.concreteTime else { return nil }
        return MedicationTiming.classify(dose1: first, dose2: second)
    }

    public var needsOutsideWindowConfirmation: Bool {
        guard let timing else { return false }
        return timing == .early || timing == .late
    }

    public func validationError(
        existing: [StoredDoseEvent],
        bounds: ClosedRange<Date>,
        now: Date
    ) -> String? {
        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedReason.isEmpty, trimmedReason.count <= 500 else {
            return "Choose or enter a brief reason (1–500 characters)."
        }
        guard now.timeIntervalSince1970.isFinite else {
            return "Current time is unavailable."
        }
        if let d1 = dose1.concreteTime {
            guard d1.timeIntervalSince1970.isFinite, d1 <= now else {
                return "Dose 1 time cannot be in the future."
            }
            guard bounds.contains(d1) else {
                return "Choose a Dose 1 time within this treatment night."
            }
        }
        if let d2 = dose2.concreteTime {
            guard d2.timeIntervalSince1970.isFinite, d2 <= now else {
                return "Dose 2 time cannot be in the future."
            }
            guard bounds.contains(d2) else {
                return "Choose a Dose 2 time within this treatment night."
            }
        }
        if !dose1.isTaken && dose2 != .unrecorded {
            return "Dose 2 requires Dose 1 to be recorded as taken."
        }
        if let d1 = dose1.concreteTime, let d2 = dose2.concreteTime, d1 >= d2 {
            return "Dose 1 must be earlier than Dose 2. Use Swap if they are reversed."
        }
        let extras = existing.filter { $0.eventType == "extra_dose" }
        if !extras.isEmpty {
            guard dose1.isTaken, dose2.isTaken else {
                return "Remove extra dose records before clearing Dose 1 or Dose 2."
            }
            if let d2 = dose2.concreteTime, extras.contains(where: { $0.timestamp < d2 }) {
                return "Dose 2 cannot be later than a recorded extra dose."
            }
        }
        if !dose1.isTaken, existing.contains(where: { $0.eventType == "snooze" }) {
            return "A snoozed session needs its Dose 1 record. Correct its time instead."
        }
        if needsOutsideWindowConfirmation && !outsideWindowConfirmed {
            return "Confirm the outside-window timing before saving."
        }
        return nil
    }
}
