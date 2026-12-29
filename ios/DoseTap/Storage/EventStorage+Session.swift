import Foundation
import SQLite3
import DoseCore

@MainActor
extension EventStorage {
    // MARK: - Current Session State
    
    /// Start a new sleep session and reset current_session fields.
    public func startSession(sessionId: String, sessionDate: String, start: Date) {
        let insertSQL = """
        INSERT OR IGNORE INTO current_session (id, session_date, dose1_time, dose2_time, snooze_count, dose2_skipped, updated_at)
        VALUES (1, ?, NULL, NULL, 0, 0, CURRENT_TIMESTAMP)
        """
        
        var insertStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(insertStmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
            sqlite3_step(insertStmt)
            sqlite3_finalize(insertStmt)
        }
        
        let startStr = isoFormatter.string(from: start)
        let updateSQL = """
        UPDATE current_session
        SET pending_alarm_event_id = NULL, session_date = ?,
            session_id = ?,
            session_start_utc = ?,
            session_end_utc = NULL,
            terminal_state = NULL,
            dose1_time = NULL,
            dose2_time = NULL,
            snooze_count = 0,
            dose2_skipped = 0,
            updated_at = CURRENT_TIMESTAMP
        WHERE id = 1
        """
        
        var updateStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(updateStmt) }
        
        sqlite3_bind_text(updateStmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(updateStmt, 2, sessionId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(updateStmt, 3, startStr, -1, SQLITE_TRANSIENT)
        sqlite3_step(updateStmt)
        
        upsertSleepSession(sessionId: sessionId, sessionDate: sessionDate, start: start, end: nil, terminalState: nil)
    }
    
    /// Close an active sleep session and persist terminal state.
    public func closeSession(sessionId: String, sessionDate: String, end: Date, terminalState: String) {
        let endStr = isoFormatter.string(from: end)
        let updateSQL = """
        UPDATE current_session
        SET pending_alarm_event_id = NULL, session_end_utc = ?,
            terminal_state = ?,
            updated_at = CURRENT_TIMESTAMP
        WHERE id = 1 AND session_id = ?
        """
        
        var updateStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(updateStmt) }
        
        sqlite3_bind_text(updateStmt, 1, endStr, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(updateStmt, 2, terminalState, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(updateStmt, 3, sessionId, -1, SQLITE_TRANSIENT)
        sqlite3_step(updateStmt)
        
        upsertSleepSession(sessionId: sessionId, sessionDate: sessionDate, start: nil, end: end, terminalState: terminalState)
    }

    /// Close the matching historical session. A different current session is untouched.
    public func closeHistoricalSession(sessionId: String, sessionDate: String, end: Date, terminalState: String) {
        let endStr = isoFormatter.string(from: end)
        let updateSQL = """
        UPDATE sleep_sessions
        SET end_utc = ?, terminal_state = ?, updated_at = CURRENT_TIMESTAMP
        WHERE session_id = ?
        """
        
        var updateStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(updateStmt, 1, endStr, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(updateStmt, 2, terminalState, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(updateStmt, 3, sessionId, -1, SQLITE_TRANSIENT)
            sqlite3_step(updateStmt)
            sqlite3_finalize(updateStmt)
        }
        
        if sqlite3_changes(db) == 0 {
            let insertSQL = """
            INSERT OR IGNORE INTO sleep_sessions (session_id, session_date, start_utc, end_utc, terminal_state, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
            """
            
            var insertStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(insertStmt, 1, sessionId, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insertStmt, 2, sessionDate, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insertStmt, 3, endStr, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insertStmt, 4, endStr, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(insertStmt, 5, terminalState, -1, SQLITE_TRANSIENT)
                sqlite3_step(insertStmt)
                sqlite3_finalize(insertStmt)
            }
        }
        
        let currentSQL = """
        UPDATE current_session
        SET session_end_utc = ?, terminal_state = ?, updated_at = CURRENT_TIMESTAMP
        WHERE session_id = ?
        """
        var currentStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, currentSQL, -1, &currentStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(currentStmt, 1, endStr, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(currentStmt, 2, terminalState, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(currentStmt, 3, sessionId, -1, SQLITE_TRANSIENT)
            sqlite3_step(currentStmt)
            sqlite3_finalize(currentStmt)
        }
    }

    /// Called only in the transaction that proved the contradiction. Both writes
    /// and the checked readback must succeed before any recovery is published.
    private func markCurrentSessionInvalid(sessionDate: String, sessionId: String, endedAt: Date) throws {
        let end = isoFormatter.string(from: endedAt)
        try executeMedicationStatement("""
            UPDATE current_session
            SET session_id = ?1, session_end_utc = ?2, terminal_state = 'invalid_dose_state',
                updated_at = CURRENT_TIMESTAMP
            WHERE id = 1 AND session_date = ?3 AND COALESCE(session_id, session_date) = ?1
              AND session_end_utc IS NULL
            """, at: .update, requireChanges: true) { row in
            sqlite3_bind_text(row, 1, sessionId, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(row, 2, end, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(row, 3, sessionDate, -1, SQLITE_TRANSIENT)
        }
        try executeMedicationStatement("""
            INSERT INTO sleep_sessions (session_id, session_date, start_utc, end_utc, terminal_state)
            SELECT session_id, session_date, COALESCE(session_start_utc, session_end_utc),
                   session_end_utc, terminal_state FROM current_session WHERE id = 1
            ON CONFLICT(session_id) DO UPDATE SET end_utc = excluded.end_utc,
                terminal_state = excluded.terminal_state, updated_at = CURRENT_TIMESTAMP
            WHERE sleep_sessions.session_date = excluded.session_date
            """, at: .update, requireChanges: true)
    }

    private func upsertSleepSession(
        sessionId: String,
        sessionDate: String,
        start: Date?,
        end: Date?,
        terminalState: String?
    ) {
        let sql = """
        INSERT OR IGNORE INTO sleep_sessions (session_id, session_date, start_utc, end_utc, terminal_state, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
        """
        
        var insertStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &insertStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(insertStmt, 1, sessionId, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(insertStmt, 2, sessionDate, -1, SQLITE_TRANSIENT)
            if let start = start {
                sqlite3_bind_text(insertStmt, 3, isoFormatter.string(from: start), -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(insertStmt, 3)
            }
            if let end = end {
                sqlite3_bind_text(insertStmt, 4, isoFormatter.string(from: end), -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(insertStmt, 4)
            }
            if let terminalState = terminalState {
                sqlite3_bind_text(insertStmt, 5, terminalState, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(insertStmt, 5)
            }
            sqlite3_step(insertStmt)
            sqlite3_finalize(insertStmt)
        }
        
        let updateSQL = """
        UPDATE sleep_sessions
        SET start_utc = COALESCE(start_utc, ?),
            end_utc = ?,
            terminal_state = ?,
            updated_at = CURRENT_TIMESTAMP
        WHERE session_id = ?
        """
        
        var updateStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(updateStmt) }
        
        if let start = start {
            sqlite3_bind_text(updateStmt, 1, isoFormatter.string(from: start), -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(updateStmt, 1)
        }
        if let end = end {
            sqlite3_bind_text(updateStmt, 2, isoFormatter.string(from: end), -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(updateStmt, 2)
        }
        if let terminalState = terminalState {
            sqlite3_bind_text(updateStmt, 3, terminalState, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(updateStmt, 3)
        }
        sqlite3_bind_text(updateStmt, 4, sessionId, -1, SQLITE_TRANSIENT)
        
        sqlite3_step(updateStmt)
    }
    
    /// Update current session state in database
    /// Uses UPSERT pattern to ensure single row exists
    func updateCurrentSession(
        sessionDate: String? = nil,
        sessionId: String? = nil,
        dose1Time: Date? = nil,
        dose2Time: Date? = nil,
        snoozeCount: Int? = nil,
        dose2Skipped: Bool? = nil
    ) {
        let sessionDate = sessionDate ?? currentSessionDate()

        var existingSessionDate: String?
        let existingSQL = "SELECT session_date FROM current_session WHERE id = 1"
        var existingStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, existingSQL, -1, &existingStmt, nil) == SQLITE_OK {
            if sqlite3_step(existingStmt) == SQLITE_ROW {
                existingSessionDate = sqlite3_column_text(existingStmt, 0).map { String(cString: $0) }
            }
        }
        sqlite3_finalize(existingStmt)

        let needsReset = (existingSessionDate != nil && existingSessionDate != sessionDate)
        if needsReset {
            let resetSQL = """
            UPDATE current_session
            SET pending_alarm_event_id = NULL, dose1_time = NULL,
                dose2_time = NULL,
                snooze_count = 0,
                dose2_skipped = 0,
                session_start_utc = NULL,
                session_end_utc = NULL,
                terminal_state = NULL,
                updated_at = CURRENT_TIMESTAMP
            WHERE id = 1
            """
            var resetStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, resetSQL, -1, &resetStmt, nil) == SQLITE_OK {
                sqlite3_step(resetStmt)
            }
            sqlite3_finalize(resetStmt)
            storageLog.info("EventStorage: Reset stale current_session for new session_date \(sessionDate)")
        }
        
        // First, ensure a row exists for this session
        let insertSQL = """
        INSERT OR IGNORE INTO current_session (id, session_date, dose1_time, dose2_time, snooze_count, dose2_skipped, updated_at)
        VALUES (1, ?, NULL, NULL, 0, 0, CURRENT_TIMESTAMP)
        """
        
        var insertStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, insertSQL, -1, &insertStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(insertStmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
            sqlite3_step(insertStmt)
            sqlite3_finalize(insertStmt)
        }
        
        // Build dynamic update based on provided parameters
        var updates: [String] = ["session_date = ?", "updated_at = CURRENT_TIMESTAMP"]
        var values: [Any] = [sessionDate]
        
        if let sessionId = sessionId {
            updates.append("session_id = ?")
            values.append(sessionId)
        }
        
        if let dose1Time = dose1Time {
            updates.append("dose1_time = ?")
            values.append(isoFormatter.string(from: dose1Time))
        }
        
        if let dose2Time = dose2Time {
            updates.append("dose2_time = ?")
            values.append(isoFormatter.string(from: dose2Time))
        }
        
        if let snoozeCount = snoozeCount {
            updates.append("snooze_count = ?")
            values.append(snoozeCount)
        }
        
        if let dose2Skipped = dose2Skipped {
            updates.append("dose2_skipped = ?")
            values.append(dose2Skipped ? 1 : 0)
        }
        
        let updateSQL = "UPDATE current_session SET \(updates.joined(separator: ", ")) WHERE id = 1"
        
        var updateStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else {
            storageLog.error("Failed to prepare session update")
            return
        }
        defer { sqlite3_finalize(updateStmt) }
        
        // Bind values
        for (index, value) in values.enumerated() {
            let bindIndex = Int32(index + 1)
            if let stringValue = value as? String {
                sqlite3_bind_text(updateStmt, bindIndex, stringValue, -1, SQLITE_TRANSIENT)
            } else if let intValue = value as? Int {
                sqlite3_bind_int(updateStmt, bindIndex, Int32(intValue))
            }
        }
        
        if sqlite3_step(updateStmt) == SQLITE_DONE {
            storageLog.debug("Current session updated")
        } else {
            storageLog.error("Failed to update session: \(String(cString: sqlite3_errmsg(self.db)))")
        }
    }
    
    enum MedicationReadError: Error { case incomplete }

    /// A read failure throws. A successful read can be empty, valid or contradictory.
    /// An effective History row outside the active projection never reopens that night.
    struct MedicationEvidence {
        let snapshot: CurrentSessionState
        let activeEvents: [DoseCore.StoredDoseEvent]
        let hasUnprojectedMedication: Bool
        let isVerifiedMorningClosed: Bool
        let violations: [DoseStateInvariantViolation]
        var recoveredSessionID: String?

        var activeID: String? {
            snapshot.sessionEnd == nil ? (snapshot.sessionId ?? snapshot.sessionDate) : nil
        }
    }

    private func medicationText(_ row: OpaquePointer, _ column: Int32) throws -> String? {
        if sqlite3_column_type(row, column) == SQLITE_NULL { return nil }
        guard sqlite3_column_type(row, column) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(row, column),
              let value = String(bytes: UnsafeBufferPointer(start: pointer,
                count: Int(sqlite3_column_bytes(row, column))), encoding: .utf8),
              !value.isEmpty, !value.utf8.contains(0) else { throw MedicationReadError.incomplete }
        return value
    }

    private func validMedicationDay(_ text: String) -> Bool {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, text.range(of: #"^\d{4}-\d\d-\d\d\z"#, options: .regularExpression) != nil else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return DateComponents(year: parts[0], month: parts[1], day: parts[2]).isValidDate(in: calendar)
    }

    private func medicationDate(_ row: OpaquePointer, _ column: Int32) throws -> Date? {
        guard let text = try medicationText(row, column) else { return nil }
        // The Foundation parsers also accept some valid prefixes with trailing garbage.
        guard validMedicationDay(String(text.prefix(10))),
              text.range(of: #"^\d{4}-\d\d-\d\dT(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?(?:Z|[+-]\d\d:?\d\d)\z"#,
                         options: .regularExpression) != nil,
              let date = isoFormatter.date(from: text) ?? ISO8601DateFormatter().date(from: text),
              date.timeIntervalSince1970.isFinite else { throw MedicationReadError.incomplete }
        return date
    }

    private func readCurrentMedicationSnapshot() throws -> CurrentSessionState? {
        let rows: [CurrentSessionState] = try readExportRows("""
            SELECT session_id, session_date, session_start_utc, session_end_utc,
                   dose1_time, dose2_time, snooze_count, dose2_skipped, terminal_state
            FROM current_session WHERE id = 1
            """) { row in
            guard let night = try medicationText(row, 1),
                  validMedicationDay(night),
                  sqlite3_column_type(row, 6) == SQLITE_INTEGER,
                  (0...Int64(Int32.max)).contains(sqlite3_column_int64(row, 6)),
                  sqlite3_column_type(row, 7) == SQLITE_INTEGER,
                  (0...1).contains(sqlite3_column_int64(row, 7)) else { throw MedicationReadError.incomplete }
            return try CurrentSessionState(
                sessionId: medicationText(row, 0), sessionDate: night,
                sessionStart: medicationDate(row, 2), sessionEnd: medicationDate(row, 3),
                dose1Time: medicationDate(row, 4), dose2Time: medicationDate(row, 5),
                snoozeCount: Int(sqlite3_column_int(row, 6)), dose2Skipped: sqlite3_column_int(row, 7) == 1,
                terminalState: medicationText(row, 8))
        }
        return rows.first
    }

    /// Called inside the same read transaction as the checked morning snapshot.
    /// A late check-in must not reopen current_session or move either end time.
    func linkedClosedNight(history: HistoryRecordSnapshot, terminal: String) throws -> ClosedNightReview? {
        let sessions: [String?] = try readExportRows("""
            SELECT CASE WHEN s.session_id = c.session_id AND s.session_date = c.session_date
                         AND s.end_utc IS NOT NULL THEN s.terminal_state END
            FROM sleep_sessions s JOIN current_session c ON c.id = 1
            WHERE s.session_date = c.session_date OR s.session_id = c.session_id
            """) { try medicationText($0, 0) }
        guard sessions.count == 1, let status = sessions[0],
              status == terminal || status == "checkin_completed" else { return nil }
        let morningIDs: [String?] = try readExportRows("""
            SELECT CASE WHEN m.session_id = c.session_id AND m.session_date = c.session_date THEN m.id END
            FROM morning_checkins m JOIN current_session c ON c.id = 1
            WHERE m.session_date = c.session_date OR m.session_id = c.session_id
            """) { try medicationText($0, 0) }
        let checkIn: StoredMorningCheckIn?
        if morningIDs.isEmpty {
            guard status != "checkin_completed", terminal != "checkin_completed" else { return nil }
            checkIn = nil
        } else {
            guard morningIDs.count == 1, let id = morningIDs[0],
                  let record = fetchStoredMorningCheckIn(sessionKey: history.sessionId),
                  record.id == id, record.sessionId == history.sessionId,
                  record.sessionDate == history.sessionDate else { return nil }
            checkIn = record
        }
        return ClosedNightReview(id: history.sessionId, sessionDate: history.sessionDate,
                                 events: history.events, checkIn: checkIn)
    }

    private func emptyMedicationSnapshot(readFailed: Bool) -> CurrentSessionState {
        CurrentSessionState(sessionId: nil, sessionDate: nil, sessionStart: nil, sessionEnd: nil,
            dose1Time: nil, dose2Time: nil, snoozeCount: 0, dose2Skipped: false,
            terminalState: nil, readFailed: readFailed)
    }

    public func loadCurrentSessionState() -> CurrentSessionState {
        do { return try readCurrentMedicationSnapshot() ?? emptyMedicationSnapshot(readFailed: false) }
        catch { return emptyMedicationSnapshot(readFailed: true) }
    }

    /// Include every identity on the treatment date. A UUID stored against the
    /// wrong date is unreadable evidence, never a reason to delete or quarantine.
    func checkedMedicationRows(on night: String, identity: String?) throws -> [DoseCore.StoredDoseEvent] {
        let query = """
            SELECT id, event_type, timestamp, session_date, metadata, session_id
            FROM dose_events WHERE session_date = ?1 OR session_id = ?2
            """
        var statement: OpaquePointer?
        guard databaseInitializationFailure == nil, let db,
              sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK, let row = statement else {
            throw MedicationReadError.incomplete
        }
        defer { sqlite3_finalize(row) }
        guard sqlite3_bind_text(row, 1, night, -1, SQLITE_TRANSIENT) == SQLITE_OK,
              sqlite3_bind_text(row, 2, identity ?? night, -1, SQLITE_TRANSIENT) == SQLITE_OK else {
            throw MedicationReadError.incomplete
        }
        var events: [DoseCore.StoredDoseEvent] = []
        while true {
            let rc = sqlite3_step(row)
            if rc == SQLITE_DONE {
                return events.sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
            }
            guard rc == SQLITE_ROW else { throw MedicationReadError.incomplete }
            let event = try checkedMedicationEvent(row)
            guard event.sessionDate == night else { throw MedicationReadError.incomplete }
            events.append(event)
        }
    }

    /// Keep current-session and whole-backup decoding identical, including the
    /// distinction between an occurrence and an opaque legacy audit tombstone.
    func checkedMedicationEvent(_ row: OpaquePointer) throws -> DoseCore.StoredDoseEvent {
        guard let id = try medicationText(row, 0), let type = try medicationText(row, 1),
              let time = try medicationDate(row, 2), let night = try medicationText(row, 3),
              validMedicationDay(night) else { throw MedicationReadError.incomplete }
        let metadata = try medicationText(row, 4)
        // A removed record is an audit tombstone, never a dose or a time
        // source. Preserve opaque legacy notes verbatim in history exports.
        if let metadata, CanonicalDoseEventType(canonicalizing: type) != .historyCorrection {
            guard let object = try JSONSerialization.jsonObject(with: Data(metadata.utf8)) as? [String: Any] else {
                throw MedicationReadError.incomplete
            }
            if let precision = object["time_precision"] {
                guard let value = precision as? String, ["exact", "approximate", "unknown"].contains(value) else {
                    throw MedicationReadError.incomplete
                }
            }
        }
        return .init(id: id, eventType: type, timestamp: time, sessionDate: night,
                     metadata: metadata, sessionId: try medicationText(row, 5))
    }

    /// The caller owns a read transaction or BEGIN IMMEDIATE. Scope the invariant
    /// by identity, while checking other identities only for existing evidence.
    func medicationEvidenceInTransaction(for fallbackNight: String) throws -> MedicationEvidence {
        guard let db, sqlite3_get_autocommit(db) == 0 else { throw MedicationReadError.incomplete }
        let snapshot = try readCurrentMedicationSnapshot() ?? emptyMedicationSnapshot(readFailed: false)
        let openNight = snapshot.sessionEnd == nil ? snapshot.sessionDate : nil
        let night = openNight ?? fallbackNight
        let id = openNight == nil ? nil : (snapshot.sessionId ?? openNight)
        let rows = try checkedMedicationRows(on: night, identity: id)
        func belongsToActive(_ event: DoseCore.StoredDoseEvent) -> Bool {
            id != nil && (event.sessionId == id || event.sessionId == nil || event.sessionId == night)
        }
        let active = rows.filter { belongsToActive($0) }
        let outside = rows.contains { event in
            let type = CanonicalDoseEventType(canonicalizing: event.eventType)
            if type == .historyCorrection { return false }
            return !belongsToActive(event) || type == .dose1Skipped
        }
        let closedEvidence = snapshot.sessionEnd != nil && snapshot.sessionDate == night
            && (snapshot.dose1Time != nil || snapshot.dose2Time != nil || snapshot.dose2Skipped || snapshot.snoozeCount > 0)
        let violations = activeDoseViolations(snapshot: snapshot, events: active)
        let closedSessionId = snapshot.sessionId
        let hasOtherSessionRows = rows.contains { event in
            let type = CanonicalDoseEventType(canonicalizing: event.eventType)
            if type == .historyCorrection { return false }
            guard let closedSessionId else { return true }
            return !(event.sessionId == closedSessionId || event.sessionId == nil || event.sessionId == night)
        }
        let verifiedMorningClosed = violations.isEmpty
            && snapshot.sessionEnd != nil
            && snapshot.sessionDate == night
            && snapshot.terminalState == "checkin_completed"
            && closedSessionId != nil
            && !hasOtherSessionRows
            && (outside || closedEvidence)
        return MedicationEvidence(snapshot: snapshot, activeEvents: active,
            hasUnprojectedMedication: outside || closedEvidence,
            isVerifiedMorningClosed: verifiedMorningClosed,
            violations: violations)
    }

    func checkedMedicationEvidence(for night: String, recoveringAt now: Date? = nil) throws -> MedicationEvidence {
        guard databaseInitializationFailure == nil, db != nil else { throw MedicationReadError.incomplete }
        return try withSQLiteTransaction {
            let evidence = try medicationEvidenceInTransaction(for: night)
            guard let now, !evidence.violations.isEmpty else { return evidence }
            guard let id = evidence.activeID, let date = evidence.snapshot.sessionDate else {
                throw MedicationReadError.incomplete
            }
            try markCurrentSessionInvalid(sessionDate: date, sessionId: id, endedAt: now)
            var verified = try medicationEvidenceInTransaction(for: night)
            guard verified.snapshot.sessionId == id, verified.snapshot.sessionEnd != nil,
                  verified.snapshot.terminalState == "invalid_dose_state", verified.violations.isEmpty else {
                throw MedicationReadError.incomplete
            }
            verified.recoveredSessionID = id
            return verified
        }
    }

    /// Load current session state (legacy tuple signature for EventStore protocol).
    public func loadCurrentSession() -> (dose1Time: Date?, dose2Time: Date?, snoozeCount: Int, dose2Skipped: Bool) {
        let state = loadCurrentSessionState()
        return (state.dose1Time, state.dose2Time, state.snoozeCount, state.dose2Skipped)
    }
    
    /// Update the terminal state for a session
    /// Terminal states: completed, skipped, expired, aborted, incomplete_slept_through
    public func updateTerminalState(sessionDate: String, sessionId: String? = nil, state: String) {
        let whereClause = sessionId == nil ? "session_date = ?" : "session_id = ?"
        let sql = "UPDATE current_session SET terminal_state = ?, updated_at = CURRENT_TIMESTAMP WHERE \(whereClause)"
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            storageLog.error("Failed to prepare terminal state update")
            return
        }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_text(stmt, 1, state, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, sessionId ?? sessionDate, -1, SQLITE_TRANSIENT)
        
        if sqlite3_step(stmt) == SQLITE_DONE {
            storageLog.debug("Terminal state updated to '\(state)' for session \(sessionDate)")
        } else {
            storageLog.error("Failed to update terminal state: \(String(cString: sqlite3_errmsg(self.db)))")
        }

        let sessionSQL = "UPDATE sleep_sessions SET terminal_state = ?, updated_at = CURRENT_TIMESTAMP WHERE \(whereClause)"
        var sessionStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sessionSQL, -1, &sessionStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(sessionStmt, 1, state, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(sessionStmt, 2, sessionId ?? sessionDate, -1, SQLITE_TRANSIENT)
            sqlite3_step(sessionStmt)
            sqlite3_finalize(sessionStmt)
        }
    }
}
