import Foundation
import SQLite3
import DoseCore
import os.log

// MARK: - Dose Event Operations, Undo, and Time Editing

enum CanonicalDoseEventType: String, CaseIterable {
    case dose1 = "dose1"
    case dose1Skipped = "dose1_skipped"
    case dose2 = "dose2"
    case extraDose = "extra_dose"
    case dose2Skipped = "dose2_skipped"
    case snooze = "snooze"
    case historyCorrection = "history_correction"

    init?(canonicalizing rawValue: String) {
        let normalized = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")

        switch normalized {
        case "history_correction": self = .historyCorrection
        case "dose1", "dose_1", "dose1_taken", "dose_1_taken":
            self = .dose1
        case "dose1_skipped", "dose_1_skipped", "no_medication", "no_medication_tonight":
            self = .dose1Skipped
        case "dose2", "dose_2", "dose2_taken", "dose_2_taken",
             "dose2_early", "dose_2_early", "dose2_late", "dose_2_late",
             "dose_2_(early)", "dose_2_(late)":
            self = .dose2
        case "extra_dose", "extra_dose_taken", "extra", "dose3", "dose_3", "dose_3_taken":
            self = .extraDose
        case "dose2_skipped", "dose_2_skipped", "skip", "skipped":
            self = .dose2Skipped
        case "snooze", "dose2_snoozed":
            self = .snooze
        default:
            return nil
        }
    }

    var countsAsTakenDose: Bool {
        switch self {
        case .dose1, .dose2, .extraDose:
            return true
        case .dose1Skipped, .dose2Skipped, .snooze, .historyCorrection:
            return false
        }
    }
}

/// Ephemeral authority over one committed event and the exact ledger revision it produced.
struct MedicationUndo: Equatable {
    let eventID: String
    let sessionId: String
    let sessionDate: String
    let kind: CanonicalDoseEventType
    struct Event: Equatable {
        let id: String
        let eventType: String
        let timestamp: Date
        // Keep all typed values, including corrections, quantity, hazard and provenance.
        let revision: [StoredExportColumn]
    }
    let events: [Event]
    let dose2Diary: Data?
}

struct HistoryRecordSnapshot {
    let sessionId: String
    let sessionDate: String
    let events: [DoseCore.StoredDoseEvent]
    let isNew: Bool

    /// A single timed administration can be relabeled without replacing a second outcome.
    var firstDoseToMove: DoseCore.StoredDoseEvent? {
        let outcomes = events.filter {
            let type = CanonicalDoseEventType(canonicalizing: $0.eventType)
            return type != .snooze && type != .historyCorrection
        }
        guard outcomes.count == 1, let row = outcomes.first,
              CanonicalDoseEventType(canonicalizing: row.eventType) == .dose1,
              !row.hasUnknownOccurrenceTime else { return nil }
        return row
    }
}

extension EventStorage {
    func saveHistorySleepEvent(id: String, eventType: String, timestamp: Date, notes: String,
                               review: HistoryRecordSnapshot, original: StoredSleepEvent?, remove: Bool,
                               confirmed: Bool, recordedAt: Date) -> MedicationMutationResult {
        performMedicationTransaction(operation: .reconcileDoseState, sessionId: review.sessionId,
                                     sessionDate: review.sessionDate, timestamp: timestamp) {
            let current = try historySnapshot(sessionDate: review.sessionDate)
            guard confirmed, EventType.historySleepTypes.contains(eventType), notes.count <= 500,
                  recordedAt.timeIntervalSince1970.isFinite,
                  remove || (timestamp.timeIntervalSince1970.isFinite && timestamp <= recordedAt && sessionDateString(for: timestamp) == review.sessionDate),
                  current.events == review.events,
                  current.sessionId == review.sessionId || (current.isNew && review.isNew) else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Confirm a past sleep event in the selected treatment night. If history changed, reload first.")
            }
            if let original {
                guard id == original.id, let saved = fetchSleepEvents(forSession: review.sessionDate).first(where: { $0.id == id }),
                      saved.timestamp == original.timestamp, saved.eventType == original.eventType,
                      saved.notes == original.notes, saved.colorHex == original.colorHex else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "This event changed. Reload before correcting it.")
                }
            } else if remove {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Select the event to remove.")
            }
            if current.isNew {
                try executeMedicationStatement("INSERT INTO sleep_sessions (session_id, session_date, start_utc, end_utc, terminal_state) VALUES (?, ?, ?, ?, 'history_manual')", at: .insert) { s in
                    sqlite3_bind_text(s, 1, review.sessionId, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 2, review.sessionDate, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 3, isoFormatter.string(from: timestamp), -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 4, isoFormatter.string(from: recordedAt), -1, SQLITE_TRANSIENT)
                }
            }
            if original != nil {
                try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapSleepEvent", recordName: id)
                try executeMedicationStatement("DELETE FROM sleep_events WHERE id = ? AND session_date = ?", at: .delete, requireChanges: true) { s in
                    sqlite3_bind_text(s, 1, id, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 2, review.sessionDate, -1, SQLITE_TRANSIENT)
                }
            }
            if !remove {
                // Updates get a fresh ID so a pending tombstone cannot delete the replacement.
                let newID = original == nil ? id : UUID().uuidString
                let provenance = "Manual history entry; recorded \(isoFormatter.string(from: recordedAt)). \(notes)"
                let color = original.flatMap { EventType($0.eventType).canonicalString == eventType ? $0.colorHex : nil }
                    ?? UserSettingsManager.allAvailableEvents.first { EventType($0.name).canonicalString == eventType }?.colorHex
                    ?? "#888888"
                try executeMedicationStatement("INSERT INTO sleep_events (id, event_type, timestamp, session_date, session_id, notes, color_hex) VALUES (?, ?, ?, ?, ?, ?, ?)", at: .insert) { s in
                    sqlite3_bind_text(s, 1, newID, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 2, eventType, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 3, isoFormatter.string(from: timestamp), -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 4, review.sessionDate, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 5, review.sessionId, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 6, provenance, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 7, color, -1, SQLITE_TRANSIENT)
                }
            }
            if EventType.editsFinalWake(eventType, replacing: original?.eventType) {
                try reconcileOpenWake(editedSessionID: review.sessionId)
            }
        }
    }

    func historySnapshot(sessionDate: String) throws -> HistoryRecordSnapshot {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: sessionDate), formatter.string(from: date) == sessionDate else {
            throw MedicationStorageInjectedFailure(code: .precondition, detail: "Choose a valid treatment night.")
        }
        guard let identity = medicationSessionIdentity(nil, sessionDate: sessionDate) else {
            throw MedicationStorageInjectedFailure(code: .precondition, detail: "This night has conflicting session identities or cannot be read. No record was selected for editing.")
        }
        let rows = try checkedMedicationRows(on: sessionDate, identity: identity).sorted { $0.id < $1.id }
        guard rows.allSatisfy({ $0.sessionId == nil || $0.sessionId == sessionDate || $0.sessionId == identity }) else {
            throw MedicationStorageInjectedFailure(code: .precondition, detail: "Some original records could not be read. Nothing has changed.")
        }
        let sessions: [Bool] = try readExportRows("""
            SELECT 1 FROM sleep_sessions WHERE session_date = ?1
            UNION ALL SELECT 1 FROM current_session WHERE session_date = ?1
            """, binding: sessionDate) { _ in true }
        let isNew = identity == sessionDate && rows.isEmpty && sessions.isEmpty
        return HistoryRecordSnapshot(sessionId: isNew ? UUID().uuidString : identity, sessionDate: sessionDate, events: rows, isNew: isNew)
    }

    func saveHistoryDoseChange(_ change: HistoryDoseChange, review: HistoryRecordSnapshot,
                               confirmed: Bool, warningConfirmed: Bool, recordedAt: Date,
                               bounds: ClosedRange<Date>? = nil) -> MedicationMutationResult {
        performMedicationTransaction(operation: .reconcileDoseState, sessionId: review.sessionId,
                                     sessionDate: review.sessionDate, timestamp: change.timestamp,
                                     dose2Change: ["dose2", "dose2_skipped"].contains(change.eventType)
                                        ? .init(taken: !change.remove && change.eventType == "dose2", recordedAt: recordedAt)
                                        : nil) {
            try requireReadableMedicationRows(sessionId: review.sessionId, sessionDate: review.sessionDate)
            let current = try historySnapshot(sessionDate: review.sessionDate)
            guard confirmed, current.events == review.events,
                  (current.sessionId == review.sessionId || (current.isNew && review.isNew)) else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "History changed or was not confirmed. Reload and review it again.")
            }
            if let error = change.validationError(existing: current.events, now: recordedAt) {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: error)
            }
            guard warningConfirmed || !change.needsTimingWarning(existing: current.events) else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Confirm that this unusual timing accurately records an occurrence already taken.")
            }
            let dose1InNight = sessionDateString(for: change.timestamp) == review.sessionDate
                || (bounds?.contains(change.timestamp) == true)
            guard review.sessionDate <= sessionDateString(for: recordedAt),
                  change.remove || change.eventType != "dose1" || dose1InNight else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Select the treatment night containing the actual Dose 1 time.")
            }
            if review.isNew {
                try executeMedicationStatement("INSERT INTO sleep_sessions (session_id, session_date, start_utc, end_utc, terminal_state) VALUES (?, ?, ?, ?, 'history_manual')", at: .insert) { s in
                    sqlite3_bind_text(s, 1, review.sessionId, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 2, review.sessionDate, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 3, isoFormatter.string(from: change.timestamp), -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 4, isoFormatter.string(from: recordedAt), -1, SQLITE_TRANSIENT)
                }
            }
            var metadata: [String: Any] = [:]
            if let old = current.events.first(where: { $0.id == change.replacingEventID })?.metadata {
                guard let data = old.data(using: .utf8), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Original metadata could not be preserved.")
                }
                metadata = object
            }
            metadata["entry_mode"] = "retrospective"
            metadata["recorded_at_utc"] = isoFormatter.string(from: recordedAt)
            metadata["source"] = "history_user_review"
            metadata["surface"] = "history_editor"
            metadata["reason_notes"] = change.reason
            metadata["removed_from_effective_record"] = change.remove
            metadata.removeValue(forKey: "reason")
            if !change.remove, ["dose1", "dose2", "extra_dose"].contains(change.eventType) {
                // An explicitly entered History time supersedes any prior "unknown" or "approximate" marker.
                metadata.removeValue(forKey: "time_precision")
            }
            if change.remove || change.eventType == "dose2_skipped" || change.eventType == "dose1_skipped" {
                for key in ["amount_mg", "dose_mg", "is_early", "is_late", "time_precision"] { metadata.removeValue(forKey: key) }
            }
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: metadata), as: UTF8.self)
            let original = current.events.first { $0.id == change.replacingEventID }
            let preserved = try correctionMetadata(raw, sessionId: review.sessionId, sessionDate: review.sessionDate,
                                                  eventTypes: original.map { "'\($0.eventType)'" } ?? "''", eventID: original?.id)
            if let id = change.replacingEventID {
                try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapDoseEvent", recordName: id)
                try executeMedicationStatement("DELETE FROM dose_events WHERE id = ?", at: .delete, requireChanges: true) { s in
                    sqlite3_bind_text(s, 1, id, -1, SQLITE_TRANSIENT)
                }
            }
            try executeMedicationStatement("INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata) VALUES (?, ?, ?, ?, ?, ?)", at: .insert) { s in
                sqlite3_bind_text(s, 1, UUID().uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 2, change.remove ? "history_correction" : change.eventType, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 3, isoFormatter.string(from: change.remove ? recordedAt : change.timestamp), -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 4, review.sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 5, review.sessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 6, preserved, -1, SQLITE_TRANSIENT)
            }
            let rows = try checkedMedicationRows(on: review.sessionDate, identity: review.sessionId).filter {
                $0.sessionId == review.sessionId || $0.sessionId == nil || $0.sessionId == review.sessionDate
            }
            let first = rows.first { $0.eventType == "dose1" }
            let second = rows.first { $0.eventType == "dose2" }
            if let first, let second, !first.hasUnknownOccurrenceTime, !second.hasUnknownOccurrenceTime {
                let timing = MedicationTiming.classify(dose1: first.timestamp, dose2: second.timestamp)
                try executeMedicationStatement("UPDATE dose_events SET metadata = json_set(COALESCE(metadata, '{}'), '$.is_early', json(?), '$.is_late', json(?)) WHERE id = ?", at: .update) { s in
                    sqlite3_bind_text(s, 1, timing == .early ? "true" : "false", -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 2, timing == .late ? "true" : "false", -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 3, second.id, -1, SQLITE_TRANSIENT)
                }
            } else if let second {
                try executeMedicationStatement("UPDATE dose_events SET metadata = json_remove(COALESCE(metadata, '{}'), '$.is_early', '$.is_late') WHERE id = ?", at: .update) { s in
                    sqlite3_bind_text(s, 1, second.id, -1, SQLITE_TRANSIENT)
                }
            }
            try executeMedicationStatement("UPDATE current_session SET pending_alarm_event_id = NULL, dose1_time = ?, dose2_time = ?, dose2_skipped = ?, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?", at: .update) { s in
                if let first { sqlite3_bind_text(s, 1, isoFormatter.string(from: first.timestamp), -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(s, 1) }
                if let second { sqlite3_bind_text(s, 2, isoFormatter.string(from: second.timestamp), -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(s, 2) }
                sqlite3_bind_int(s, 3, rows.contains { $0.eventType == "dose2_skipped" } ? 1 : 0)
                sqlite3_bind_text(s, 4, review.sessionId, -1, SQLITE_TRANSIENT)
            }
            if change.eventType == "dose1" || original?.eventType == "dose1" {
                try reconcileOpenWake(editedSessionID: review.sessionId)
            }
        }
    }

    /// Sort anchor for an unknown-time Dose 1 that stays inside the treatment night
    /// (defaulting to 22:00 local, never pre-rollover 16:00 unless Dose 2 itself is earlier).
    func unknownDose1Anchor(sessionDate: String, before upper: Date?, bounds: ClosedRange<Date>) -> Date {
        let preferred = bounds.lowerBound.addingTimeInterval(6 * 3600) // 22:00 on sessionDate
        var candidate = min(bounds.upperBound, preferred)
        if let upper {
            candidate = min(candidate, upper.addingTimeInterval(-60))
        }
        return max(bounds.lowerBound, candidate)
    }

    /// Both administrations and the live snapshot change in one reviewed transaction.
    func correctMorningDoseOrder(review: HistoryRecordSnapshot, firstTime: Date?, bounds: ClosedRange<Date>,
                                 recordedAt: Date, outsideWindowConfirmed: Bool,
                                 secondTime: Date? = nil,
                                 surface: String = "morning_check_in",
                                 source: String = "morning_reconciliation") -> MedicationMutationResult {
        performMedicationTransaction(operation: .reconcileDoseState, sessionId: review.sessionId,
                                     sessionDate: review.sessionDate, timestamp: recordedAt,
                                     dose2Change: .init(taken: true, recordedAt: recordedAt)) {
            let current = try historySnapshot(sessionDate: review.sessionDate)
            guard current.sessionId == review.sessionId, current.events == review.events,
                  let original = current.firstDoseToMove else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "The dose records changed. Close this correction and review the night again.")
            }
            let snapshot = loadCurrentSessionState()
            guard !snapshot.readFailed else { throw MedicationReadError.incomplete }
            if snapshot.sessionId == review.sessionId, snapshot.sessionEnd == nil {
                guard snapshot.sessionDate == review.sessionDate, snapshot.dose1Time == original.timestamp,
                      snapshot.dose2Time == nil, !snapshot.dose2Skipped else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Tonight’s dose record differs from this review. Reopen the night before correcting it.")
                }
            }
            let second = secondTime ?? original.timestamp
            guard recordedAt.timeIntervalSince1970.isFinite, second.timeIntervalSince1970.isFinite,
                  second <= recordedAt, second >= bounds.lowerBound else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Check the saved dose time and treatment night.")
            }
            if let secondTime, !bounds.contains(secondTime) {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Choose a Dose 2 time within this treatment night.")
            }
            var metadata: [String: Any] = [:]
            if let raw = original.metadata {
                guard let object = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Cannot read the original dose details.")
                }
                metadata = object
            }
            if let firstTime {
                guard bounds.contains(firstTime), firstTime < second, firstTime <= recordedAt else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Choose a Dose 1 time in this treatment night before Dose 2.")
                }
                let timing = MedicationTiming.classify(dose1: firstTime, dose2: second)
                guard timing == .inWindow || outsideWindowConfirmed else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Confirm the times outside the usual window.")
                }
                metadata["is_early"] = timing == .early
                metadata["is_late"] = timing == .late
            } else {
                metadata.removeValue(forKey: "is_early")
                metadata.removeValue(forKey: "is_late")
            }
            metadata["correction_reason"] = "Recorded Dose 2 as Dose 1"
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: metadata), as: UTF8.self)
            let replacement = try correctionMetadata(raw, sessionId: review.sessionId, sessionDate: review.sessionDate,
                                                     eventTypes: "''", eventID: original.id, correctedAt: recordedAt)
            // Preserve the original occurrence, amount and creation time. Publish a new sync identity.
            try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapDoseEvent", recordName: original.id)
            try executeMedicationStatement("UPDATE dose_events SET id = ?, event_type = 'dose2', timestamp = ?, metadata = ? WHERE id = ?", at: .update, requireChanges: true) { s in
                sqlite3_bind_text(s, 1, UUID().uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 2, isoFormatter.string(from: second), -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 3, replacement, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 4, original.id, -1, SQLITE_TRANSIENT)
            }
            // Unknown occurrences use a sort anchor strictly inside the treatment night and before Dose 2.
            let firstDate = firstTime ?? unknownDose1Anchor(sessionDate: review.sessionDate, before: second, bounds: bounds)
            let first = isoFormatter.string(from: firstDate)
            let firstDetails = ["source": source, "surface": surface,
                                "entry_mode": "retrospective", "recorded_at_utc": isoFormatter.string(from: recordedAt),
                                "time_precision": firstTime == nil ? "unknown" : "approximate"]
            let firstJSON = String(decoding: try JSONSerialization.data(withJSONObject: firstDetails), as: UTF8.self)
            try executeMedicationStatement("INSERT INTO dose_events (id,event_type,timestamp,session_date,session_id,metadata) VALUES (?,'dose1',?,?,?,?)", at: .insert) { s in
                for (offset, value) in [UUID().uuidString, first, review.sessionDate, review.sessionId, firstJSON].enumerated() {
                    sqlite3_bind_text(s, Int32(offset + 1), value, -1, SQLITE_TRANSIENT)
                }
            }
            try executeMedicationStatement("UPDATE current_session SET pending_alarm_event_id = NULL, dose1_time = ?, dose2_time = ?, dose2_skipped = 0, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?", at: .update) { s in
                sqlite3_bind_text(s, 1, first, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 2, isoFormatter.string(from: second), -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 3, review.sessionId, -1, SQLITE_TRANSIENT)
            }
            try reconcileOpenWake(editedSessionID: review.sessionId)
        }
    }

    /// Atomically reconcile a night's Dose 1 and Dose 2 state together (edits, swaps,
    /// Dose 1 → Dose 2 moves, unknown times, or skips) while preserving prior records in correction history.
    func saveNightDoseEditPlan(
        _ plan: NightDoseEditPlan,
        review: HistoryRecordSnapshot,
        bounds: ClosedRange<Date>,
        recordedAt: Date,
        surface: String,
        source: String,
        targetMinutes: Int = 165
    ) -> MedicationMutationResult {
        performMedicationTransaction(operation: .reconcileDoseState, sessionId: review.sessionId,
                                     sessionDate: review.sessionDate, timestamp: recordedAt,
                                     dose2Change: .init(taken: plan.dose2.isTaken, recordedAt: recordedAt)) {
            try requireReadableMedicationRows(sessionId: review.sessionId, sessionDate: review.sessionDate)
            let current = try historySnapshot(sessionDate: review.sessionDate)
            guard current.events == review.events,
                  (current.sessionId == review.sessionId || (current.isNew && review.isNew)) else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "This night's dose records changed. Close and reopen the editor to review the latest state.")
            }
            if let error = plan.validationError(existing: current.events, bounds: bounds, now: recordedAt) {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: error)
            }
            guard review.sessionDate <= sessionDateString(for: recordedAt) else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Cannot record doses for a future treatment night.")
            }

            let managedTypes = Set(["dose1", "dose1_skipped", "dose2", "dose2_skipped"])
            let existingManaged = current.events.filter { managedTypes.contains($0.eventType) }
            let trimmedReason = plan.reason.trimmingCharacters(in: .whitespacesAndNewlines)

            if review.isNew, (plan.dose1 != .unrecorded || plan.dose2 != .unrecorded) {
                let startTime = plan.dose1.concreteTime ?? plan.dose2.concreteTime ?? unknownDose1Anchor(sessionDate: review.sessionDate, before: nil, bounds: bounds)
                try executeMedicationStatement("INSERT INTO sleep_sessions (session_id, session_date, start_utc, end_utc, terminal_state) VALUES (?, ?, ?, ?, 'history_manual')", at: .insert) { s in
                    sqlite3_bind_text(s, 1, review.sessionId, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 2, review.sessionDate, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 3, isoFormatter.string(from: startTime), -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 4, isoFormatter.string(from: recordedAt), -1, SQLITE_TRANSIENT)
                }
            }

            // Capture full prior managed rows into audit metadata before deleting them.
            let managedSQLTypes = "'dose1','dose1_skipped','dose2','dose2_skipped'"
            let recordedAtISO = isoFormatter.string(from: recordedAt)

            var newRows: [(eventType: String, timestamp: Date, metadata: [String: Any])] = []
            var resolvedDose1Time: Date?
            var resolvedDose2Time: Date?
            var resolvedDose2Skipped = false

            let baseMeta: () -> [String: Any] = {
                [
                    "entry_mode": "retrospective",
                    "recorded_at_utc": recordedAtISO,
                    "source": source,
                    "surface": surface,
                    "reason_notes": trimmedReason,
                    "correction_reason": trimmedReason
                ]
            }

            // Carry only the reviewed alarm choice forward. Amounts and timing precision
            // come from the new report, and the original row stays in the audit trail.
            func dose1Metadata() throws -> [String: Any] {
                var metadata = baseMeta()
                let originals = existingManaged.filter { $0.eventType == "dose1" }
                if originals.count == 1, let raw = originals[0].metadata {
                    guard let original = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                        throw MedicationStorageInjectedFailure(code: .precondition, detail: "Original reminder choice could not be read.")
                    }
                    for key in ["reminder_interval_minutes", "dose2_reminder_enabled"] {
                        metadata[key] = original[key]
                    }
                }
                return metadata
            }

            switch plan.dose1 {
            case .unrecorded:
                break
            case .skipped:
                var meta = baseMeta()
                meta["removed_from_effective_record"] = false
                newRows.append(("dose1_skipped", recordedAt, meta))
            case .taken(let date, let approximate, let amountMg):
                resolvedDose1Time = date
                var meta = try dose1Metadata()
                if approximate { meta["time_precision"] = "approximate" }
                if let amountMg {
                    meta["amount_mg"] = amountMg
                    meta["amount_source"] = "user_entered"
                }
                newRows.append(("dose1", date, meta))
            case .takenUnknownTime(let amountMg):
                let anchor = unknownDose1Anchor(sessionDate: review.sessionDate, before: plan.dose2.concreteTime, bounds: bounds)
                resolvedDose1Time = anchor
                var meta = try dose1Metadata()
                meta["time_precision"] = "unknown"
                if let amountMg {
                    meta["amount_mg"] = amountMg
                    meta["amount_source"] = "user_entered"
                }
                newRows.append(("dose1", anchor, meta))
            }

            switch plan.dose2 {
            case .unrecorded:
                break
            case .skipped:
                resolvedDose2Skipped = true
                let skipAnchor = resolvedDose1Time.map { min(recordedAt, $0.addingTimeInterval(Double(targetMinutes) * 60)) } ?? recordedAt
                newRows.append(("dose2_skipped", skipAnchor, baseMeta()))
            case .taken(let date, let approximate, let amountMg):
                resolvedDose2Time = date
                var meta = baseMeta()
                if approximate { meta["time_precision"] = "approximate" }
                if let amountMg {
                    meta["amount_mg"] = amountMg
                    meta["amount_source"] = "user_entered"
                }
                if let firstConcrete = plan.dose1.concreteTime {
                    let timing = MedicationTiming.classify(dose1: firstConcrete, dose2: date)
                    meta["is_early"] = timing == .early
                    meta["is_late"] = timing == .late
                }
                newRows.append(("dose2", date, meta))
            case .takenUnknownTime(let amountMg):
                let baseFirst = resolvedDose1Time ?? bounds.lowerBound
                let anchor = min(bounds.upperBound, max(baseFirst.addingTimeInterval(60), baseFirst.addingTimeInterval(Double(targetMinutes) * 60)))
                resolvedDose2Time = anchor
                var meta = baseMeta()
                meta["time_precision"] = "unknown"
                if let amountMg {
                    meta["amount_mg"] = amountMg
                    meta["amount_source"] = "user_entered"
                }
                newRows.append(("dose2", anchor, meta))
            }

            // If every managed dose was removed, write a history_correction tombstone record so audit history stays intact.
            if newRows.isEmpty && !existingManaged.isEmpty {
                var meta = baseMeta()
                meta["removed_from_effective_record"] = true
                newRows.append(("history_correction", recordedAt, meta))
            }

            // Attach previous_events snapshot to the first inserted row (reading BEFORE delete).
            var serializedRows: [(eventType: String, timestamp: Date, metadataJSON: String)] = []
            for (index, item) in newRows.enumerated() {
                let raw = String(decoding: try JSONSerialization.data(withJSONObject: item.metadata, options: [.sortedKeys]), as: UTF8.self)
                let finalJSON: String
                if index == 0 && !existingManaged.isEmpty {
                    finalJSON = try correctionMetadata(raw, sessionId: review.sessionId, sessionDate: review.sessionDate,
                                                       eventTypes: managedSQLTypes, correctedAt: recordedAt)
                } else {
                    finalJSON = raw
                }
                serializedRows.append((item.eventType, item.timestamp, finalJSON))
            }

            for old in existingManaged {
                try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapDoseEvent", recordName: old.id)
                try executeMedicationStatement("DELETE FROM dose_events WHERE id = ?", at: .delete, requireChanges: true) { s in
                    sqlite3_bind_text(s, 1, old.id, -1, SQLITE_TRANSIENT)
                }
            }

            for row in serializedRows {
                try executeMedicationStatement("INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata) VALUES (?, ?, ?, ?, ?, ?)", at: .insert) { s in
                    sqlite3_bind_text(s, 1, UUID().uuidString, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 2, row.eventType, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 3, isoFormatter.string(from: row.timestamp), -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 4, review.sessionDate, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 5, review.sessionId, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(s, 6, row.metadataJSON, -1, SQLITE_TRANSIENT)
                }
            }

            try executeMedicationStatement("UPDATE current_session SET pending_alarm_event_id = NULL, dose1_time = ?, dose2_time = ?, dose2_skipped = ?, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?", at: .update) { s in
                if let resolvedDose1Time { sqlite3_bind_text(s, 1, isoFormatter.string(from: resolvedDose1Time), -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(s, 1) }
                if let resolvedDose2Time { sqlite3_bind_text(s, 2, isoFormatter.string(from: resolvedDose2Time), -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(s, 2) }
                sqlite3_bind_int(s, 3, resolvedDose2Skipped ? 1 : 0)
                sqlite3_bind_text(s, 4, review.sessionId, -1, SQLITE_TRANSIENT)
            }
            try reconcileOpenWake(editedSessionID: review.sessionId)
        }
    }

    // MARK: - Transaction Boundary

    private func requireReadableMedicationRows(sessionId: String, sessionDate: String) throws {
        do {
            guard !loadCurrentSessionState().readFailed else { throw MedicationReadError.incomplete }
            _ = try checkedMedicationRows(on: sessionDate, identity: sessionId)
        } catch {
            throw Self.prefixedMedicationFailure(.init(code: .statement,
                detail: "Medication records could not be read. Reload and retry."), point: .preflight)
        }
    }

    private func medicationFailure(
        operation: MedicationMutationOperation,
        failure: MedicationStorageInjectedFailure,
        point: MedicationStorageFaultPoint
    ) -> MedicationMutationResult {
        .failed(MedicationMutationFailure(
            operation: operation,
            code: failure.code,
            stage: point.stage,
            sqliteCode: failure.sqliteCode,
            detail: failure.detail
        ))
    }

    func performMedicationTransaction(
        operation: MedicationMutationOperation,
        sessionId: String,
        sessionDate: String,
        timestamp: Date?,
        undoEventID: String? = nil,
        dose2Change: Dose2WakeChange? = nil,
        body: () throws -> Void
    ) -> MedicationMutationResult {
        if let initializationFailure = databaseInitializationFailure {
            return medicationFailure(
                operation: operation,
                failure: initializationFailure,
                point: .open
            )
        }
        guard let db else {
            return .failed(MedicationMutationFailure(
                operation: operation,
                code: .databaseUnavailable,
                stage: .open,
                detail: "SQLite database handle is unavailable"
            ))
        }

        if let injected = injectedMedicationFailure(at: .preflight) {
            return medicationFailure(operation: operation, failure: injected, point: .preflight)
        }

        if let injected = injectedMedicationFailure(at: .begin) {
            return medicationFailure(operation: operation, failure: injected, point: .begin)
        }
        let beginResult = sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION", nil, nil, nil)
        guard beginResult == SQLITE_OK else {
            let mapped = medicationStorageFailure(
                sqliteCode: sqlite3_extended_errcode(db),
                detail: String(cString: sqlite3_errmsg(db))
            )
            let failure = MedicationStorageInjectedFailure(
                code: mapped.code == .statement ? .transaction : mapped.code,
                sqliteCode: mapped.sqliteCode,
                detail: mapped.detail
            )
            return medicationFailure(operation: operation, failure: failure, point: .begin)
        }

        do {
            // Read the affected night before secondary edits, without treating a
            // verified contradiction as an error that would prevent its repair.
            switch operation {
            case .updateDose1Time, .updateDose2Time, .clearDoseSequence, .clearDose2, .clearSkip, .rollbackSnooze:
                try requireReadableMedicationRows(sessionId: sessionId, sessionDate: sessionDate)
            default:
                break
            }
            let prior = try dose2Change.flatMap { _ in
                try dose2ForWake(sessionId: sessionId, sessionDate: sessionDate)
            }
            if let prior, operation == .clearDose2 || operation == .clearDoseSequence {
                try requireNoCorrectionHistory(prior)
                if operation == .clearDoseSequence {
                    // The unified editor can attach both original rows to Dose 1.
                    for row in try checkedMedicationRows(on: sessionDate, identity: sessionId)
                        where row.eventType == "dose1" &&
                            (row.sessionId == sessionId || row.sessionId == nil || row.sessionId == sessionDate) {
                        try requireNoCorrectionHistory(row)
                    }
                }
                try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapDoseEvent", recordName: prior.id)
            }
            try body()
            if let dose2Change {
                try reconcileDose2Wake(dose2Change, before: prior, sessionId: sessionId, sessionDate: sessionDate)
            }
            // Capture before COMMIT, never by looking up the latest event after an await.
            // A failed optional read disables Undo without losing the reported dose.
            let candidate = undoEventID.flatMap {
                try? undoRevision(eventID: $0, sessionId: sessionId, sessionDate: sessionDate)
            }
            if let injected = injectedMedicationFailure(at: .commit) {
                throw Self.prefixedMedicationFailure(injected, point: .commit)
            }
            let commitResult = sqlite3_exec(db, "COMMIT", nil, nil, nil)
            guard commitResult == SQLITE_OK else {
                let mapped = medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: String(cString: sqlite3_errmsg(db))
                )
                throw Self.prefixedMedicationFailure(
                    MedicationStorageInjectedFailure(
                        code: mapped.code == .statement ? .transaction : mapped.code,
                        sqliteCode: mapped.sqliteCode,
                        detail: mapped.detail
                    ),
                    point: .commit
                )
            }
            if undoEventID != nil || medicationUndo?.sessionId == sessionId {
                medicationUndo = candidate
            }
            return .committed(MedicationMutationReceipt(
                operation: operation,
                sessionId: sessionId,
                sessionDate: sessionDate,
                timestamp: timestamp,
                eventID: undoEventID
            ))
        } catch let originalFailure as MedicationStorageInjectedFailure {
            if let rollbackFailure = injectedMedicationFailure(at: .rollback) {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                return medicationFailure(
                    operation: operation,
                    failure: rollbackFailure,
                    point: .rollback
                )
            }
            let rollbackResult = sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            if rollbackResult != SQLITE_OK {
                let mapped = medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: "Rollback failed after \(originalFailure.detail): \(String(cString: sqlite3_errmsg(db)))"
                )
                let rollbackFailure = MedicationStorageInjectedFailure(
                    code: mapped.code == .statement ? .transaction : mapped.code,
                    sqliteCode: mapped.sqliteCode,
                    detail: mapped.detail
                )
                return medicationFailure(
                    operation: operation,
                    failure: rollbackFailure,
                    point: .rollback
                )
            }

            // Statement helpers attach their point in a lightweight prefix.
            let point = Self.medicationFaultPoint(from: originalFailure.detail) ?? .update
            let sanitizedFailure = MedicationStorageInjectedFailure(
                code: originalFailure.code,
                sqliteCode: originalFailure.sqliteCode,
                detail: Self.removingMedicationFaultPrefix(from: originalFailure.detail)
            )
            return medicationFailure(
                operation: operation,
                failure: sanitizedFailure,
                point: point
            )
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            return .failed(MedicationMutationFailure(
                operation: operation,
                code: .unknown,
                stage: .rollback,
                detail: error.localizedDescription
            ))
        }
    }

    private static func prefixedMedicationFailure(
        _ failure: MedicationStorageInjectedFailure,
        point: MedicationStorageFaultPoint
    ) -> MedicationStorageInjectedFailure {
        MedicationStorageInjectedFailure(
            code: failure.code,
            sqliteCode: failure.sqliteCode,
            detail: "[\(point.stage.rawValue)]\(failure.detail)"
        )
    }

    private static func medicationFaultPoint(
        from detail: String
    ) -> MedicationStorageFaultPoint? {
        if detail.hasPrefix("[delete]") { return .delete }
        if detail.hasPrefix("[insert]") { return .insert }
        if detail.hasPrefix("[update]") { return .update }
        if detail.hasPrefix("[commit]") { return .commit }
        if detail.hasPrefix("[preflight]") { return .preflight }
        return nil
    }

    private static func removingMedicationFaultPrefix(from detail: String) -> String {
        guard detail.first == "[", let end = detail.firstIndex(of: "]") else {
            return detail
        }
        return String(detail[detail.index(after: end)...])
    }

    func executeMedicationStatement(
        _ sql: String,
        at point: MedicationStorageFaultPoint,
        requireChanges: Bool = false,
        bind: (OpaquePointer) -> Void = { _ in }
    ) throws {
        if let injected = injectedMedicationFailure(at: point) {
            throw Self.prefixedMedicationFailure(injected, point: point)
        }
        guard let db else {
            throw Self.prefixedMedicationFailure(
                MedicationStorageInjectedFailure(
                    code: .databaseUnavailable,
                    detail: "SQLite database handle is unavailable"
                ),
                point: point
            )
        }

        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepareResult == SQLITE_OK, let statement else {
            throw Self.prefixedMedicationFailure(
                medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: String(cString: sqlite3_errmsg(db))
                ),
                point: point
            )
        }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw Self.prefixedMedicationFailure(
                medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: String(cString: sqlite3_errmsg(db))
                ),
                point: point
            )
        }
        if requireChanges, sqlite3_changes(db) == 0 {
            throw Self.prefixedMedicationFailure(
                MedicationStorageInjectedFailure(
                    code: .precondition,
                    detail: "The active medication record changed before this write could commit. Reload and retry."
                ),
                point: .preflight
            )
        }
    }

    /// Read the original rows while holding the same write transaction that
    /// replaces them. Raw metadata preserves any earlier correction chain.
    /// A date-only mutation is safe only when it resolves to one stored identity.
    /// Active commands pass their UUID explicitly; ambiguous history must be selected first.
    func medicationSessionIdentity(_ explicitId: String?, sessionDate: String) -> String? {
        if let explicitId { return explicitId }
        let sql = """
        SELECT DISTINCT session_id FROM (
            SELECT session_id FROM dose_events WHERE session_date = ?1
            UNION SELECT session_id FROM sleep_sessions WHERE session_date = ?1
            UNION SELECT session_id FROM current_session WHERE session_date = ?1
        ) WHERE session_id IS NOT NULL AND session_id != ?1
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, sessionDate, -1, SQLITE_TRANSIENT)
        var identity: String?
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard identity == nil else { return nil }
            identity = sqlite3_column_text(statement, 0).map { String(cString: $0) }
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { return nil }
        return identity ?? sessionDate
    }

    private func ambiguousMedicationSessionFailure(_ operation: MedicationMutationOperation) -> MedicationMutationResult {
        .failed(MedicationMutationFailure(operation: operation, code: .precondition, stage: .preflight,
            detail: "This date does not identify one medication session. Select a specific session and retry."))
    }

    private func correctionMetadata(_ metadata: String?, sessionId: String, sessionDate: String, eventTypes: String, eventID: String? = nil,
                                    requireMissing: Bool = false, correctedAt: Date? = nil) throws -> String {
        let sql = "SELECT id, event_type, timestamp, session_date, session_id, metadata, created_at FROM dose_events WHERE (session_id = ?1 OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?2)) AND ((?3 IS NULL AND event_type IN (\(eventTypes))) OR id = ?3) ORDER BY timestamp, id"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw MedicationStorageInjectedFailure(code: .statement, detail: "Cannot preserve the original medication record. Retry without changing history.")
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, sessionId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
        if let eventID { sqlite3_bind_text(statement, 3, eventID, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(statement, 3) }
        let keys = ["id", "event_type", "timestamp", "session_date", "session_id", "metadata", "created_at"]
        var previous: [[String: Any]] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            guard !requireMissing else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "This dose outcome is already recorded. Review it in History.")
            }
            var row: [String: Any] = [:]
            for (index, key) in keys.enumerated() {
                row[key] = sqlite3_column_text(statement, Int32(index)).map { String(cString: $0) } as Any? ?? NSNull()
            }
            previous.append(row)
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else {
            throw MedicationStorageInjectedFailure(code: .statement, detail: "Cannot read the original medication history.")
        }
        var object: [String: Any] = [:]
        if let metadata {
            guard let data = metadata.data(using: .utf8), let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Medication metadata is invalid; history was not changed.")
            }
            object = decoded
        }
        if !previous.isEmpty {
            object["correction"] = [
                "previous_events": previous,
                "corrected_at_utc": correctedAt.map(isoFormatter.string(from:)) ?? object["recorded_at_utc"] ?? isoFormatter.string(from: nowProvider()),
                "source": correctedAt != nil ? "morning_dose_order" : (object["source"] ?? object["surface"] ?? "user_record_correction")
            ]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    func loadWorkWakeSchedule() throws -> WorkWakeSchedule {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT payload FROM work_wake_schedule WHERE id = 1", -1, &statement, nil) == SQLITE_OK, let statement else {
            throw MedicationStorageInjectedFailure(code: .statement, detail: "Work schedule could not be loaded.")
        }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return WorkWakeSchedule() }
        guard result == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
            throw MedicationStorageInjectedFailure(code: .statement, detail: "Work schedule is unavailable.")
        }
        let plan = try JSONDecoder().decode(WorkWakeSchedule.self, from: Data(String(cString: text).utf8))
        guard plan.isValid else { throw MedicationStorageInjectedFailure(code: .precondition, detail: "Work schedule needs review.") }
        return plan
    }

    func saveWorkWakeSchedule(_ schedule: WorkWakeSchedule, expectedRevision: UUID? = nil) -> MedicationMutationResult {
        guard schedule.isValid, let data = try? JSONEncoder().encode(schedule), let payload = String(data: data, encoding: .utf8) else {
            return .failed(MedicationMutationFailure(operation: .workSchedule, code: .precondition, stage: .preflight, detail: "Check the work schedule times and timezone."))
        }
        let now = nowProvider()
        return performMedicationTransaction(operation: .workSchedule, sessionId: "work-schedule", sessionDate: "", timestamp: now) {
            try executeMedicationStatement("INSERT INTO work_wake_schedule (id, payload, updated_at) VALUES (1, ?, ?) ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, updated_at = excluded.updated_at WHERE ? IS NULL OR json_extract(work_wake_schedule.payload, '$.revision') = ?", at: .update, requireChanges: true) { statement in
                sqlite3_bind_text(statement, 1, payload, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, isoFormatter.string(from: now), -1, SQLITE_TRANSIENT)
                if let expectedRevision {
                    sqlite3_bind_text(statement, 3, expectedRevision.uuidString, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(statement, 4, expectedRevision.uuidString, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(statement, 3)
                    sqlite3_bind_null(statement, 4)
                }
            }
        }
    }

    private func medicationDose1Exists(
        sessionId: String,
        sessionDate: String
    ) throws -> Bool {
        guard let db else {
            throw MedicationStorageInjectedFailure(
                code: .databaseUnavailable,
                detail: "SQLite database handle is unavailable"
            )
        }
        let sql = """
        SELECT COUNT(*) FROM dose_events
        WHERE event_type = ? AND (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?))
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw Self.prefixedMedicationFailure(
                medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: String(cString: sqlite3_errmsg(db))
                ),
                point: .update
            )
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, CanonicalDoseEventType.dose1.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, sessionId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, sessionDate, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw Self.prefixedMedicationFailure(
                medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: String(cString: sqlite3_errmsg(db))
                ),
                point: .update
            )
        }
        return sqlite3_column_int(statement, 0) > 0
    }

    private func medicationDose2Exists(
        sessionId: String,
        sessionDate: String
    ) throws -> Bool {
        guard let db else {
            throw MedicationStorageInjectedFailure(
                code: .databaseUnavailable,
                detail: "SQLite database handle is unavailable"
            )
        }
        let sql = """
        SELECT EXISTS(
            SELECT 1 FROM dose_events
            WHERE event_type = ?
              AND (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?))
        )
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw Self.prefixedMedicationFailure(
                medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: String(cString: sqlite3_errmsg(db))
                ),
                point: .preflight
            )
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, CanonicalDoseEventType.dose2.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, sessionId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, sessionDate, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw Self.prefixedMedicationFailure(
                medicationStorageFailure(
                    sqliteCode: sqlite3_extended_errcode(db),
                    detail: String(cString: sqlite3_errmsg(db))
                ),
                point: .preflight
            )
        }
        return sqlite3_column_int(statement, 0) == 1
    }

    // MARK: - Dose Event Operations

    enum AlarmHandoffError: Error { case unreadableChoice }

    struct PendingAlarmHandoff {
        let eventID: String
        let dose1: Date
        let intervalMinutes: Int?
    }

    func pendingAlarmHandoff(sessionID: String) throws -> PendingAlarmHandoff? {
        struct Choice: Decodable {
            let enabled: Bool
            let intervalMinutes: Int?

            enum CodingKeys: String, CodingKey {
                case enabled = "dose2_reminder_enabled"
                case intervalMinutes = "reminder_interval_minutes"
            }
        }
        let rows: [PendingAlarmHandoff] = try readExportRows("""
            SELECT c.pending_alarm_event_id, d.timestamp, d.metadata
            FROM current_session c LEFT JOIN dose_events d
              ON d.id = c.pending_alarm_event_id AND d.session_id = c.session_id
              AND d.session_date = c.session_date AND d.timestamp = c.dose1_time AND d.event_type = 'dose1'
            WHERE c.id = 1 AND c.session_id = ? AND c.pending_alarm_event_id IS NOT NULL
              AND c.dose2_time IS NULL AND c.dose2_skipped = 0 AND c.session_end_utc IS NULL
              AND c.terminal_state IS NULL
            """, binding: sessionID) { row in
                guard let id = sqlite3_column_text(row, 0), let time = sqlite3_column_text(row, 1),
                      let dose1 = isoFormatter.date(from: String(cString: time)),
                      let json = sqlite3_column_text(row, 2) else { throw AlarmHandoffError.unreadableChoice }
                let choice = try JSONDecoder().decode(Choice.self, from: Data(String(cString: json).utf8))
                if choice.enabled {
                    guard let minutes = choice.intervalMinutes,
                          UserSettingsManager.shared.validTargetOptions.contains(minutes) else { throw AlarmHandoffError.unreadableChoice }
                }
                return PendingAlarmHandoff(eventID: String(cString: id), dose1: dose1,
                    intervalMinutes: choice.enabled ? choice.intervalMinutes : nil)
            }
        return rows.first
    }

    func retireAlarmHandoff(eventID: String) throws {
        try executeMedicationStatement("UPDATE current_session SET pending_alarm_event_id = NULL WHERE id = 1 AND pending_alarm_event_id = ?", at: .update) { row in
            sqlite3_bind_text(row, 1, eventID, -1, SQLITE_TRANSIENT)
        }
    }

    /// Read again under BEGIN IMMEDIATE, before any destructive statement.
    /// Repository callers bind the write to the complete checked event revision.
    private func liveMedicationPreflight(sessionId: String, night: String,
                                          expected: [DoseCore.StoredDoseEvent]?,
                                          firstDose: Bool = false, reviewed: Bool = false,
                                          confirmedHistory: Bool = false) throws -> MedicationEvidence {
        let stale = Self.prefixedMedicationFailure(.init(code: .precondition,
            detail: "Medication records changed. Review this night in History before continuing."), point: .preflight)
        let evidence: MedicationEvidence
        do {
            evidence = try medicationEvidenceInTransaction(for: night)
        } catch {
            throw Self.prefixedMedicationFailure(.init(code: .statement,
                detail: "Medication records could not be read. Reload and retry."), point: .preflight)
        }
        guard evidence.violations.isEmpty,
              expected == nil || expected == evidence.activeEvents else { throw stale }
        let snapshot = evidence.snapshot
        if firstDose {
            // Legacy explicit imports can advance dates. A reviewed command
            // must still match its original night and open identity.
            if evidence.activeID != sessionId {
                let used: [Bool] = try readExportRows("""
                    SELECT 1 FROM sleep_sessions WHERE session_id = ?1
                    UNION ALL SELECT 1 FROM dose_events WHERE session_id = ?1
                    """, binding: sessionId) { _ in true }
                guard used.isEmpty else { throw stale }
            }
            if evidence.activeID != nil, snapshot.sessionDate != night {
                guard expected == nil, !reviewed, evidence.activeID != sessionId,
                      try checkedMedicationRows(on: night, identity: sessionId).allSatisfy({
                          $0.eventType == CanonicalDoseEventType.historyCorrection.rawValue
                      }) else { throw stale }
                return evidence
            }
            guard !evidence.hasUnprojectedMedication,
                  evidence.activeEvents.allSatisfy({ $0.eventType == "dose1" || $0.eventType == "history_correction" }),
                  evidence.activeID == nil || evidence.activeID == sessionId,
                  snapshot.sessionEnd == nil || snapshot.sessionId != sessionId,
                  !reviewed || evidence.activeID == nil || snapshot.dose1Time == nil else { throw stale }
        } else {
            guard evidence.activeID == sessionId, snapshot.sessionDate == night,
                  snapshot.dose1Time != nil,
                  let first = evidence.activeEvents.first(where: { $0.eventType == "dose1" }),
                  !first.hasUnknownOccurrenceTime || (confirmedHistory && expected != nil) else { throw stale }
        }
        return evidence
    }

    /// Atomically replace Dose 1 before any dependent outcome is recorded.
    /// Completed or snoozed sequences must use the explicit history-edit APIs;
    /// this capture path is not allowed to erase downstream medication events.
    @discardableResult
    public func saveDose1(
        timestamp: Date,
        sessionId: String? = nil,
        sessionDateOverride: String? = nil,
        sessionStart: Date? = nil,
        metadata: String? = nil, reviewedAlarmChoice: Bool = false,
        expectedActiveEvents: [DoseCore.StoredDoseEvent]? = nil
    ) -> MedicationMutationResult {
        let sessionDate = sessionDateOverride ?? sessionDateString(for: timestamp)
        let resolvedSessionId = sessionId ?? sessionDate
        let timestampString = isoFormatter.string(from: timestamp)
        let startString = isoFormatter.string(from: sessionStart ?? timestamp)
        let eventId = UUID().uuidString

        return performMedicationTransaction(
            operation: .dose1,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: timestamp, undoEventID: eventId
        ) {
            let prior = try liveMedicationPreflight(sessionId: resolvedSessionId, night: sessionDate,
                expected: expectedActiveEvents, firstDose: true, reviewed: reviewedAlarmChoice)

            try executeMedicationStatement(
                """
                DELETE FROM dose_events
                WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?))
                  AND event_type = 'dose1'
                """,
                at: .delete
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
            }

            try executeMedicationStatement(
                """
                INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                at: .insert
            ) { statement in
                sqlite3_bind_text(statement, 1, eventId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, CanonicalDoseEventType.dose1.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, timestampString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 5, resolvedSessionId, -1, SQLITE_TRANSIENT)
                if let metadata { sqlite3_bind_text(statement, 6, metadata, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(statement, 6) }
            }

            try executeMedicationStatement(
                """
                INSERT INTO current_session (
                    id, session_date, session_id, session_start_utc, session_end_utc,
                    terminal_state, dose1_time, dose2_time, snooze_count,
                    dose2_skipped, pending_alarm_event_id, updated_at
                ) VALUES (1, ?, ?, ?, NULL, NULL, ?, NULL, 0, 0, ?, CURRENT_TIMESTAMP)
                ON CONFLICT(id) DO UPDATE SET
                    session_date = excluded.session_date,
                    session_id = excluded.session_id,
                    session_start_utc = excluded.session_start_utc,
                    session_end_utc = NULL,
                    terminal_state = NULL,
                    dose1_time = excluded.dose1_time,
                    dose2_time = NULL,
                    snooze_count = 0,
                    dose2_skipped = 0,
                    pending_alarm_event_id = excluded.pending_alarm_event_id,
                    updated_at = CURRENT_TIMESTAMP
                """,
                at: .update
            ) { statement in
                sqlite3_bind_text(statement, 1, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, startString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, timestampString, -1, SQLITE_TRANSIENT)
                if reviewedAlarmChoice {
                    sqlite3_bind_text(statement, 5, eventId, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(statement, 5)
                }
            }

            try executeMedicationStatement(
                """
                INSERT INTO sleep_sessions (
                    session_id, session_date, start_utc, end_utc, terminal_state,
                    created_at, updated_at
                ) VALUES (?, ?, ?, NULL, NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
                ON CONFLICT(session_id) DO UPDATE SET
                    session_date = excluded.session_date,
                    start_utc = COALESCE(sleep_sessions.start_utc, excluded.start_utc),
                    end_utc = NULL,
                    terminal_state = NULL,
                    updated_at = CURRENT_TIMESTAMP
                """,
                at: .update
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, startString, -1, SQLITE_TRANSIENT)
            }
            if prior.activeID == resolvedSessionId && prior.snapshot.terminalState == "finalizing_wake" {
                try reconcileOpenWake(editedSessionID: resolvedSessionId)
            }
        }
    }

    /// Save dose 2 taken
    /// - Parameters:
    ///   - timestamp: When dose 2 was taken
    ///   - isEarly: True if taken before window opened (user override)
    ///   - isExtraDose: True if this is a second attempt at dose 2 (confirmed by user)
    @discardableResult
    public func saveDose2(
        timestamp: Date,
        isEarly: Bool = false,
        isExtraDose: Bool = false,
        isLate: Bool = false,
        entryMode: DoseEntryMode? = nil,
        workWarning: WorkWakeWarning? = nil,
        recordedAt: Date? = nil,
        surface: RegistrationSurface? = nil,
        reason: String? = nil,
        reasonNotes: String? = nil,
        sessionId: String? = nil,
        sessionDateOverride: String? = nil,
        wakeMethod: Dose2WakeKind? = nil,
        expectedActiveEvents: [DoseCore.StoredDoseEvent]? = nil
    ) -> MedicationMutationResult {
        var metadata: [String: Any] = [:]
        if isEarly { metadata["is_early"] = true }
        if isExtraDose { metadata["is_extra_dose"] = true }
        if isLate { metadata["is_late"] = true }
        if let entryMode { metadata["entry_mode"] = entryMode.rawValue }
        if let recordedAt { metadata["recorded_at_utc"] = isoFormatter.string(from: recordedAt) }
        if let surface { metadata["surface"] = surface.rawValue }
        if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metadata["reason"] = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let reasonNotes, !reasonNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metadata["reason_notes"] = reasonNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let workWarning, let data = try? JSONEncoder().encode(workWarning), let json = try? JSONSerialization.jsonObject(with: data) {
            metadata["work_warning_acknowledgement"] = json
        }
        let eventType: CanonicalDoseEventType = isExtraDose ? .extraDose : .dose2
        let metadataStr = metadata.isEmpty ? nil : (try? JSONSerialization.data(withJSONObject: metadata)).flatMap { String(data: $0, encoding: .utf8) }
        let sessionDate = sessionDateOverride ?? sessionDateString(for: timestamp)
        let resolvedSessionId = sessionId ?? sessionDate
        let timestampString = isoFormatter.string(from: timestamp)
        let eventId = UUID().uuidString
        let operation: MedicationMutationOperation = isExtraDose ? .extraDose : .dose2

        return performMedicationTransaction(
            operation: operation,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: timestamp, undoEventID: isExtraDose ? nil : eventId,
            dose2Change: isExtraDose ? nil : .init(taken: true, recordedAt: recordedAt ?? timestamp, method: wakeMethod)
        ) {
            if let workWarning {
                guard workWarning.sessionId == resolvedSessionId, try loadWorkWakeSchedule().revision == workWarning.revision else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Your work schedule changed before the dose was saved. Review the warning again.")
                }
            }
            let evidence = try liveMedicationPreflight(sessionId: resolvedSessionId, night: sessionDate,
                expected: expectedActiveEvents,
                confirmedHistory: !isExtraDose && entryMode == .retrospective && !isEarly && !isLate &&
                    recordedAt.map { timestamp <= $0 && $0.timeIntervalSince1970.isFinite } == true)
            guard !evidence.snapshot.dose2Skipped || entryMode == .retrospective else {
                throw Self.prefixedMedicationFailure(.init(code: .precondition,
                    detail: "Review the saved skip before changing the outcome."), point: .preflight)
            }
            let hasDose2 = evidence.snapshot.dose2Time != nil
            if hasDose2 && !isExtraDose {
                throw Self.prefixedMedicationFailure(
                    MedicationStorageInjectedFailure(
                        code: .precondition,
                        detail: "Dose 2 is already recorded. Use the explicit extra-dose confirmation or Edit to correct it."
                    ),
                    point: .preflight
                )
            }
            if !hasDose2 && isExtraDose {
                throw Self.prefixedMedicationFailure(
                    MedicationStorageInjectedFailure(
                        code: .precondition,
                        detail: "Record Dose 2 before adding an extra dose."
                    ),
                    point: .preflight
                )
            }

            let preservedMetadata = try correctionMetadata(metadataStr, sessionId: resolvedSessionId, sessionDate: sessionDate, eventTypes: isExtraDose ? "''" : "'dose2_skipped'")
            if !isExtraDose {
                try executeMedicationStatement(
                    "DELETE FROM dose_events WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?",
                    at: .delete
                ) { statement in
                    sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(statement, 3, CanonicalDoseEventType.dose2Skipped.rawValue, -1, SQLITE_TRANSIENT)
                }
            }

            try executeMedicationStatement(
                """
                INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                at: .insert
            ) { statement in
                sqlite3_bind_text(statement, 1, eventId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, eventType.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, timestampString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 5, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 6, preservedMetadata, -1, SQLITE_TRANSIENT)
            }

            if !isExtraDose {
                try executeMedicationStatement(
                    """
                    UPDATE current_session
                    SET pending_alarm_event_id = NULL, dose2_time = ?,
                        dose2_skipped = 0,
                        terminal_state = CASE
                            WHEN terminal_state = 'incomplete_slept_through' THEN NULL
                            ELSE terminal_state
                        END,
                        updated_at = CURRENT_TIMESTAMP
                    WHERE id = 1 AND session_id = ?
                    """,
                    at: .update,
                    requireChanges: true
                ) { statement in
                    sqlite3_bind_text(statement, 1, timestampString, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
                }

                // Older builds could infer "slept through" from elapsed time.
                // A user-confirmed actual occurrence repairs that legacy terminal
                // marker while preserving the diagnostic trail and all other data.
                try executeMedicationStatement(
                    """
                    UPDATE sleep_sessions
                    SET terminal_state = NULL, updated_at = CURRENT_TIMESTAMP
                    WHERE session_id = ? AND terminal_state = 'incomplete_slept_through'
                    """,
                    at: .update
                ) { statement in
                    sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                }
            }
        }
    }

    /// Save dose skipped with optional reason
    @discardableResult
    public func saveDoseSkipped(
        reason: String? = nil,
        reasonNotes: String? = nil,
        surface: RegistrationSurface? = nil,
        sessionId: String? = nil,
        sessionDateOverride: String? = nil,
        expectedActiveEvents: [DoseCore.StoredDoseEvent]? = nil
    ) -> MedicationMutationResult {
        let metadata: String?
        var object: [String: String] = [:]
        if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            object["reason"] = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let reasonNotes, !reasonNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            object["reason_notes"] = reasonNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let surface {
            object["surface"] = surface.rawValue
        }
        if object.isEmpty {
            metadata = nil
        } else {
            metadata = (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) }
        }
        let now = nowProvider()
        let sessionDate = sessionDateOverride ?? sessionDateString(for: now)
        let resolvedSessionId = sessionId ?? sessionDate
        let timestampString = isoFormatter.string(from: now)
        let eventId = UUID().uuidString

        return performMedicationTransaction(
            operation: .skipDose2,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: now, undoEventID: eventId
        ) {
            let evidence = try liveMedicationPreflight(sessionId: resolvedSessionId, night: sessionDate,
                expected: expectedActiveEvents)
            guard evidence.snapshot.dose2Time == nil, !evidence.snapshot.dose2Skipped else {
                throw Self.prefixedMedicationFailure(
                    MedicationStorageInjectedFailure(
                        code: .precondition,
                        detail: "Marking Dose 2 missed requires a Dose 1 record."
                    ),
                    point: .preflight
                )
            }
            try executeMedicationStatement(
                "DELETE FROM dose_events WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?",
                at: .delete
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, CanonicalDoseEventType.dose2Skipped.rawValue, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                """
                INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                at: .insert
            ) { statement in
                sqlite3_bind_text(statement, 1, eventId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, CanonicalDoseEventType.dose2Skipped.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, timestampString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 5, resolvedSessionId, -1, SQLITE_TRANSIENT)
                if let metadata {
                    sqlite3_bind_text(statement, 6, metadata, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(statement, 6)
                }
            }
            try executeMedicationStatement(
                """
                UPDATE current_session
                SET pending_alarm_event_id = NULL, dose2_time = NULL, dose2_skipped = 1, updated_at = CURRENT_TIMESTAMP
                WHERE id = 1 AND session_id = ?
                """,
                at: .update,
                requireChanges: true
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
    }

    /// Save snooze
    @discardableResult
    public func saveSnooze(
        count: Int,
        sessionId: String? = nil,
        sessionDateOverride: String? = nil,
        expectedActiveEvents: [DoseCore.StoredDoseEvent]? = nil
    ) -> MedicationMutationResult {
        let now = nowProvider()
        let sessionDate = sessionDateOverride ?? sessionDateString(for: now)
        let resolvedSessionId = sessionId ?? sessionDate
        let timestampString = isoFormatter.string(from: now)
        let eventId = UUID().uuidString

        return performMedicationTransaction(
            operation: .snooze,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: now, undoEventID: eventId
        ) {
            let evidence = try liveMedicationPreflight(sessionId: resolvedSessionId, night: sessionDate,
                expected: expectedActiveEvents)
            guard evidence.snapshot.dose2Time == nil, !evidence.snapshot.dose2Skipped, count == evidence.snapshot.snoozeCount + 1 else {
                throw Self.prefixedMedicationFailure(
                    MedicationStorageInjectedFailure(
                        code: .precondition,
                        detail: "Snoozing requires a Dose 1 record."
                    ),
                    point: .preflight
                )
            }
            try executeMedicationStatement(
                """
                INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                at: .insert
            ) { statement in
                sqlite3_bind_text(statement, 1, eventId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, CanonicalDoseEventType.snooze.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, timestampString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 5, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 6, "{\"count\":\(count)}", -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                """
                UPDATE current_session
                SET pending_alarm_event_id = NULL, snooze_count = ?, updated_at = CURRENT_TIMESTAMP
                WHERE id = 1 AND session_id = ?
                  AND dose1_time IS NOT NULL AND dose2_time IS NULL AND dose2_skipped = 0
                """,
                at: .update,
                requireChanges: true
            ) { statement in
                sqlite3_bind_int(statement, 1, Int32(max(0, count)))
                sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
    }

    /// Atomically reconcile a canonical medication outcome captured after the
    /// overnight session. Historical sessions update their event ledger only;
    /// an active matching snapshot is updated in the same transaction.
    @discardableResult
    func reconcileDoseEvent(
        eventType: CanonicalDoseEventType,
        timestamp: Date,
        sessionDate: String,
        sessionId: String? = nil,
        metadata: String?,
        expectedDose1Time: Date? = nil,
        expectedDose1UnknownTime: Bool? = nil,
        onlyIfDose2Missing: Bool = false,
        onlyIfMorningOutcomeMissing: Bool = false,
        workWarning: WorkWakeWarning? = nil,
        wakeMethod: Dose2WakeKind? = nil,
        recordedAt: Date? = nil
    ) -> MedicationMutationResult {
        guard eventType == .dose1 || eventType == .dose1Skipped || eventType == .dose2 || eventType == .dose2Skipped else {
            return .failed(MedicationMutationFailure(
                operation: .reconcileDoseState,
                code: .precondition,
                stage: .preflight,
                detail: "Morning reconciliation supports Dose 1, Dose 1 skip, Dose 2, or a Dose 2 skip."
            ))
        }

        let resolvedSessionId = sessionId ?? fetchSessionId(forSessionDate: sessionDate) ?? sessionDate
        let timestampString = isoFormatter.string(from: timestamp)
        let eventId = UUID().uuidString

        return performMedicationTransaction(
            operation: .reconcileDoseState,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: timestamp,
            dose2Change: eventType == .dose1 ? nil : .init(taken: eventType == .dose2,
                recordedAt: recordedAt ?? (wakeMethod != nil && wakeMethod != .unknown ? timestamp : nowProvider()),
                method: wakeMethod)
        ) {
            try requireReadableMedicationRows(sessionId: resolvedSessionId, sessionDate: sessionDate)
            if let workWarning {
                guard workWarning.sessionId == resolvedSessionId, try loadWorkWakeSchedule().revision == workWarning.revision else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Your work schedule changed. Review the updated warning before saving.")
                }
            }
            if eventType == .dose2 || eventType == .dose2Skipped {
                guard try medicationDose1Exists(
                    sessionId: resolvedSessionId,
                    sessionDate: sessionDate
                ) else {
                    throw Self.prefixedMedicationFailure(
                        MedicationStorageInjectedFailure(
                            code: .precondition,
                            detail: "Reconcile Dose 1 before recording the Dose 2 outcome."
                        ),
                        point: .preflight
                    )
                }
            }

            if onlyIfDose2Missing, try medicationDose2Exists(sessionId: resolvedSessionId, sessionDate: sessionDate) {
                throw MedicationStorageInjectedFailure(code: .precondition, detail: "Dose 2 has already been recorded. Reload this session.")
            }
            if let expectedDose1Time {
                let originals = try checkedMedicationRows(on: sessionDate, identity: resolvedSessionId).filter {
                    $0.eventType == "dose1" && ($0.sessionId == resolvedSessionId || $0.sessionId == nil || $0.sessionId == sessionDate)
                }
                guard originals.count == 1, originals.first?.timestamp == expectedDose1Time,
                      expectedDose1UnknownTime == nil || originals.first?.hasUnknownOccurrenceTime == expectedDose1UnknownTime else {
                    throw MedicationStorageInjectedFailure(code: .precondition, detail: "Dose 1 changed. Reload before correcting this session.")
                }
            }
            let eventTypesToReplace: String
            switch eventType {
            case .dose1:
                eventTypesToReplace = "'dose1','dose1_skipped'"
            case .dose1Skipped:
                eventTypesToReplace = "'dose1','dose1_skipped','dose2','dose2_skipped'"
            case .dose2, .dose2Skipped:
                eventTypesToReplace = "'dose2','dose2_skipped'"
            case .extraDose, .snooze, .historyCorrection:
                eventTypesToReplace = "''"
            }
            let preservedMetadata = try correctionMetadata(metadata, sessionId: resolvedSessionId, sessionDate: sessionDate, eventTypes: eventTypesToReplace,
                requireMissing: onlyIfMorningOutcomeMissing)
            try executeMedicationStatement(
                "DELETE FROM dose_events WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type IN (\(eventTypesToReplace))",
                at: .delete
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
            }

            try executeMedicationStatement(
                """
                INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                at: .insert
            ) { statement in
                sqlite3_bind_text(statement, 1, eventId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, eventType.rawValue, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, timestampString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 5, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 6, preservedMetadata, -1, SQLITE_TRANSIENT)
            }

            switch eventType {
            case .dose1:
                try executeMedicationStatement(
                    "UPDATE current_session SET pending_alarm_event_id = NULL, dose1_time = ?, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?",
                    at: .update
                ) { statement in
                    sqlite3_bind_text(statement, 1, timestampString, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
                }
            case .dose1Skipped:
                try executeMedicationStatement(
                    "UPDATE current_session SET pending_alarm_event_id = NULL, dose1_time = NULL, dose2_time = NULL, dose2_skipped = 0, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?",
                    at: .update
                ) { statement in
                    sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                }
            case .dose2:
                try executeMedicationStatement(
                    """
                    UPDATE current_session
                    SET pending_alarm_event_id = NULL, dose2_time = ?, dose2_skipped = 0, updated_at = CURRENT_TIMESTAMP
                    WHERE session_id = ?
                    """,
                    at: .update
                ) { statement in
                    sqlite3_bind_text(statement, 1, timestampString, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
                }
            case .dose2Skipped:
                try executeMedicationStatement(
                    """
                    UPDATE current_session
                    SET pending_alarm_event_id = NULL, dose2_time = NULL, dose2_skipped = 1, updated_at = CURRENT_TIMESTAMP
                    WHERE session_id = ?
                    """,
                    at: .update
                ) { statement in
                    sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                }
            case .extraDose, .snooze, .historyCorrection:
                break
            }
        }
    }

    /// Update existing Dose 2 outcome annotations through the same transaction
    /// boundary used by live dose mutations.
    @discardableResult
    func updateDose2OutcomeAnnotations(
        sessionDate: String,
        dose2Metadata: String?,
        skippedMetadata: String?,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.reconcileDoseState)
        }
        return performMedicationTransaction(
            operation: .reconcileDoseState,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: nil
        ) {
            try requireReadableMedicationRows(sessionId: resolvedSessionId, sessionDate: sessionDate)
            try executeMedicationStatement(
                """
                UPDATE dose_events
                SET metadata = CASE event_type
                    WHEN 'dose2' THEN ?
                    WHEN 'dose2_skipped' THEN ?
                    ELSE metadata
                END
                WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type IN ('dose2','dose2_skipped')
                """,
                at: .update
            ) { statement in
                if let dose2Metadata {
                    sqlite3_bind_text(statement, 1, dose2Metadata, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(statement, 1)
                }
                if let skippedMetadata {
                    sqlite3_bind_text(statement, 2, skippedMetadata, -1, SQLITE_TRANSIENT)
                } else {
                    sqlite3_bind_null(statement, 2)
                }
                sqlite3_bind_text(statement, 3, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, sessionDate, -1, SQLITE_TRANSIENT)
            }
        }
    }

    /// Remove the latest snooze event for undo or rollback, then update the current snapshot count.
    @discardableResult
    public func rollbackLatestSnooze(
        toCount count: Int,
        sessionDateOverride: String? = nil,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        let sessionDate = sessionDateOverride ?? currentSessionDate()
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.rollbackSnooze)
        }
        let result = performMedicationTransaction(
            operation: .rollbackSnooze,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: nil
        ) {
            try executeMedicationStatement(
                """
                DELETE FROM dose_events
                WHERE id = (
                    SELECT id FROM dose_events
                    WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?
                    ORDER BY timestamp DESC, rowid DESC
                    LIMIT 1
                )
                """,
                at: .delete,
                requireChanges: true
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, CanonicalDoseEventType.snooze.rawValue, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                """
                UPDATE current_session
                SET pending_alarm_event_id = NULL, snooze_count = ?, updated_at = CURRENT_TIMESTAMP
                WHERE id = 1 AND session_id = ?
                """,
                at: .update,
                requireChanges: true
            ) { statement in
                sqlite3_bind_int(statement, 1, Int32(max(0, count)))
                sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
        if result.isCommitted {
            storageLog.info("Undo: Rolled back latest snooze for session \(sessionDate)")
        }
        return result
    }

    // MARK: - Undo Support Methods

    /// Use the complete, uncapped ledger. Include legacy rows in the dependency
    /// check, but never grant undo authority over a date-only alias.
    private func undoEvents(sessionId: String, sessionDate: String) throws -> [MedicationUndo.Event] {
        do {
            return try readExportRows("""
                SELECT e.id, e.event_type, e.timestamp, e.session_id, e.session_date, c.session_date,
                       c.session_start_utc, c.dose1_time, c.dose2_time, c.snooze_count, c.dose2_skipped,
                       s.start_utc, e.rowid, e.*
                FROM current_session c
                JOIN sleep_sessions s ON s.session_id = c.session_id AND s.session_date = c.session_date
                JOIN dose_events e ON e.session_id = c.session_id
                    OR ((e.session_id IS NULL OR e.session_id = e.session_date) AND e.session_date = c.session_date)
                WHERE c.id = 1 AND c.session_id = ?1 AND c.session_end_utc IS NULL AND s.end_utc IS NULL
                  AND c.terminal_state IS NULL AND s.terminal_state IS NULL
                  AND typeof(c.snooze_count) = 'integer' AND c.snooze_count >= 0
                  AND c.dose2_skipped IN (0, 1)
                ORDER BY e.rowid
                """, binding: sessionId) { row in
                let values = try (0..<sqlite3_column_count(row)).map { try StoredExportColumn(statement: row, index: $0) }
                guard let id = values[0].text, !id.isEmpty, !id.utf8.contains(0),
                      let type = values[1].text, CanonicalDoseEventType(rawValue: type) != nil,
                      let raw = values[2].text, let time = isoFormatter.date(from: raw),
                      values[3].text == sessionId, values[4].text == sessionDate, values[5].text == sessionDate else {
                    throw ExportReadError.unreadable
                }
                return MedicationUndo.Event(id: id, eventType: type, timestamp: time, revision: values)
            }
        } catch {
            throw Self.prefixedMedicationFailure(.init(code: .statement, detail: "Cannot verify the medication ledger."), point: .preflight)
        }
    }

    private func undoRevision(eventID: String, sessionId: String, sessionDate: String) throws -> MedicationUndo {
        let state = loadCurrentSessionState()
        let events = try undoEvents(sessionId: sessionId, sessionDate: sessionDate)
        let first = events.filter { $0.eventType == "dose1" }
        let second = events.filter { $0.eventType == "dose2" }
        let skips = events.filter { $0.eventType == "dose2_skipped" }
        let snoozes = events.filter { $0.eventType == "snooze" }
        guard !state.readFailed, !sessionId.isEmpty, sessionId != sessionDate,
              state.sessionId == sessionId, state.sessionDate == sessionDate,
              state.sessionEnd == nil, state.terminalState == nil, state.sessionStart != nil,
              let event = events.first(where: { $0.id == eventID }),
              let kind = CanonicalDoseEventType(rawValue: event.eventType),
              first.count == 1, first[0].timestamp == state.dose1Time,
              second.count == (kind == .dose2 ? 1 : 0), second.first?.timestamp == state.dose2Time,
              skips.count == (kind == .dose2Skipped ? 1 : 0), state.dose2Skipped == (kind == .dose2Skipped),
              snoozes.count == state.snoozeCount, kind != .dose1 || snoozes.isEmpty,
              kind != .snooze || snoozes.last?.id == eventID,
              !events.contains(where: { $0.eventType == "extra_dose" || $0.eventType == "dose1_skipped" }) else {
            throw Self.staleUndo
        }
        var diary: Data?
        if kind == .dose2 {
            let dose = try dose2ForWake(sessionId: sessionId, sessionDate: sessionDate)
            guard dose?.id == eventID else { throw Self.staleUndo }
            try requireNoCorrectionHistory(dose)
            let outcome = try checkedNightOutcome(sessionId: sessionId, sessionDate: sessionDate)
            diary = outcome.rawJSON.map { Data($0.utf8) }
        }
        return MedicationUndo(eventID: eventID, sessionId: sessionId, sessionDate: sessionDate,
                              kind: kind, events: events, dose2Diary: diary)
    }

    // A retrospective replacement may be the only surviving record of a previous skip.
    // History preserves that chain. A plain deletion would destroy it.
    private func requireNoCorrectionHistory(_ dose: DoseCore.StoredDoseEvent?) throws {
        guard let raw = dose?.metadata else { return }
        guard let metadata = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              metadata["correction"] == nil else { throw Self.staleUndo }
    }

    private static var staleUndo: MedicationStorageInjectedFailure {
        prefixedMedicationFailure(.init(code: .precondition, detail: "The dose or session changed. Review History."), point: .preflight)
    }

    func matchesMedicationUndo(_ expected: MedicationUndo) -> Bool {
        guard medicationUndo == expected else { return false }
        return (try? undoRevision(eventID: expected.eventID, sessionId: expected.sessionId,
                                  sessionDate: expected.sessionDate)) == expected
    }

    func undoMedication(_ expected: MedicationUndo) -> MedicationMutationResult {
        let update: String
        let operation: MedicationMutationOperation
        switch expected.kind {
        case .dose1:
            operation = .clearDoseSequence
            update = "dose1_time = NULL, pending_alarm_event_id = NULL"
        case .dose2:
            operation = .clearDose2
            update = "dose2_time = NULL"
        case .dose2Skipped:
            operation = .clearSkip
            update = "dose2_skipped = 0"
        case .snooze:
            operation = .rollbackSnooze
            update = "snooze_count = snooze_count - 1"
        default: return ambiguousMedicationSessionFailure(.reconcileDoseState)
        }
        return performMedicationTransaction(operation: operation, sessionId: expected.sessionId,
                                             sessionDate: expected.sessionDate, timestamp: nil,
                                             dose2Change: expected.kind == .dose2
                                                ? .init(taken: false, recordedAt: nowProvider()) : nil) {
            guard medicationUndo == expected,
                  try undoRevision(eventID: expected.eventID, sessionId: expected.sessionId,
                                   sessionDate: expected.sessionDate) == expected else { throw Self.staleUndo }
            try executeMedicationStatement("DELETE FROM dose_events WHERE id = ? AND session_id = ?",
                                           at: .delete, requireChanges: true) { row in
                sqlite3_bind_text(row, 1, expected.eventID, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(row, 2, expected.sessionId, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement("""
                UPDATE current_session SET \(update), updated_at = CURRENT_TIMESTAMP
                WHERE id = 1 AND session_id = ? AND session_end_utc IS NULL
                """, at: .update, requireChanges: true) { row in
                sqlite3_bind_text(row, 1, expected.sessionId, -1, SQLITE_TRANSIENT)
            }
        }
    }

    /// Clear dose 1 from current session (for undo)
    @discardableResult
    public func clearDose1(
        sessionDateOverride: String? = nil,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        let sessionDate = sessionDateOverride ?? currentSessionDate()
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.clearDoseSequence)
        }
        let result = performMedicationTransaction(
            operation: .clearDoseSequence,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: nil
        ) {
            try executeMedicationStatement(
                "DELETE FROM dose_events WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?",
                at: .delete
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, CanonicalDoseEventType.dose1.rawValue, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                "UPDATE current_session SET pending_alarm_event_id = NULL, dose1_time = NULL, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?",
                at: .update
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
        if result.isCommitted {
            storageLog.info("Undo: Cleared dose1 for session \(sessionDate)")
        }
        return result
    }

    /// Clear dose 2 from current session (for undo)
    @discardableResult
    public func clearDose2(
        sessionDateOverride: String? = nil,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        let sessionDate = sessionDateOverride ?? currentSessionDate()
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.clearDose2)
        }
        let result = performMedicationTransaction(
            operation: .clearDose2,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: nil,
            dose2Change: .init(taken: false, recordedAt: nowProvider())
        ) {
            let events = try undoEvents(sessionId: resolvedSessionId, sessionDate: sessionDate)
            guard events.filter({ $0.eventType == "dose2" }).count == 1,
                  !events.contains(where: { $0.eventType == "extra_dose" }) else { throw Self.staleUndo }
            try executeMedicationStatement(
                "DELETE FROM dose_events WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?",
                at: .delete, requireChanges: true
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, CanonicalDoseEventType.dose2.rawValue, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                "UPDATE current_session SET dose2_time = NULL, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?",
                at: .update, requireChanges: true
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
        if result.isCommitted {
            storageLog.info("Undo: Cleared dose2 for session \(sessionDate)")
        }
        return result
    }

    /// Clear skip status from current session (for undo)
    @discardableResult
    public func clearSkip(
        sessionDateOverride: String? = nil,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        let sessionDate = sessionDateOverride ?? currentSessionDate()
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.clearSkip)
        }
        let result = performMedicationTransaction(
            operation: .clearSkip,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: nil
        ) {
            try executeMedicationStatement(
                "DELETE FROM dose_events WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?",
                at: .delete
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, CanonicalDoseEventType.dose2Skipped.rawValue, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                "UPDATE current_session SET dose2_skipped = 0, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?",
                at: .update
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
        if result.isCommitted {
            storageLog.info("Undo: Cleared skip for session \(sessionDate)")
        }
        return result
    }

    /// Clear the full dose sequence for a session while preserving non-dose sleep events.
    /// Dose 2, extra dose, skip, and snooze state are dependent on Dose 1 and cannot remain after Dose 1 undo.
    @discardableResult
    public func clearDoseSequence(
        sessionDateOverride: String? = nil,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        let sessionDate = sessionDateOverride ?? currentSessionDate()
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.clearDoseSequence)
        }
        let result = performMedicationTransaction(
            operation: .clearDoseSequence,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: nil,
            dose2Change: .init(taken: false, recordedAt: nowProvider())
        ) {
            try executeMedicationStatement(
                "DELETE FROM dose_events WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type IN ('dose1','dose2','extra_dose','dose2_skipped','snooze')",
                at: .delete
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, sessionDate, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                """
                UPDATE current_session
                SET dose1_time = NULL, dose2_time = NULL, snooze_count = 0,
                    dose2_skipped = 0, updated_at = CURRENT_TIMESTAMP
                WHERE session_id = ?
                """,
                at: .update
            ) { statement in
                sqlite3_bind_text(statement, 1, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
        if result.isCommitted {
            storageLog.info("Undo: Cleared dose sequence for session \(sessionDate)")
        }
        return result
    }

    // MARK: - Time Editing Methods (Manual Entry Support)

    /// Update Dose 1 time for a session
    @discardableResult
    public func updateDose1Time(
        newTime: Date,
        sessionDate: String,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        let timestampStr = isoFormatter.string(from: newTime)
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.updateDose1Time)
        }
        let result = performMedicationTransaction(
            operation: .updateDose1Time,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: newTime
        ) {
            try executeMedicationStatement(
                "UPDATE dose_events SET timestamp = ? WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?",
                at: .update,
                requireChanges: true
            ) { statement in
                sqlite3_bind_text(statement, 1, timestampStr, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, CanonicalDoseEventType.dose1.rawValue, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                "UPDATE current_session SET pending_alarm_event_id = NULL, dose1_time = ?, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?",
                at: .update
            ) { statement in
                sqlite3_bind_text(statement, 1, timestampStr, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
        if result.isCommitted {
            storageLog.info("Edit: Updated dose1 time to \(timestampStr) for session \(sessionDate)")
        }
        return result
    }

    /// Update Dose 2 time for a session
    @discardableResult
    public func updateDose2Time(
        newTime: Date,
        sessionDate: String,
        sessionId: String? = nil
    ) -> MedicationMutationResult {
        let timestampStr = isoFormatter.string(from: newTime)
        guard let resolvedSessionId = medicationSessionIdentity(sessionId, sessionDate: sessionDate) else {
            return ambiguousMedicationSessionFailure(.updateDose2Time)
        }
        let result = performMedicationTransaction(
            operation: .updateDose2Time,
            sessionId: resolvedSessionId,
            sessionDate: sessionDate,
            timestamp: newTime
        ) {
            try executeMedicationStatement(
                "UPDATE dose_events SET timestamp = ? WHERE (session_id = ? OR ((session_id IS NULL OR session_id = session_date) AND session_date = ?)) AND event_type = ?",
                at: .update,
                requireChanges: true
            ) { statement in
                sqlite3_bind_text(statement, 1, timestampStr, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 3, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 4, CanonicalDoseEventType.dose2.rawValue, -1, SQLITE_TRANSIENT)
            }
            try executeMedicationStatement(
                "UPDATE current_session SET dose2_time = ?, updated_at = CURRENT_TIMESTAMP WHERE session_id = ?",
                at: .update
            ) { statement in
                sqlite3_bind_text(statement, 1, timestampStr, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, resolvedSessionId, -1, SQLITE_TRANSIENT)
            }
        }
        if result.isCommitted {
            storageLog.info("Edit: Updated dose2 time to \(timestampStr) for session \(sessionDate)")
        }
        return result
    }

    /// Update sleep event time
    public func updateSleepEventTime(eventId: String, newTime: Date) {
        let timestampStr = isoFormatter.string(from: newTime)

        let updateSQL = "UPDATE sleep_events SET timestamp = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, updateSQL, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, timestampStr, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, eventId, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }

        storageLog.info("Edit: Updated event \(eventId) time to \(timestampStr)")
    }

    /// Update notes on a sleep event. Pass nil or empty string to clear.
    public func updateSleepEventNotes(eventId: String, notes: String?) {
        let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNotes: String? = (trimmed?.isEmpty == true) ? nil : trimmed

        let updateSQL = "UPDATE sleep_events SET notes = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, updateSQL, -1, &stmt, nil) == SQLITE_OK {
            if let n = finalNotes {
                sqlite3_bind_text(stmt, 1, n, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            sqlite3_bind_text(stmt, 2, eventId, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }

        storageLog.info("Edit: Updated event \(eventId) notes (len=\(finalNotes?.count ?? 0))")
    }

    /// Update metadata JSON for a stored dose event.
    public func updateDoseEventMetadata(eventId: String, metadata: String?) {
        let updateSQL = "UPDATE dose_events SET metadata = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, updateSQL, -1, &stmt, nil) == SQLITE_OK {
            if let metadata {
                sqlite3_bind_text(stmt, 1, metadata, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            sqlite3_bind_text(stmt, 2, eventId, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    // MARK: - Internal Dose Helpers

    @discardableResult
    private func insertDoseEventInternal(eventType: CanonicalDoseEventType, timestamp: Date, sessionDate: String? = nil, sessionId: String? = nil, metadata: String? = nil) -> Bool {
        let sql = """
        INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata)
        VALUES (?, ?, ?, ?, ?, ?)
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(stmt) }

        let id = UUID().uuidString
        let sessionDate = sessionDate ?? sessionDateString(for: timestamp)
        let resolvedSessionId = sessionId ?? sessionDate
        let timestampStr = isoFormatter.string(from: timestamp)

        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, eventType.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, timestampStr, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, sessionDate, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 5, resolvedSessionId, -1, SQLITE_TRANSIENT)

        if let metadata = metadata {
            sqlite3_bind_text(stmt, 6, metadata, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 6)
        }

        if sqlite3_step(stmt) == SQLITE_DONE {
            storageLog.debug("Dose event saved: \(eventType.rawValue, privacy: .private)")
            return true
        }
        return false
    }

    /// Insert a dose event (Dose 1 or Dose 2)
    /// Returns true if successful, false if duplicate (unless force=true)
    public func saveDoseEvent(type: String, timestamp: Date, isHazard: Bool = false) -> Bool {
        guard let eventType = CanonicalDoseEventType(canonicalizing: type), eventType.countsAsTakenDose else {
            storageLog.warning("Rejected non-canonical dose event type: \(type, privacy: .private)")
            return false
        }

        let sessionDate = currentSessionDate()
        let resolvedSessionId = fetchSessionId(forSessionDate: sessionDate) ?? sessionDate

        // Check for existing dose of this type in this session
        if !isHazard && hasDose(type: eventType.rawValue, sessionDate: sessionDate) {
            storageLog.warning("Dose \(eventType.rawValue, privacy: .private) already exists for \(sessionDate). Use isHazard=true to force log.")
            return false
        }

        let metadata = isHazard ? #"{"is_hazard":true}"# : nil
        let timestampStr = isoFormatter.string(from: timestamp)
        let saved = insertDoseEventInternal(eventType: eventType, timestamp: timestamp, sessionDate: sessionDate, sessionId: resolvedSessionId, metadata: metadata)
        storageLog.debug("Dose event save requested: \(eventType.rawValue, privacy: .private) at \(timestampStr, privacy: .private) hazard=\(isHazard)")
        return saved
    }

    /// Check if a dose type already exists for a session
    public func hasDose(type: String, sessionDate: String) -> Bool {
        guard let eventType = CanonicalDoseEventType(canonicalizing: type) else { return false }
        let sql = "SELECT count(*) FROM dose_events WHERE session_date = ? AND event_type = ?"
        var stmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, eventType.rawValue, -1, SQLITE_TRANSIENT)

        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int(stmt, 0) > 0
        }
        return false
    }

    public struct DoseStateInvariantViolation: Equatable {
        public let code: String
        public let message: String

        public init(code: String, message: String) {
            self.code = code
            self.message = message
        }
    }

    public func validateActiveDoseStateInvariant() -> [DoseStateInvariantViolation] {
        do { return try checkedMedicationEvidence(for: currentSessionDate()).violations }
        catch { return [.init(code: "medication_read_unavailable", message: "Medication evidence could not be verified")] }
    }

    func activeDoseViolations(snapshot: CurrentSessionState, events: [DoseCore.StoredDoseEvent]) -> [DoseStateInvariantViolation] {
        let hasSnapshotDoseState = snapshot.dose1Time != nil
            || snapshot.dose2Time != nil
            || snapshot.dose2Skipped
            || snapshot.snoozeCount > 0

        guard snapshot.sessionDate != nil else {
            return hasSnapshotDoseState
                ? [DoseStateInvariantViolation(
                    code: "active_session_missing_date",
                    message: "current_session has dose state without session_date"
                )]
                : []
        }

        guard snapshot.sessionEnd == nil else { return [] }

        let dose1Events = events.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 }
        let dose2Events = events.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2 }
        let extraDoseEvents = events.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == .extraDose }
        let skippedEvents = events.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2Skipped }
        let snoozeEvents = events.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == .snooze }
        let unknownDoseEvents = events.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == nil }
        let nonCanonicalEvents = events.compactMap { event -> String? in
            guard let canonical = CanonicalDoseEventType(canonicalizing: event.eventType),
                  canonical.rawValue != event.eventType else { return nil }
            return "\(event.eventType)->\(canonical.rawValue)"
        }

        var violations: [DoseStateInvariantViolation] = []

        if !unknownDoseEvents.isEmpty {
            let names = Set(unknownDoseEvents.map(\.eventType)).sorted().joined(separator: ",")
            violations.append(DoseStateInvariantViolation(
                code: "unknown_dose_event_type",
                message: "active session has unknown dose event type(s): \(names)"
            ))
        }

        if !nonCanonicalEvents.isEmpty {
            let names = Set(nonCanonicalEvents).sorted().joined(separator: ",")
            violations.append(DoseStateInvariantViolation(
                code: "non_canonical_dose_event_type",
                message: "active session has non-canonical dose event type(s): \(names)"
            ))
        }

        if dose1Events.count > 1 {
            violations.append(DoseStateInvariantViolation(
                code: "duplicate_dose1_events",
                message: "active session has \(dose1Events.count) dose1 events"
            ))
        }

        if dose2Events.count > 1 {
            violations.append(DoseStateInvariantViolation(
                code: "duplicate_dose2_events",
                message: "active session has \(dose2Events.count) dose2 events"
            ))
        }

        if snapshot.dose1Time == nil, !dose1Events.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "dose1_event_without_snapshot",
                message: "dose_events has dose1 but current_session.dose1_time is empty"
            ))
        }

        if snapshot.dose1Time != nil, dose1Events.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "dose1_snapshot_without_event",
                message: "current_session.dose1_time is set but dose_events has no dose1"
            ))
        }

        if let snapshotDose1 = snapshot.dose1Time,
           let eventDose1 = dose1Events.first?.timestamp,
           !doseInvariantTimestampsMatch(snapshotDose1, eventDose1) {
            violations.append(DoseStateInvariantViolation(
                code: "dose1_timestamp_mismatch",
                message: "current_session.dose1_time does not match dose_events.dose1 timestamp"
            ))
        }

        if snapshot.dose2Time == nil, !dose2Events.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "dose2_event_without_snapshot",
                message: "dose_events has dose2 but current_session.dose2_time is empty"
            ))
        }

        if snapshot.dose2Time != nil, dose2Events.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "dose2_snapshot_without_event",
                message: "current_session.dose2_time is set but dose_events has no dose2"
            ))
        }

        if let snapshotDose2 = snapshot.dose2Time,
           let eventDose2 = dose2Events.first?.timestamp,
           !doseInvariantTimestampsMatch(snapshotDose2, eventDose2) {
            violations.append(DoseStateInvariantViolation(
                code: "dose2_timestamp_mismatch",
                message: "current_session.dose2_time does not match dose_events.dose2 timestamp"
            ))
        }

        if !dose2Events.isEmpty, dose1Events.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "dose2_without_dose1",
                message: "dose_events has dose2 before a canonical dose1"
            ))
        }

        if !extraDoseEvents.isEmpty, dose2Events.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "extra_dose_without_dose2",
                message: "dose_events has extra_dose before a canonical dose2"
            ))
        }

        if (snapshot.snoozeCount > 0 || !snoozeEvents.isEmpty), dose1Events.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "snooze_without_dose1",
                message: "active session has snooze state before a canonical dose1"
            ))
        }

        if snapshot.snoozeCount > 0, snoozeEvents.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "snooze_snapshot_without_event",
                message: "current_session.snooze_count is set but dose_events has no snooze"
            ))
        }

        if snapshot.snoozeCount == 0, !snoozeEvents.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "snooze_event_without_snapshot",
                message: "dose_events has snooze but current_session.snooze_count is zero"
            ))
        }

        if snapshot.dose2Skipped, skippedEvents.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "skip_snapshot_without_event",
                message: "current_session.dose2_skipped is set but dose_events has no dose2_skipped"
            ))
        }

        if !snapshot.dose2Skipped, !skippedEvents.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "skip_event_without_snapshot",
                message: "dose_events has dose2_skipped but current_session.dose2_skipped is false"
            ))
        }

        if snapshot.dose2Skipped, snapshot.dose2Time != nil {
            violations.append(DoseStateInvariantViolation(
                code: "dose2_time_and_skip_snapshot",
                message: "current_session has both dose2_time and dose2_skipped"
            ))
        }

        if !dose2Events.isEmpty, !skippedEvents.isEmpty {
            violations.append(DoseStateInvariantViolation(
                code: "dose2_event_and_skip_event",
                message: "dose_events has both dose2 and dose2_skipped"
            ))
        }

        return violations
    }

    private func doseInvariantTimestampsMatch(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) <= 0.001
    }
}
