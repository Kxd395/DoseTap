import Foundation
import SQLite3
import DoseCore
import os.log

// MARK: - Data Management, Deletes, CloudKit Tombstones, Session Utilities

extension EventStorage {

    enum CloudKitTombstoneStoreError: Error, LocalizedError {
        case prepareFailed(String)
        case stepFailed(String)

        var errorDescription: String? {
            switch self {
            case .prepareFailed(let message): return "Failed to prepare CloudKit tombstone enqueue: \(message)"
            case .stepFailed(let message): return "Failed to enqueue CloudKit tombstone: \(message)"
            }
        }
    }

    enum StorageDeleteError: Error, LocalizedError {
        case prepareFailed(String, String)
        case stepFailed(String, String)

        var errorDescription: String? {
            switch self {
            case .prepareFailed(let context, let message): return "Failed to prepare \(context): \(message)"
            case .stepFailed(let context, let message): return "Failed to execute \(context): \(message)"
            }
        }
    }

    // MARK: - Bulk Data Management

    public struct DataResetFailure: Error, LocalizedError, Equatable {
        public let stage: String
        public let sqliteCode: Int32
        public let rollbackFailed: Bool

        public var errorDescription: String? {
            if stage == "unsupportedSchema", !rollbackFailed {
                return "This database contains collections this version of DoseTap cannot reset. Open it in the version that created them."
            }
            return rollbackFailed
                ? "The reset could not finish and storage is unavailable. Restart DoseTap before trying again."
                : "Your local records could not be cleared. Your session and settings were not reset. Please try again."
        }
    }

    /// Ordered for deletion of dependent records before their sources. The diary,
    /// dashboard and physician collections are created with the schema, so every
    /// database this build opens owns them.
    private static let resetTables = [
        "dashboard_dose_reviews", "daytime_checkins", "daytime_events",
        "confirmed_medication_administrations", "medication_preset_revisions", "nap_diary",
        "sleep_events", "dose_events", "current_session", "sleep_sessions", "pre_sleep_logs",
        "morning_checkins", "checkin_submissions", "medication_events", "inventory_snapshots", "body_map_points",
        "physician_review_records", "symptom_locations", "symptom_events", "symptom_command_log", "symptom_summaries",
        "dashboard_provider_associations", "work_wake_schedule", "work_block_context", "supply_state",
        "daytime_prompt_state", "watch_command_receipts"
    ]
    /// Retain migration receipts. Only sync-capable editions retain pending remote deletions.
    static let nativeStorageTables = Set(resetTables + ["schema_migrations", "cloudkit_tombstones"])

    /// Reset source collections atomically; callers may publish only after true.
    @discardableResult
    public func clearAllData() -> Bool {
        // A retry cannot recover a closed handle or erase the unresolved failure.
        if lastDataResetFailure?.rollbackFailed == true,
           databaseInitializationFailure != nil || db == nil {
            return false
        }
        lastDataResetFailure = nil
        guard databaseInitializationFailure == nil, let db, sqlite3_get_autocommit(db) != 0 else {
            lastDataResetFailure = DataResetFailure(stage: "preflight", sqliteCode: SQLITE_MISUSE, rollbackFailed: false)
            return false
        }
        func execute(_ sql: String, at point: MedicationStorageFaultPoint) throws {
            if let failure = injectedMedicationFailure(at: point) {
                throw DataResetFailure(stage: String(describing: point), sqliteCode: failure.sqliteCode ?? SQLITE_IOERR, rollbackFailed: false)
            }
            let result = sqlite3_exec(db, sql, nil, nil, nil)
            guard result == SQLITE_OK else {
                throw DataResetFailure(stage: String(describing: point), sqliteCode: sqlite3_extended_errcode(db), rollbackFailed: false)
            }
        }
        var began = false
        do {
            try execute("BEGIN IMMEDIATE", at: .begin)
            began = true
            // Another build can use the same user_version and own additional collections.
            // Inspect inside the write transaction before deleting any reviewed collection.
            let existing: [String] = try readExportRows(
                "SELECT name FROM main.sqlite_master WHERE type = 'table' AND name NOT GLOB 'sqlite_*'"
            ) { row in
                guard let name = sqlite3_column_text(row, 0) else { throw ExportReadError.unreadable }
                return String(cString: name)
            }
            guard Set(existing).isSubset(of: Self.nativeStorageTables) else {
                throw DataResetFailure(stage: "unsupportedSchema", sqliteCode: SQLITE_SCHEMA, rollbackFailed: false)
            }
            for table in Self.resetTables { try execute("DELETE FROM \(table)", at: .delete) }
            if !keepsCloudDeletionQueue {
                // An earlier edition or an imported diary can have pending record names.
                try execute("DELETE FROM cloudkit_tombstones", at: .delete)
            }
            try execute("COMMIT", at: .commit)
            storageLog.info("Local clinical database reset committed")
            return true
        } catch {
            let failure = error as? DataResetFailure
                ?? DataResetFailure(stage: "unknown", sqliteCode: SQLITE_ERROR, rollbackFailed: false)
            var rollbackFailed = false
            if began, sqlite3_get_autocommit(db) == 0 {
                do { try execute("ROLLBACK", at: .rollback) }
                catch {
                    rollbackFailed = true
                    databaseInitializationFailure = medicationStorageFailure(sqliteCode: SQLITE_IOERR, detail: "Reset rollback failed")
                    sqlite3_close_v2(db)
                    self.db = nil
                }
            }
            lastDataResetFailure = DataResetFailure(stage: failure.stage, sqliteCode: failure.sqliteCode, rollbackFailed: rollbackFailed)
            storageLog.error("Local reset failed stage=\(failure.stage, privacy: .public) sqlite=\(failure.sqliteCode, privacy: .public) rollback_failed=\(rollbackFailed, privacy: .public)")
            return false
        }
    }

    /// Fetch row count for a table filtered by session_date (for test assertions)
    /// Returns 0 if table doesn't exist or query fails
    public func fetchRowCount(table: String, sessionDate: String) -> Int {
        // Sanitize table name to prevent SQL injection (only allow known tables)
        let allowedTables = [
            "sleep_events", "dose_events", "current_session", "sleep_sessions", "pre_sleep_logs",
            "morning_checkins", "checkin_submissions", "medication_events", "symptom_events"
        ]
        guard allowedTables.contains(table) else {
            storageLog.warning("fetchRowCount: Unknown table '\(table)'")
            return 0
        }

        let sql: String
        if table == "pre_sleep_logs" {
            sql = "SELECT COUNT(*) FROM pre_sleep_logs WHERE session_id = ?"
        } else {
            sql = "SELECT COUNT(*) FROM \(table) WHERE session_date = ?"
        }
        var stmt: OpaquePointer?
        var count = 0

        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) == SQLITE_ROW {
                count = Int(sqlite3_column_int(stmt, 0))
            }
        }
        sqlite3_finalize(stmt)

        return count
    }

    /// Clear all sleep events only (DOSETAP-125: verify SQLite outcome before reporting success)
    @discardableResult
    public func clearAllSleepEvents() -> Bool {
        guard let db, databaseInitializationFailure == nil else {
            storageLog.error("Failed to clear sleep events: database unavailable")
            return false
        }
        do {
            try withSQLiteTransaction {
                guard sqlite3_exec(db, "DELETE FROM sleep_events", nil, nil, nil) == SQLITE_OK else {
                    throw StorageDeleteError.stepFailed("clear sleep events", "Delete failed")
                }
                try reconcileOpenWake()
            }
        } catch {
            storageLog.error("Failed to clear sleep events")
            return false
        }
        storageLog.info("All sleep events cleared")
        return true
    }

    private static let datedSessionTables = [
        "sleep_events", "dose_events", "sleep_sessions", "morning_checkins", "checkin_submissions",
        "medication_events", "symptom_events", "symptom_command_log", "symptom_summaries"
    ]

    /// Build 108 added two reviewed collections with an explicit session date.
    /// Other independent diary collections have no session-deletion relationship.
    private func datedSessionTablesInCurrentTransaction() throws -> [String] {
        let imported: [String] = try readExportRows("""
            SELECT type, lower(name) FROM main.sqlite_master
            WHERE name COLLATE NOCASE IN ('dashboard_dose_reviews', 'dashboard_provider_associations')
            ORDER BY name
            """) { row in
                guard let type = sqlite3_column_text(row, 0), String(cString: type) == "table",
                      let name = sqlite3_column_text(row, 1) else { throw ExportReadError.unreadable }
                return String(cString: name)
            }
        return Self.datedSessionTables + imported
    }

    enum RetentionOutcome {
        case committed(deletedCurrentSessionDate: String?)
        case failed
    }

    @discardableResult
    public func clearOldData(olderThanDays days: Int) -> Bool {
        if case .committed = pruneOldSessionData(olderThanDays: days) { return true }
        return false
    }

    /// Return the actual current-session row removed, only after the transaction commits.
    func pruneOldSessionData(olderThanDays days: Int) -> RetentionOutcome {
        var calendar = Calendar.current
        calendar.timeZone = timeZoneProvider()
        guard days >= 0, let cutoffDate = calendar.date(byAdding: .day, value: -days, to: nowProvider()) else { return .failed }
        let cutoff = sessionDateString(for: cutoffDate)
        do {
            let removedDate: String? = try withSQLiteTransaction {
                for table in try datedSessionTablesInCurrentTransaction() {
                    try executeDateDelete("DELETE FROM \(table) WHERE session_date < ?1", value: cutoff)
                }
                try executeDateDelete("DELETE FROM pre_sleep_logs WHERE created_at_utc < ?1", value: isoFormatter.string(from: cutoffDate))
                let deleted = try readExportRows("""
                    DELETE FROM current_session WHERE session_date < ?1 RETURNING session_date
                    """, binding: cutoff, decode: readDeletionID)
                guard deleted.count <= 1 else { throw ExportReadError.unreadable }
                return deleted.first
            }
            storageLog.info("Old session data cleared")
            return .committed(deletedCurrentSessionDate: removedDate)
        } catch {
            storageLog.error("Old session data could not be cleared")
            return .failed
        }
    }

    /// Delete a session by date
    @discardableResult
    public func deleteSession(sessionDate: String, recordCloudKitDeletion: Bool = true) -> Bool {
        do {
            try withSQLiteTransaction {
                if recordCloudKitDeletion {
                    try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapSession", recordName: sessionDate)

                    for id in try fetchRecordIDsForSession(table: "sleep_events", sessionDate: sessionDate) {
                        try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapSleepEvent", recordName: id)
                    }
                    for id in try fetchRecordIDsForSession(table: "dose_events", sessionDate: sessionDate) {
                        try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapDoseEvent", recordName: id)
                    }
                    for id in try fetchRecordIDsForSession(table: "morning_checkins", sessionDate: sessionDate) {
                        try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapMorningCheckIn", recordName: id)
                    }
                    for id in try fetchRecordIDsForSession(table: "medication_events", sessionDate: sessionDate) {
                        try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapMedicationEvent", recordName: id)
                    }
                    for id in try fetchPreSleepLogIDsForSession(sessionDate: sessionDate) {
                        try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapPreSleepLog", recordName: id)
                    }
                }

                try deletePreSleepLogsForSessionOrThrow(sessionDate: sessionDate)

                for table in try datedSessionTablesInCurrentTransaction() {
                    try executeDateDelete("DELETE FROM \(table) WHERE \(sessionDeletionPredicate(table: table))", value: sessionDate)
                }

                try executeDateDelete("DELETE FROM current_session WHERE session_date = ?1", value: sessionDate)
            }
            storageLog.info("Session deleted")
            return true
        } catch {
            storageLog.error("Session deletion failed")
            return false
        }
    }

    // MARK: - Individual Record Deletes

    /// Delete a specific sleep event by ID
    public func deleteSleepEvent(id: String) {
        deleteSleepEvent(id: id, recordCloudKitDeletion: true)
    }

    /// Delete a specific sleep event by ID with optional outbound CloudKit tombstone.
    @discardableResult
    public func deleteSleepEvent(id: String, recordCloudKitDeletion: Bool) -> Bool {
        do {
            try withSQLiteTransaction {
                if recordCloudKitDeletion {
                    try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapSleepEvent", recordName: id)
                }
                try deleteRecordByIdInCurrentTransactionOrThrow(table: "sleep_events", id: id)
                guard sqlite3_changes(db) == 1 else {
                    throw StorageDeleteError.stepFailed("delete sleep event", "Expected one deleted row")
                }
                try reconcileOpenWake()
            }
            storageLog.debug("Sleep event deleted: \(id, privacy: .private)")
            return true
        } catch {
            storageLog.error("Failed to delete sleep event \(id, privacy: .private): \(error.localizedDescription)")
            return false
        }
    }

    /// Apply the surviving observations in the same transaction as the edit.
    /// A deletion can only clear a wake. History edits can also add or move one.
    func reconcileOpenWake(editedSessionID: String? = nil) throws {
        let state = loadCurrentSessionState()
        guard !state.readFailed else { throw ExportReadError.unreadable }
        guard state.sessionEnd == nil, state.terminalState == nil || state.terminalState == "finalizing_wake",
              let date = state.sessionDate, let id = state.sessionId ?? state.sessionDate,
              editedSessionID.map({ $0 == id }) ?? (state.terminalState == "finalizing_wake") else { return }
        let (wake, checkedIn) = try sessionPresentation(sessionID: id, date: date, since: state.dose1Time)
        let ending = wake != nil
        guard !checkedIn, ending != (state.terminalState == "finalizing_wake") else { return }
        try executeMedicationStatement("""
            UPDATE current_session SET terminal_state = CASE WHEN ?2 THEN 'finalizing_wake' END, updated_at = CURRENT_TIMESTAMP
            WHERE id = 1 AND COALESCE(session_id, session_date) = ?1 AND session_end_utc IS NULL
              AND (terminal_state IS NULL OR terminal_state = 'finalizing_wake')
            """, at: .update, requireChanges: true) { stmt in
            sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, ending ? 1 : 0)
        }
        try executeMedicationStatement("""
            UPDATE sleep_sessions SET terminal_state = CASE WHEN ?2 THEN 'finalizing_wake' END, updated_at = CURRENT_TIMESTAMP
            WHERE session_id = ?1 AND end_utc IS NULL AND (terminal_state IS NULL OR terminal_state = 'finalizing_wake')
            """, at: .update, requireChanges: true) { stmt in
            sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, ending ? 1 : 0)
        }
    }

    /// Delete a specific dose event by ID
    public func deleteDoseEvent(id: String) {
        deleteDoseEvent(id: id, recordCloudKitDeletion: true)
    }

    /// Delete a specific dose event by ID with optional outbound CloudKit tombstone.
    public func deleteDoseEvent(id: String, recordCloudKitDeletion: Bool = true) {
        do {
            try deleteRecordByIdOrThrow(
                table: "dose_events",
                id: id,
                tombstoneRecordType: recordCloudKitDeletion ? "DoseTapDoseEvent" : nil
            )
            storageLog.debug("Dose event deleted: \(id, privacy: .private)")
        } catch {
            storageLog.error("Failed to delete dose event \(id, privacy: .private): \(error.localizedDescription)")
        }
    }

    /// Delete a specific morning check-in by ID
    public func deleteMorningCheckIn(id: String) {
        deleteMorningCheckIn(id: id, recordCloudKitDeletion: true)
    }

    /// Delete a specific morning check-in by ID with optional outbound CloudKit tombstone.
    public func deleteMorningCheckIn(id: String, recordCloudKitDeletion: Bool = true) {
        do {
            try withSQLiteTransaction {
                if recordCloudKitDeletion {
                    try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapMorningCheckIn", recordName: id)
                }
                try deleteRecordByIdInCurrentTransactionOrThrow(table: "morning_checkins", id: id)
                try deleteCheckInSubmissionOrThrow(sourceRecordId: id, checkInType: .morning)
                try clearSymptomEventsInCurrentTransaction(source: .morningReview, sourceRecordId: id)
            }
            storageLog.debug("Morning check-in deleted: \(id, privacy: .private)")
        } catch {
            storageLog.error("Failed to delete morning check-in \(id, privacy: .private): \(error.localizedDescription)")
        }
    }

    // MARK: - CloudKit Tombstones

    /// Fetch pending CloudKit tombstones for outbound delete sync.
    public func fetchCloudKitTombstones(limit: Int = 500) -> [CloudKitTombstone] {
        let sql = """
        SELECT key, record_type, record_name, created_at
        FROM cloudkit_tombstones
        ORDER BY created_at ASC
        LIMIT ?
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))

        var rows: [CloudKitTombstone] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard
                let keyPtr = sqlite3_column_text(stmt, 0),
                let typePtr = sqlite3_column_text(stmt, 1),
                let namePtr = sqlite3_column_text(stmt, 2),
                let createdAtPtr = sqlite3_column_text(stmt, 3)
            else { continue }

            let createdAtRaw = String(cString: createdAtPtr)
            let createdAt = isoFormatter.date(from: createdAtRaw) ?? Date()
            rows.append(
                CloudKitTombstone(
                    key: String(cString: keyPtr),
                    recordType: String(cString: typePtr),
                    recordName: String(cString: namePtr),
                    createdAt: createdAt
                )
            )
        }

        return rows
    }

    /// Remove delivered CloudKit tombstones after successful remote delete.
    public func clearCloudKitTombstones(keys: [String]) {
        guard !keys.isEmpty else { return }

        let sql = "DELETE FROM cloudkit_tombstones WHERE key = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        for key in keys {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func enqueueCloudKitTombstone(recordType: String, recordName: String) {
        do {
            try enqueueCloudKitTombstoneOrThrow(recordType: recordType, recordName: recordName)
        } catch {
            storageLog.error("Failed to enqueue CloudKit tombstone for \(recordType, privacy: .public):\(recordName, privacy: .private): \(error.localizedDescription)")
        }
    }

    func enqueueCloudKitTombstoneOrThrow(recordType: String, recordName: String) throws {
        guard keepsCloudDeletionQueue else { return }
        let key = "\(recordType):\(recordName)"
        let createdAt = isoFormatter.string(from: Date())
        let sql = """
        INSERT OR REPLACE INTO cloudkit_tombstones (key, record_type, record_name, created_at)
        VALUES (?, ?, ?, ?)
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw CloudKitTombstoneStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, recordType, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, recordName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, createdAt, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw CloudKitTombstoneStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        // A trigger can ignore an INSERT without a SQLite error. Check this
        // statement here, only when the product actually uses the queue.
        guard sqlite3_changes(db) == 1 else {
            throw CloudKitTombstoneStoreError.stepFailed("The deletion could not be queued.")
        }
    }

    func deleteRecordByIdOrThrow(table: String, id: String, tombstoneRecordType: String?) throws {
        try withSQLiteTransaction {
            if let tombstoneRecordType {
                try enqueueCloudKitTombstoneOrThrow(recordType: tombstoneRecordType, recordName: id)
            }
            try deleteRecordByIdInCurrentTransactionOrThrow(table: table, id: id)
        }
    }

    func deleteRecordByIdInCurrentTransactionOrThrow(table: String, id: String) throws {
        let allowedTables = Set(["sleep_events", "dose_events", "morning_checkins", "medication_events"])
        guard allowedTables.contains(table) else {
            throw StorageDeleteError.prepareFailed("delete from \(table)", "Unsupported table")
        }

        let sql = "DELETE FROM \(table) WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StorageDeleteError.prepareFailed("delete from \(table)", String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw StorageDeleteError.stepFailed("delete from \(table)", String(cString: sqlite3_errmsg(db)))
        }
    }

    private func deletePreSleepLogsForSessionOrThrow(sessionDate: String) throws {
        try executeDateDelete("""
            DELETE FROM pre_sleep_logs
            WHERE session_id = ?1
               OR session_id IN (SELECT session_id FROM sleep_sessions WHERE session_date = ?1)
            """, value: sessionDate)
    }

    /// A date group is not a night relationship for independent medications.
    /// Use the same predicate for local removal and outbound tombstones.
    private func sessionDeletionPredicate(table: String) -> String {
        "session_date = ?" + (table == "medication_events" ? " AND session_id IS NOT NULL" : "")
    }

    private func executeDateDelete(_ sql: String, value: String) throws {
        guard let db, databaseInitializationFailure == nil else { throw ExportReadError.unreadable }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw StorageDeleteError.prepareFailed("date-scoped delete", String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, value, -1, SQLITE_TRANSIENT) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_DONE else {
            throw StorageDeleteError.stepFailed("date-scoped delete", String(cString: sqlite3_errmsg(db)))
        }
    }

    private func fetchRecordIDsForSession(table: String, sessionDate: String) throws -> [String] {
        let allowed = ["sleep_events", "dose_events", "morning_checkins", "medication_events"]
        guard allowed.contains(table) else { throw ExportReadError.unreadable }
        return try readExportRows("SELECT id FROM \(table) WHERE \(sessionDeletionPredicate(table: table))",
                                  binding: sessionDate, decode: readDeletionID)
    }

    private func fetchPreSleepLogIDsForSession(sessionDate: String) throws -> [String] {
        try readExportRows("""
            SELECT id FROM pre_sleep_logs
            WHERE session_id = ?1
               OR session_id IN (SELECT session_id FROM sleep_sessions WHERE session_date = ?1)
            """, binding: sessionDate, decode: readDeletionID)
    }

    private func readDeletionID(_ row: OpaquePointer) throws -> String {
        guard let raw = sqlite3_column_text(row, 0) else { throw ExportReadError.unreadable }
        let id = String(cString: raw)
        guard !id.isEmpty, id.utf8.count == sqlite3_column_bytes(row, 0) else { throw ExportReadError.unreadable }
        return id
    }

    private func deleteCheckInSubmission(sourceRecordId: String, checkInType: CheckInType) {
        let sql = "DELETE FROM checkin_submissions WHERE source_record_id = ? AND checkin_type = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, sourceRecordId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, checkInType.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    // MARK: - Session Utilities

    /// Delete only known sleep observations. Older sleep-event tables can also contain dose records.
    @discardableResult
    public func clearTonightsEvents(sessionDateOverride: String? = nil, sessionId: String? = nil) -> Bool {
        let date = sessionDateOverride ?? currentSessionDate()
        let matchesLegacyDate = sessionId == nil || sessionId == date
        let predicate = matchesLegacyDate
            ? "session_date = ?1 AND (session_id IS NULL OR session_id = ?1)"
            : "session_id = ?1"
        let sleepTypes = Set(EventType.historySleepTypes)
        do {
            try withSQLiteTransaction {
                let ids: [String?] = try readExportRows(
                    "SELECT id, event_type FROM sleep_events WHERE " + predicate,
                    binding: sessionId ?? date
                ) { row in
                    guard let idText = sqlite3_column_text(row, 0),
                          let typeText = sqlite3_column_text(row, 1) else { throw ExportReadError.unreadable }
                    let id = String(cString: idText)
                    let type = String(cString: typeText)
                    guard id.utf8.count == sqlite3_column_bytes(row, 0),
                          type.utf8.count == sqlite3_column_bytes(row, 1) else { throw ExportReadError.unreadable }
                    return sleepTypes.contains(EventType(type).canonicalString) ? id : nil
                }
                for case let id? in ids {
                    try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapSleepEvent", recordName: id)
                    try deleteRecordByIdInCurrentTransactionOrThrow(table: "sleep_events", id: id)
                    guard sqlite3_changes(db) == 1 else {
                        throw StorageDeleteError.stepFailed("clear sleep event", "Expected one deleted row")
                    }
                }
                try reconcileOpenWake()
            }
            return true
        } catch {
            storageLog.error("Clearing tonight's sleep events failed")
            return false
        }
    }

    /// Get session date string for a given Date
    public func sessionDateString(for date: Date) -> String {
        sessionKey(for: date, timeZone: timeZoneProvider(), rolloverHour: 18)
    }

    /// Find the most recent incomplete session (has dose1 but no dose2 and not skipped)
    public func mostRecentIncompleteSession(excluding sessionDate: String? = nil) -> String? {
        let sql = """
            SELECT ss.session_date
            FROM sleep_sessions ss
            LEFT JOIN morning_checkins mc ON mc.session_date = ss.session_date
                AND (mc.session_id = ss.session_id OR (
                    mc.session_id = ss.session_date AND NOT EXISTS (
                        SELECT 1 FROM sleep_sessions other
                        WHERE other.session_date = ss.session_date
                        AND other.session_id != ss.session_id
                        AND other.session_id != ss.session_date
                    )
                ))
            WHERE ss.end_utc IS NOT NULL
            AND mc.id IS NULL
            AND ss.session_date != ?
            ORDER BY ss.start_utc DESC
            LIMIT 1
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        let excluded = sessionDate ?? currentSessionDate()
        sqlite3_bind_text(stmt, 1, excluded, -1, SQLITE_TRANSIENT)

        if sqlite3_step(stmt) == SQLITE_ROW {
            return String(cString: sqlite3_column_text(stmt, 0))
        }
        return nil
    }

    /// Link the most recent pre-sleep log to a session id.
    public func linkPreSleepLogToSession(sessionId: String, sessionDate: String) {
        // Link either unassigned logs or logs stored under the session date placeholder.
        // Use a subquery to find the target row — avoids UPDATE...ORDER BY...LIMIT which
        // requires SQLITE_ENABLE_UPDATE_DELETE_LIMIT (not guaranteed on iOS).
        let sql = """
            UPDATE pre_sleep_logs
            SET session_id = ?
            WHERE id = (
                SELECT id FROM pre_sleep_logs
                WHERE session_id IS NULL OR session_id = ?
                ORDER BY created_at DESC
                LIMIT 1
            )
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, sessionId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, sessionDate, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)

        let submissionSQL = """
            UPDATE checkin_submissions
            SET session_id = ?, session_date = ?
            WHERE checkin_type = ?
              AND (session_id IS NULL OR session_id = ?)
        """
        var submissionStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, submissionSQL, -1, &submissionStmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(submissionStmt) }

        sqlite3_bind_text(submissionStmt, 1, sessionId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(submissionStmt, 2, sessionDate, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(submissionStmt, 3, CheckInType.preNight.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(submissionStmt, 4, sessionDate, -1, SQLITE_TRANSIENT)
        sqlite3_step(submissionStmt)
    }

    /// Legacy helper for EventStore protocol (session key only).
    public func linkPreSleepLogToSession(sessionKey: String) {
        linkPreSleepLogToSession(sessionId: sessionKey, sessionDate: sessionKey)
    }

    /// Fetch recent sessions as summaries (internal - use protocol method externally)
    func fetchRecentSessionsLocal(days: Int = 7) -> [SessionSummary] {
        var sessions: [SessionSummary] = []
        let sessionDates = discoveredSessionDates(limit: days)

        for sessionDate in sessionDates {
            let doseEvents = fetchDoseEvents(sessionId: nil, sessionDate: sessionDate)
            let dose1 = doseEvents.first { isDose1EventType($0.eventType) }
            let dose2 = doseEvents.first { isDose2EventType($0.eventType) }
            let dose1Skipped = doseEvents.contains { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1Skipped }
            let dose2Skipped = doseEvents.contains { isDose2SkippedEventType($0.eventType) }
            let snoozeCount = doseEvents.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == .snooze }.count
            let sleepEvents = fetchSleepEvents(forSession: sessionDate)
            let eventCount = sleepEvents.count

            sessions.append(SessionSummary(
                sessionDate: sessionDate,
                dose1Time: dose1?.timestamp,
                dose2Time: dose2?.timestamp,
                dose1Skipped: dose1Skipped,
                dose2Skipped: dose2Skipped,
                dose1UnknownTime: dose1?.hasUnknownOccurrenceTime ?? false,
                dose2UnknownTime: dose2?.hasUnknownOccurrenceTime ?? false,
                dose1ApproximateTime: dose1?.hasApproximateOccurrence ?? false,
                dose2ApproximateTime: dose2?.hasApproximateOccurrence ?? false,
                snoozeCount: snoozeCount,
                sleepEvents: sleepEvents,
                eventCount: eventCount
            ))
        }

        return sessions
    }

    // MARK: - Dose Event Type Helpers

    private func isDose1EventType(_ raw: String) -> Bool {
        CanonicalDoseEventType(canonicalizing: raw) == .dose1
    }

    private func isDose2EventType(_ raw: String) -> Bool {
        CanonicalDoseEventType(canonicalizing: raw) == .dose2
    }

    private func isDose2SkippedEventType(_ raw: String) -> Bool {
        CanonicalDoseEventType(canonicalizing: raw) == .dose2Skipped
    }

    private func countSleepEvents(for sessionDate: String) -> Int {
        let sql = "SELECT COUNT(*) FROM sleep_events WHERE session_date = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    // MARK: - Dose Log Fetch

    /// Fetch dose log for a specific session.
    /// Tries `current_session` first (fast path for the active session), then
    /// falls back to reconstructing from `dose_events` for historical sessions.
    public func fetchDoseLog(forSession sessionDate: String) -> StoredDoseLog? {
        // --- Fast path: current_session (single-row table, only matches active session) ---
        let sql = "SELECT dose1_time, dose2_time, dose2_skipped, snooze_count FROM current_session WHERE session_date = ?"

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, sessionDate, -1, SQLITE_TRANSIENT)

            if sqlite3_step(stmt) == SQLITE_ROW {
                var dose1Time: Date? = nil
                var dose2Time: Date? = nil

                if let d1Str = sqlite3_column_text(stmt, 0) {
                    dose1Time = isoFormatter.date(from: String(cString: d1Str))
                }
                if let d2Str = sqlite3_column_text(stmt, 1) {
                    dose2Time = isoFormatter.date(from: String(cString: d2Str))
                }

                let dose2Skipped = sqlite3_column_int(stmt, 2) != 0
                let snoozeCount = Int(sqlite3_column_int(stmt, 3))

                if let d1 = dose1Time {
                    return StoredDoseLog(
                        id: sessionDate,
                        sessionDate: sessionDate,
                        dose1Time: d1,
                        dose2Time: dose2Time,
                        dose2Skipped: dose2Skipped,
                        snoozeCount: snoozeCount
                    )
                }
            }
        } else {
            sqlite3_finalize(stmt)
        }

        // --- Fallback: reconstruct from dose_events for historical sessions ---
        let doseEvents = fetchDoseEvents(sessionId: nil, sessionDate: sessionDate)
        guard !doseEvents.isEmpty else { return nil }

        var dose1Time: Date? = nil
        var dose2Time: Date? = nil
        var dose2Skipped = false
        var snoozeCount = 0

        for event in doseEvents {
            if isDose1EventType(event.eventType) {
                dose1Time = event.timestamp
            } else if isDose2EventType(event.eventType) {
                dose2Time = event.timestamp
            } else if isDose2SkippedEventType(event.eventType) {
                dose2Skipped = true
            } else if CanonicalDoseEventType(canonicalizing: event.eventType) == .snooze {
                snoozeCount += 1
            }
        }

        guard let d1 = dose1Time else { return nil }

        return StoredDoseLog(
            id: sessionDate,
            sessionDate: sessionDate,
            dose1Time: d1,
            dose2Time: dose2Time,
            dose2Skipped: dose2Skipped,
            snoozeCount: snoozeCount
        )
    }
}
