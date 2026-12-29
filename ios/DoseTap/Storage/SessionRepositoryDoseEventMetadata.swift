import DoseCore
import Foundation

@MainActor
extension SessionRepository {
    func morningDoseEventMetadata(
        eventType: CanonicalDoseEventType, sessionDate: String,
        amountMg: Int? = nil, amountSource: String? = nil,
        reason: String? = nil, reasonNotes: String? = nil,
        isEstimate: Bool = false, timePrecision: String? = nil,
        estimatedTiming: MedicationTiming? = nil
    ) -> String? {
        let existingMetadata = fetchDoseEvents(forSessionDate: sessionDate)
            .first { CanonicalDoseEventType(canonicalizing: $0.eventType) == eventType }?.metadata
        let resolvedPrecision = timePrecision ?? (isEstimate ? "approximate" : nil)
        return doseEventMetadata(
            existingMetadata: existingMetadata, amountMg: amountMg, amountSource: amountSource,
            source: "morning_reconciliation", reason: reason, reasonNotes: reasonNotes,
            estimatedAt: resolvedPrecision != nil ? clock() : nil,
            timePrecision: resolvedPrecision, estimatedTiming: estimatedTiming
        )
    }

    func doseEventMetadata(
        existingMetadata: String? = nil, amountMg: Int?, amountSource: String? = nil,
        source: String?, reason: String? = nil, reasonNotes: String? = nil,
        estimatedAt: Date? = nil, timePrecision: String? = nil,
        estimatedTiming: MedicationTiming? = nil
    ) -> String? {
        var metadata = jsonDictionary(from: existingMetadata)
        if let source { metadata["source"] = source }
        if let amountMg {
            metadata["amount_mg"] = amountMg
            if let amountSource { metadata["amount_source"] = amountSource }
        }
        if let estimatedAt {
            metadata["time_precision"] = timePrecision ?? "approximate"
            metadata["entry_mode"] = "retrospective"
            metadata["surface"] = "morning_check_in"
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            metadata["recorded_at_utc"] = formatter.string(from: estimatedAt)
            if let estimatedTiming {
                metadata["is_early"] = estimatedTiming == .early
                metadata["is_late"] = estimatedTiming == .late
            }
        }
        upsertMetadataString(reason, forKey: "reason", in: &metadata)
        upsertMetadataString(reasonNotes, forKey: "reason_notes", in: &metadata)
        guard !metadata.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: metadata) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func jsonDictionary(from jsonString: String?) -> [String: Any] {
        guard let jsonString, let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private func upsertMetadataString(_ value: String?, forKey key: String, in metadata: inout [String: Any]) {
        guard let value else { metadata.removeValue(forKey: key); return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { metadata.removeValue(forKey: key) } else { metadata[key] = trimmed }
    }
}

extension StoredDoseEvent {
    var timePrecision: String? {
        guard let metadata,
              let value = (try? JSONSerialization.jsonObject(with: Data(metadata.utf8))) as? [String: Any] else { return nil }
        return value["time_precision"] as? String
    }
    var hasApproximateOccurrence: Bool { timePrecision == "approximate" }
    var hasUnknownOccurrenceTime: Bool { timePrecision == "unknown" }
    var hasNonExactOccurrenceTime: Bool { hasApproximateOccurrence || hasUnknownOccurrenceTime }
}

/// Use checked history rows for measurements. Session caches contain ordering timestamps.
struct NightDoseMeasurements {
    let first: DoseCore.StoredDoseEvent?
    let second: DoseCore.StoredDoseEvent?
    let secondSkipped: Bool

    init(_ events: [DoseCore.StoredDoseEvent]) {
        let rows = Dictionary(grouping: events) { CanonicalDoseEventType(canonicalizing: $0.eventType) }
        let firsts = rows[.dose1] ?? []
        let seconds = rows[.dose2] ?? []
        secondSkipped = rows[.dose2Skipped] != nil
        first = firsts.count == 1 && rows[.dose1Skipped] == nil ? firsts.first : nil
        second = seconds.count == 1 && !secondSkipped ? seconds.first : nil
    }

    var exactFirst: Date? { first?.exactOccurrenceTime }
    var exactSecond: Date? { second?.exactOccurrenceTime }
    var completed: Bool { first != nil && second != nil }
}
