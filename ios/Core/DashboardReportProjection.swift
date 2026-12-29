import Foundation

public extension MedicationOccurrencePrecision {
    /// A missing precision field is legitimate in older exports. An explicit unknown
    /// always wins over a clock, including when the CSV and metadata disagree.
    static func reportedDose(metadata: String?, column: String? = nil) -> Self? {
        func precision(_ text: String) -> Self {
            Self(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? .unknown
        }
        let declared: Self? = column.flatMap { $0.isEmpty ? nil : precision($0) }
        guard declared != .unknown, let metadata else { return declared }
        guard let object = try? JSONSerialization.jsonObject(with: Data(metadata.utf8)) as? [String: Any] else {
            return metadata.contains("time_precision") ? .unknown : declared
        }
        guard let field = object["time_precision"] else { return declared }
        guard let text = field as? String else { return .unknown }
        let stored = precision(text)
        if stored == .unknown { return .unknown }
        return declared == .approximate ? .approximate : stored
    }
}

public enum DashboardDoseDayState: String, CaseIterable, Sendable {
    case paired = "Recorded dose pair"
    case approximateTime = "Dose reported with approximate time"
    case timeUnknown = "Dose reported with unknown time"
    case missing = "Missing dose pair"
    case skipped = "Dose 2 explicitly skipped"
    case conflict = "Conflicting records"
}

public struct DashboardDoseSlotPresentation: Equatable, Sendable {
    public let slot: Int
    public let precision: MedicationOccurrencePrecision?
    public let displayValue: String
    public let accessibilityLabel: String
    public var isApproximate: Bool { precision == .approximate }
    public var isUnknown: Bool { precision == .unknown }
}

public struct DashboardReportDoseDay: Identifiable, Sendable {
    public var id: String { treatmentDate }
    public let treatmentDate: String
    public let intervalMinutes: Double?
    public let state: DashboardDoseDayState
    public var status: String { state.rawValue }
    public let dose1At: Date?
    public let dose2At: Date?
    public let sourceRecordIDs: [String]
    public let dose1TimeUnknown: Bool
    public let dose2TimeUnknown: Bool
    public let dose1Precision: MedicationOccurrencePrecision?
    public let dose2Precision: MedicationOccurrencePrecision?
    public var dose1TimeApproximate: Bool { dose1Precision == .approximate }
    public var dose2TimeApproximate: Bool { dose2Precision == .approximate }
    /// Identity on both actual dose rows; never inferred from lifecycle context.
    public let doseSessionID: String?
    init(treatmentDate: String, intervalMinutes: Double?, state: DashboardDoseDayState,
         dose1At: Date?, dose2At: Date?, doseSessionID: String? = nil,
         dose1TimeUnknown: Bool = false, dose2TimeUnknown: Bool = false,
         dose1Precision: MedicationOccurrencePrecision? = nil,
         dose2Precision: MedicationOccurrencePrecision? = nil,
         sourceRecordIDs: [String] = []) {
        let resolvedFirst = dose1Precision ?? (dose1TimeUnknown ? .unknown : (dose1At != nil ? .exact : nil))
        let resolvedSecond = dose2Precision ?? (dose2TimeUnknown ? .unknown : (dose2At != nil ? .exact : nil))
        self.sourceRecordIDs = sourceRecordIDs
        self.dose1Precision = resolvedFirst
        self.dose2Precision = resolvedSecond
        self.dose1TimeUnknown = dose1TimeUnknown || resolvedFirst == .unknown
        self.dose2TimeUnknown = dose2TimeUnknown || resolvedSecond == .unknown
        self.treatmentDate = treatmentDate; self.intervalMinutes = intervalMinutes; self.state = state
        self.dose1At = dose1At; self.dose2At = dose2At; self.doseSessionID = doseSessionID
    }

    public static func formatIntervalMinutes(_ minutes: Double) -> String {
        guard minutes > 0, let value = Int(exactly: minutes.rounded()) else { return "Unavailable" }
        return "\(value / 60)h \(value % 60)m"
    }

    public func doseTimePresentation(slot: Int, timeZone: TimeZone = .current, locale: Locale = .current) -> DashboardDoseSlotPresentation {
        let date = slot == 1 ? dose1At : dose2At
        let precision = slot == 1 ? dose1Precision : dose2Precision
        let unknown = slot == 1 ? dose1TimeUnknown : dose2TimeUnknown
        if unknown || precision == .unknown {
            return .init(
                slot: slot,
                precision: .unknown,
                displayValue: "Taken, time unknown",
                accessibilityLabel: "Dose \(slot): taken, time unknown. Excluded from exact spacing."
            )
        }
        guard let date else {
            return .init(
                slot: slot,
                precision: precision,
                displayValue: "Not available unambiguously",
                accessibilityLabel: "Dose \(slot): not available unambiguously."
            )
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = timeZone
        formatter.locale = locale
        let formatted = formatter.string(from: date)
        if precision == .approximate {
            return .init(
                slot: slot,
                precision: .approximate,
                displayValue: "Approximate · \(formatted)",
                accessibilityLabel: "Dose \(slot): approximate time, \(formatted). Excluded from exact spacing."
            )
        }
        return .init(
            slot: slot,
            precision: precision ?? .exact,
            displayValue: formatted,
            accessibilityLabel: "Dose \(slot): \(formatted), exact time."
        )
    }

    public var chartPointAccessibilityLabel: String? {
        guard state == .paired, let intervalMinutes, intervalMinutes.isFinite, intervalMinutes > 0,
              !dose1TimeApproximate, !dose2TimeApproximate, !dose1TimeUnknown, !dose2TimeUnknown else { return nil }
        return "\(treatmentDate): exact dose spacing \(Self.formatIntervalMinutes(intervalMinutes))"
    }

    public var summaryIntervalLabel: String {
        if state == .paired, let intervalMinutes {
            return Self.formatIntervalMinutes(intervalMinutes)
        }
        switch state {
        case .approximateTime: return "Approximate time"
        case .timeUnknown: return "Time unknown"
        case .skipped: return "Skipped"
        case .paired, .missing, .conflict: return "Not calculable"
        }
    }

    public var detailSpacingHeadline: String {
        if state == .paired, let intervalMinutes {
            return Self.formatIntervalMinutes(intervalMinutes)
        }
        switch state {
        case .approximateTime: return "Excluded from exact spacing (approximate time)"
        case .timeUnknown: return "Excluded from exact spacing (time unknown)"
        case .paired, .missing, .skipped, .conflict: return "Excluded from spacing statistics"
        }
    }

    public var summaryAccessibilityLabel: String {
        if let exactLabel = chartPointAccessibilityLabel {
            return "\(exactLabel). \(status)."
        }
        switch state {
        case .approximateTime, .timeUnknown:
            return "\(treatmentDate): \(status). Excluded from exact spacing."
        case .paired, .missing, .skipped, .conflict:
            return "\(treatmentDate): \(status). \(summaryIntervalLabel)."
        }
    }
}

public struct DashboardReportMedicationEntry: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let amount: String
    public let occurredAt: Date?
    public let recordedAt: Date?
    /// Occurrence calendar date at the saved UTC offset, never the treatment key.
    public let calendarDate: String?
    public let sourceTable: String
    public let timePrecision: String
}

/// Reporting only. Envelope validation is not authentication or source verification.
public struct DashboardReportProjection: Sendable {
    public let sourceID: String
    public let capturedAt: Date
    public let doseDays: [DashboardReportDoseDay]
    public let medications: [DashboardReportMedicationEntry]
    public let doseEventCount: Int
    public let quickLogCount: Int
    public var validDosePairCount: Int {
        doseDays.filter {
            $0.state == .paired && $0.intervalMinutes != nil
                && !$0.dose1TimeApproximate && !$0.dose2TimeApproximate
                && !$0.dose1TimeUnknown && !$0.dose2TimeUnknown
        }.count
    }
    public var unknownMedicationTimeCount: Int { medications.filter { $0.occurredAt == nil }.count }

    public init(snapshot: CloudDashboardSnapshot, now: Date) throws {
        var validator = CloudDashboardCache(accountScope: "projection", sourceID: snapshot.sourceID)
        try validator.accept(snapshot, accountScope: "projection", now: now)
        sourceID = snapshot.sourceID; capturedAt = snapshot.capturedAt
        func rows(_ dataset: DashboardDataset, tables: Set<String>) throws -> [ReportRow] {
            guard let data = snapshot.sections.first(where: { $0.dataset == dataset })?.rows else {
                throw DashboardSnapshotError.incompleteDataset
            }
            let result = try JSONDecoder().decode([ReportRow].self, from: data)
            guard result.allSatisfy({ tables.contains($0.sourceTable) }) else { throw DashboardSnapshotError.invalidPayload }
            return result
        }
        let doses = try rows(.doseEvents, tables: ["dose_events"])
        let sessions = try rows(.sessions, tables: ["sleep_sessions", "current_session"])
        doseEventCount = doses.count
        quickLogCount = try rows(.quickLogs, tables: ["sleep_events"]).count
        var groups: [String: [ReportRow]] = [:]
        var identityDates: [String: Set<String>] = [:]
        var dateIdentities: [String: Set<String>] = [:]
        // Date-only dose rows cannot establish that stored session identities are
        // unique. Include both lifecycle tables without promoting NULL context.
        for row in doses + sessions {
            let key = try row.required("session_date")
            let formatter = Self.dayFormatter()
            guard let date = formatter.date(from: key), formatter.string(from: date) == key else {
                throw DashboardSnapshotError.invalidPayload
            }
            guard row.columns["session_id"].map({ ["null", "text"].contains($0.type) }) ?? true else {
                throw DashboardSnapshotError.invalidPayload
            }
            if row.sourceTable == "dose_events" { groups[key, default: []].append(row) }
            // Legacy date placeholders are not independent session identities.
            if let identity = row.text("session_id"), !identity.isEmpty, identity != key {
                identityDates[identity, default: []].insert(key)
                dateIdentities[key, default: []].insert(identity)
            }
        }
        doseDays = groups.keys.sorted(by: >).map { key in
            let records = groups[key]!
            let first = records.filter { Self.kind($0.text("event_type")) == "dose1" }
            let second = records.filter { Self.kind($0.text("event_type")) == "dose2" }
            let skipped = records.filter { Self.kind($0.text("event_type")) == "skip" }
            let identities = dateIdentities[key, default: []]
            let ids = records.compactMap { $0.text("id") }.filter { !$0.isEmpty }
            var state: DashboardDoseDayState = .missing
            var interval: Double?
            let firstPrecision = first.count == 1 ? first[0].dosePrecision : nil
            let secondPrecision = second.count == 1 ? second[0].dosePrecision : nil
            let unknownFirst = firstPrecision == .unknown
            let unknownSecond = secondPrecision == .unknown
            let approximateFirst = firstPrecision == .approximate
            let approximateSecond = secondPrecision == .approximate
            let invalidOccurrence = (first + second).contains {
                if $0.unknownDoseTime { return false }
                guard let time = Self.timestamp($0.text("timestamp")) else { return true }
                return time > snapshot.capturedAt
            }
            let conflict = invalidOccurrence || first.count > 1 || second.count > 1 || skipped.count > 1
                || (!first.isEmpty && !second.isEmpty && first.first?.text("session_id") != second.first?.text("session_id"))
                || (!second.isEmpty && !skipped.isEmpty) || identities.count > 1
                || identities.contains { identityDates[$0, default: []].count > 1 }
                || Set(ids).count != records.count || records.contains { Self.kind($0.text("event_type")) == nil }
                || records.contains { $0.columns["session_id"].map { !["null", "text"].contains($0.type) } ?? false }
            if conflict { state = .conflict }
            else if !skipped.isEmpty { state = .skipped }
            else if unknownFirst || unknownSecond { state = .timeUnknown }
            else if let a = first.first, let b = second.first {
                if let start = Self.timestamp(a.text("timestamp")), let end = Self.timestamp(b.text("timestamp")),
                   end > start, end <= snapshot.capturedAt {
                    if approximateFirst || approximateSecond {
                        state = .approximateTime
                    } else {
                        interval = end.timeIntervalSince(start) / 60; state = .paired
                    }
                } else { state = .conflict }
            } else if approximateFirst || approximateSecond {
                state = .approximateTime
            }
            return DashboardReportDoseDay(treatmentDate: key, intervalMinutes: interval, state: state,
                dose1At: !conflict && !unknownFirst && first.count == 1 ? Self.timestamp(first[0].text("timestamp")) : nil,
                dose2At: !conflict && !unknownSecond && second.count == 1 ? Self.timestamp(second[0].text("timestamp")) : nil,
                doseSessionID: [.paired, .approximateTime, .timeUnknown].contains(state) ? first.first?.text("session_id").flatMap {
                    !$0.isEmpty && $0 == second.first?.text("session_id") && $0.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) == nil ? $0 : nil
                } : nil,
                dose1TimeUnknown: !conflict && unknownFirst, dose2TimeUnknown: !conflict && unknownSecond,
                dose1Precision: !conflict ? firstPrecision : nil, dose2Precision: !conflict ? secondPrecision : nil,
                sourceRecordIDs: ids)
        }
        var entries: [DashboardReportMedicationEntry] = []
        for row in try rows(.medicationEntries, tables: ["medication_events"]) {
            let id = try row.required("id"), name = try row.required("medication_id")
            guard let occurred = Self.timestamp(row.text("taken_at_utc")), occurred <= now,
                  let amount = row.integer("dose_mg") else { throw DashboardSnapshotError.invalidPayload }
            let minutes = row.integer("local_offset_minutes")
            let offset = minutes.flatMap { (-1080...1080).contains($0) ? Int($0 * 60) : nil }
            entries.append(.init(id: "medication_events:\(id)", name: name,
                amount: "\(amount) \(row.text("dose_unit") ?? "unit unknown")", occurredAt: occurred,
                recordedAt: Self.timestamp(row.text("created_at")), calendarDate: Self.day(occurred, offset),
                sourceTable: row.sourceTable, timePrecision: "legacy recorded time"))
        }
        for row in try rows(.administrations, tables: ["confirmed_medication_administrations"]) {
            let actual = try MedicationPresetExportSnapshot.decodeAdministration(row.required("payload"))
            guard try row.required("id") == actual.id.uuidString, actual.recordedAt <= now else {
                throw DashboardSnapshotError.invalidPayload
            }
            let amount = try actual.totalMilligrams
            entries.append(.init(id: "confirmed_medication_administrations:\(actual.id.uuidString)",
                name: actual.preset.labelName, amount: "\(amount) mg", occurredAt: actual.occurredAt,
                recordedAt: actual.recordedAt, calendarDate: actual.occurredAt.flatMap { Self.day($0, actual.utcOffsetSeconds) },
                sourceTable: row.sourceTable, timePrecision: actual.precision.rawValue))
        }
        guard Set(entries.map(\.id)).count == entries.count else { throw DashboardSnapshotError.invalidPayload }
        medications = entries.sorted {
            if $0.occurredAt != $1.occurredAt { return ($0.occurredAt ?? .distantPast) > ($1.occurredAt ?? .distantPast) }
            return $0.id < $1.id
        }
    }

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian); formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        return formatter
    }
    private static func day(_ date: Date, _ offset: Int?) -> String? {
        guard let offset, let zone = TimeZone(secondsFromGMT: offset) else { return nil }
        let formatter = dayFormatter(); formatter.timeZone = zone
        return formatter.string(from: date)
    }
    private static func timestamp(_ value: String?) -> Date? {
        guard let value else { return nil }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let result = iso.date(from: value) { return result }
        iso.formatOptions = [.withInternetDateTime]
        if let result = iso.date(from: value) { return result }
        let sql = dayFormatter(); sql.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let result = sql.date(from: value), sql.string(from: result) == value else { return nil }
        return result
    }
    private static func kind(_ value: String?) -> String? {
        let key = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_") ?? ""
        if ["dose1", "dose_1", "dose1_taken", "dose_1_taken"].contains(key) { return "dose1" }
        if ["dose2", "dose_2", "dose2_taken", "dose_2_taken", "dose2_early", "dose_2_early",
            "dose2_late", "dose_2_late", "dose_2_(early)", "dose_2_(late)"].contains(key) { return "dose2" }
        if ["dose2_skipped", "dose_2_skipped", "skip", "skipped"].contains(key) { return "skip" }
        return ["extra_dose", "extra_dose_taken", "extra", "dose3", "dose_3", "dose_3_taken",
            "snooze", "dose2_snoozed", "history_correction"].contains(key) ? "other" : nil
    }
}

private struct ReportRow: Decodable {
    let sourceTable: String
    let columns: [String: ReportColumn]
    var dosePrecision: MedicationOccurrencePrecision {
        MedicationOccurrencePrecision.reportedDose(metadata: text("metadata")) ?? .exact
    }
    var unknownDoseTime: Bool { dosePrecision == .unknown }
    func text(_ key: String) -> String? { columns[key]?.type == "text" ? columns[key]?.text : nil }
    func integer(_ key: String) -> Int64? { columns[key]?.type == "integer" ? columns[key]?.integer : nil }
    func required(_ key: String) throws -> String {
        guard let value = text(key), !value.isEmpty else { throw DashboardSnapshotError.invalidPayload }
        return value
    }
}
private struct ReportColumn: Decodable {
    let type: String
    let text: String?
    let integer: Int64?
}
