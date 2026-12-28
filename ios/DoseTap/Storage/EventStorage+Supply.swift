import Foundation
import SQLite3
import DoseCore

enum SupplyStorageError: LocalizedError {
    case unavailable, invalid
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Supply information could not be saved or loaded. Please retry."
        case .invalid: return "This supply record is invalid or uses an unsupported version."
        }
    }
}

struct SupplyUsageSummary: Equatable {
    let recordedNights: Int
    let recordedDoses: Int
    let excludedRows: Int
}

private typealias SupplyDoseRow = (id: String, rawType: String, type: CanonicalDoseEventType?, time: Date, day: String,
                                   session: String?, conflictingIdentity: Bool, amountMg: Int?, nonExactTime: Bool)

extension EventStorage {
    /// Both supply projections use the same checked logical-date groups, including
    /// legacy identities and event aliases. An ambiguous group cannot allocate stock.
    func supplyDoseEvidence() throws -> [SupplyDoseEvidence] {
        try supplyDoseGroups().flatMap { group -> [SupplyDoseEvidence] in
            guard unambiguousSupplyGroup(group) else { return [] }
            return group.compactMap { row in
                guard let type = row.type, type.countsAsTakenDose, let session = row.session else { return nil }
                return SupplyDoseEvidence(eventID: row.id, sessionID: session, eventType: type.rawValue, occurredAt: row.time)
            }
        }.sorted { $0.occurredAt == $1.occurredAt ? $0.eventID < $1.eventID : $0.occurredAt > $1.occurredAt }
    }

    func supplyUsage(since: Date, through: Date) throws -> SupplyUsageSummary {
        guard since.timeIntervalSince1970.isFinite, through.timeIntervalSince1970.isFinite,
              since <= through else { throw SupplyStorageError.invalid }
        var nights = 0, doses = 0, excluded = 0
        for group in try supplyDoseGroups() {
            let candidates = group.filter { $0.type?.countsAsTakenDose == true && since <= $0.time && $0.time <= through }
            guard !candidates.isEmpty else { continue }
            if unambiguousSupplyGroup(group) { nights += 1; doses += candidates.count }
            else { excluded += candidates.count }
        }
        return SupplyUsageSummary(recordedNights: nights, recordedDoses: doses, excludedRows: excluded)
    }

    private func unambiguousSupplyGroup(_ group: [SupplyDoseRow]) -> Bool {
        Set(group.compactMap(\.session)).count == 1
            && !group.contains { $0.conflictingIdentity || $0.session == nil || $0.session == $0.day }
            && group.filter { $0.type == .dose1 }.count <= 1
            && group.filter { $0.type == .dose2 }.count <= 1
    }

    /// Per-night summary of unambiguous taken/skipped doses for supply estimation.
    func supplyNightDoseRecords() throws -> [SupplyNightDoseRecord] {
        var result: [SupplyNightDoseRecord] = []
        for group in try supplyDoseGroups() {
            guard unambiguousSupplyGroup(group), let day = group.first?.day else { continue }
            var rec = SupplyNightDoseRecord(sessionDay: day)
            for row in group {
                switch row.type {
                case .dose1:
                    rec.dose1Taken = true
                    rec.dose1OccurredAt = row.nonExactTime ? nil : row.time
                    if let mg = row.amountMg { rec.dose1AmountMg = mg }
                case .dose2:
                    rec.dose2Taken = true
                    rec.dose2OccurredAt = row.nonExactTime ? nil : row.time
                    if let mg = row.amountMg { rec.dose2AmountMg = mg }
                case .dose1Skipped:
                    rec.dose1Skipped = true
                case .dose2Skipped:
                    rec.dose2Skipped = true
                case .extraDose:
                    rec.extraDosesMg.append(row.amountMg)
                default:
                    if row.rawType == "dose1_skipped" || row.rawType == "no_medication" {
                        rec.dose1Skipped = true
                    }
                }
            }
            if rec.hasAnyRecord { result.append(rec) }
        }
        return result.sorted { $0.sessionDay < $1.sessionDay }
    }

    /// One SELECT supplies the snapshot; conflicts outside the requested time
    /// range still participate in date/session identity and duplicate checks.
    private func supplyDoseGroups() throws -> [[SupplyDoseRow]] {
        let full = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let civil = DateFormatter()
        civil.locale = Locale(identifier: "en_US_POSIX"); civil.timeZone = TimeZone(secondsFromGMT: 0)
        civil.dateFormat = "yyyy-MM-dd"; civil.isLenient = false
        let rows = try readExportRows("""
        WITH identities AS (
            SELECT session_id, session_date FROM dose_events
            UNION SELECT session_id, session_date FROM sleep_sessions
            UNION SELECT session_id, session_date FROM current_session
        ), identity_counts AS (
            SELECT session_date, COUNT(DISTINCT session_id) AS n FROM identities
            WHERE session_id IS NOT NULL AND session_id != session_date GROUP BY session_date
        ), session_date_counts AS (
            SELECT session_id, COUNT(DISTINCT session_date) AS n FROM identities
            WHERE session_id IS NOT NULL AND session_id != session_date GROUP BY session_id
        )
        SELECT e.id, e.event_type, e.timestamp, e.session_date, e.session_id, COALESCE(i.n, 0), COALESCE(d.n, 0), e.metadata
        FROM dose_events e LEFT JOIN identity_counts i ON i.session_date = e.session_date
        LEFT JOIN session_date_counts d ON d.session_id = e.session_id
        """) { stmt in
            func text(_ column: Int32, allowEmpty: Bool = false) throws -> String {
                guard sqlite3_column_type(stmt, column) == SQLITE_TEXT, let pointer = sqlite3_column_text(stmt, column),
                      let value = String(bytes: UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(stmt, column))), encoding: .utf8),
                      allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SupplyStorageError.invalid }
                return value
            }
            let id = try text(0)
            let type = try text(1), rawTime = try text(2), day = try text(3)
            guard let time = fractional.date(from: rawTime) ?? full.date(from: rawTime), time.timeIntervalSince1970.isFinite,
                  day.count == 10, let date = civil.date(from: day), civil.string(from: date) == day else { throw SupplyStorageError.invalid }
            let session: String?
            if sqlite3_column_type(stmt, 4) == SQLITE_NULL { session = nil }
            else { let raw = try text(4, allowEmpty: true); session = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw }
            guard sqlite3_column_type(stmt, 5) == SQLITE_INTEGER, sqlite3_column_type(stmt, 6) == SQLITE_INTEGER else { throw SupplyStorageError.invalid }
            var parsedMg: Int? = nil
            var nonExactTime = false
            if sqlite3_column_type(stmt, 7) == SQLITE_TEXT, let rawMeta = try? text(7, allowEmpty: true),
               let data = rawMeta.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let mg = obj["amount_mg"] as? Int, mg > 0 { parsedMg = mg }
                else if let mg = obj["dose_mg"] as? Int, mg > 0 { parsedMg = mg }
                if let precision = obj["time_precision"] as? String,
                   precision == "unknown" || precision == "approximate" {
                    nonExactTime = true
                }
            }
            return (id: id, rawType: type, type: CanonicalDoseEventType(canonicalizing: type), time: time, day: day, session: session,
                    conflictingIdentity: sqlite3_column_int64(stmt, 5) != 1 || sqlite3_column_int64(stmt, 6) != 1,
                    amountMg: parsedMg, nonExactTime: nonExactTime)
        }
        return Array(Dictionary(grouping: rows, by: \.day).values)
    }

    func loadSupply() throws -> SupplyBackup {
        guard databaseInitializationFailure == nil, db != nil else { throw SupplyStorageError.unavailable }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT payload FROM supply_state WHERE id = 1", -1, &statement, nil) == SQLITE_OK,
              let statement else { throw SupplyStorageError.unavailable }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return SupplyBackup() }
        guard result == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw SupplyStorageError.unavailable }
        let value = try JSONDecoder().decode(SupplyBackup.self, from: Data(String(cString: text).utf8))
        guard value.isValid else { throw SupplyStorageError.invalid }
        return value
    }

    /// One SQLite statement commits reminder and bottle records atomically.
    func saveSupply(_ value: SupplyBackup) throws {
        guard value.isValid else { throw SupplyStorageError.invalid }
        guard databaseInitializationFailure == nil, db != nil else { throw SupplyStorageError.unavailable }
        let payload = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO supply_state (id, payload) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET payload = excluded.payload", -1, &statement, nil) == SQLITE_OK,
              let statement else { throw SupplyStorageError.unavailable }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, payload, -1, SQLITE_TRANSIENT) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_DONE else { throw SupplyStorageError.unavailable }
    }
}

extension SessionRepository {
    func supplyDoseEvidence() throws -> [SupplyDoseEvidence] { try storage.supplyDoseEvidence() }
    func validateSupplyDose(_ evidence: SupplyDoseEvidence) throws {
        guard try storage.supplyDoseEvidence().contains(evidence) else { throw SupplyQuantityError.conflict }
    }
    func supplyUsage(since: Date, through: Date) throws -> SupplyUsageSummary {
        try storage.supplyUsage(since: since, through: through)
    }
    func supplyNightDoseRecords() throws -> [SupplyNightDoseRecord] {
        try storage.supplyNightDoseRecords()
    }
    func loadSupply() throws -> SupplyBackup { try storage.loadSupply() }
    func saveSupply(_ value: SupplyBackup) throws {
        try storage.saveSupply(value)
        supplyGeneration &+= 1
        sessionDidChange.send()
    }
}
