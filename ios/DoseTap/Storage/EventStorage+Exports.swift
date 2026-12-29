import Foundation
import SQLite3
import CryptoKit
import CommonCrypto
import Darwin

@MainActor
extension EventStorage {
    /// Export reads have no row cap and never turn a failed/partial read into success.
    func readExportRows<T>(_ sql: String, binding: String? = nil,
                                   decode: (OpaquePointer) throws -> T) throws -> [T] {
        guard databaseInitializationFailure == nil, let db else { throw ExportReadError.unreadable }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ExportReadError.unreadable
        }
        defer { sqlite3_finalize(stmt) }
        if let binding, sqlite3_bind_text(stmt, 1, binding, -1, SQLITE_TRANSIENT) != SQLITE_OK {
            throw ExportReadError.unreadable
        }
        var rows: [T] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            rows.append(try decode(stmt))
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw ExportReadError.unreadable }
        return rows
    }

    /// Read each original ledger row, including different identities sharing a date.
    func eventExportRecords(sessionDate: String) throws -> [StoredEventExportRecord] {
        try readExportRows("""
        SELECT 'dose_events' AS source_table, id, session_id, session_date, event_type,
               timestamp, created_at, metadata AS details, NULL AS color_hex
        FROM dose_events WHERE session_date = ?1
        UNION ALL
        SELECT 'sleep_events', id, session_id, session_date, event_type,
               timestamp, created_at, notes, color_hex
        FROM sleep_events WHERE session_date = ?1
        ORDER BY source_table, timestamp, id
        """, binding: sessionDate) { stmt in
            func text(_ index: Int32) throws -> String? {
                if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
                guard sqlite3_column_type(stmt, index) == SQLITE_TEXT,
                      let pointer = sqlite3_column_text(stmt, index),
                      let value = String(bytes: UnsafeBufferPointer(start: pointer,
                        count: Int(sqlite3_column_bytes(stmt, index))), encoding: .utf8) else {
                    throw ExportReadError.unreadable
                }
                return value
            }
            guard let source = try text(0), let id = try text(1), let date = try text(3),
                  let type = try text(4), let occurrence = try text(5),
                  let timestamp = Self.parseExportDate(occurrence) else {
                throw ExportReadError.unreadable
            }
            return StoredEventExportRecord(sourceTable: source, id: id,
                sessionId: try text(2), sessionDate: date, eventType: type,
                timestampUTC: timestamp, timestampStoredUTC: occurrence,
                createdAtStoredUTC: try text(6), details: try text(7), colorHex: try text(8))
        }
    }

    func medicationExportRecords(sessionDate: String) throws -> [StoredMedicationExportRecord] {
        try readExportRows("""
        SELECT id, session_id, session_date, medication_id, dose_mg, dose_unit, formulation,
               taken_at_utc, local_offset_minutes, notes, confirmed_duplicate, created_at
        FROM medication_events WHERE session_date = ? ORDER BY taken_at_utc DESC, id
        """, binding: sessionDate) { stmt in
            func text(_ index: Int32) -> String? {
                sqlite3_column_text(stmt, index).map { String(cString: $0) }
            }
            guard let id = text(0), let date = text(2), let medication = text(3),
                  let unit = text(5), let formulation = text(6), let occurrence = text(7),
                  let taken = Self.parseExportDate(occurrence),
                  sqlite3_column_type(stmt, 4) == SQLITE_INTEGER,
                  sqlite3_column_type(stmt, 8) == SQLITE_INTEGER else { throw ExportReadError.unreadable }
            let duplicateType = sqlite3_column_type(stmt, 10)
            let duplicateValue = sqlite3_column_int64(stmt, 10)
            guard duplicateType == SQLITE_NULL || (duplicateType == SQLITE_INTEGER && [0, 1].contains(duplicateValue)) else {
                throw ExportReadError.unreadable
            }
            return StoredMedicationExportRecord(id: id, sessionId: text(1), sessionDate: date,
                medicationId: medication, doseMg: Int(sqlite3_column_int64(stmt, 4)), doseUnit: unit,
                formulation: formulation, takenAtUTC: taken, notes: text(9),
                localOffsetMinutes: Int(sqlite3_column_int64(stmt, 8)),
                confirmedDuplicate: duplicateType == SQLITE_NULL ? nil : duplicateValue == 1,
                takenAtStoredUTC: occurrence, createdAtStoredUTC: text(11))
        }
    }

    func inventoryExportRecords() throws -> [StoredInventoryExportRecord] {
        try readExportRows("""
        SELECT id, as_of_utc, medication_name, bottles_remaining, doses_remaining,
               estimated_days_left, next_refill_date, notes, created_at
        FROM inventory_snapshots ORDER BY as_of_utc DESC, id
        """) { stmt in
            func text(_ index: Int32) -> String? {
                sqlite3_column_text(stmt, index).map { String(cString: $0) }
            }
            guard let id = text(0), let occurrence = text(1), Self.parseExportDate(occurrence) != nil,
                  let name = text(2), sqlite3_column_type(stmt, 3) == SQLITE_INTEGER,
                  sqlite3_column_type(stmt, 4) == SQLITE_INTEGER,
                  [SQLITE_INTEGER, SQLITE_NULL].contains(sqlite3_column_type(stmt, 5)) else {
                throw ExportReadError.unreadable
            }
            if let refill = text(6), Self.parseExportDate(refill) == nil { throw ExportReadError.unreadable }
            return StoredInventoryExportRecord(id: id, asOfStoredUTC: occurrence, medicationName: name,
                bottlesRemaining: Int(sqlite3_column_int64(stmt, 3)), dosesRemaining: Int(sqlite3_column_int64(stmt, 4)),
                estimatedDaysLeft: sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 5)),
                nextRefillStoredUTC: text(6), notes: text(7), createdAtStoredUTC: text(8))
        }
    }

    private static func parseExportDate(_ value: String) -> Date? {
        AppFormatters.iso8601Fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    // MARK: - Additional Utility Methods
    
    /// Fetch all sleep events with optional limit (internal - use protocol method externally)
    func fetchAllSleepEventsLocal(limit: Int = 500) -> [StoredSleepEvent] {
        var events: [StoredSleepEvent] = []
        let sql = "SELECT id, event_type, timestamp, session_date, color_hex, notes FROM sleep_events ORDER BY timestamp DESC LIMIT ?"
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return events }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_int(stmt, 1, Int32(limit))
        
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(stmt, 0))
            let eventType = String(cString: sqlite3_column_text(stmt, 1))
            let timestampStr = String(cString: sqlite3_column_text(stmt, 2))
            let sessionDate = String(cString: sqlite3_column_text(stmt, 3))
            let colorHex = sqlite3_column_text(stmt, 4).map { String(cString: $0) }
            let notes = sqlite3_column_text(stmt, 5).map { String(cString: $0) }
            
            if let timestamp = isoFormatter.date(from: timestampStr) {
                events.append(StoredSleepEvent(
                    id: id,
                    eventType: eventType,
                    timestamp: timestamp,
                    sessionDate: sessionDate,
                    colorHex: colorHex,
                    notes: notes
                ))
            }
        }
        
        return events
    }
    
    /// Alias for fetchTonightsSleepEvents (handles typo variants)
    public func fetchTonightSleepEvents() -> [StoredSleepEvent] {
        return fetchTonightsSleepEvents()
    }
    
    /// Fetch events with limit (generic)
    public func fetchEvents(limit: Int = 50) -> [StoredSleepEvent] {
        return fetchAllSleepEventsLocal(limit: limit)
    }
    
    /// Get all events (alias)
    public func getAllEvents(limit: Int = 500) -> [StoredSleepEvent] {
        return fetchAllSleepEventsLocal(limit: limit)
    }
    
    /// Insert an event record (for compatibility)
    public func insertEvent(_ record: EventRecord) {
        insertSleepEvent(
            id: record.id.uuidString,
            eventType: record.type,
            timestamp: record.timestamp,
            colorHex: nil
        )
    }
    
    /// Export all data to CSV string
    public func exportToCSV() -> String {
        let schemaVersion = getSchemaVersion()
        // Keep in sync with docs/SSOT/constants.json version field
        let constantsVersion = EventStorage.constantsVersion
        var csv = "# schema_version=\(schemaVersion) constants_version=\(constantsVersion)\n"
        csv += "type,timestamp,session_date,details\n"
        
        // Export sleep events
        let events = fetchAllSleepEventsLocal(limit: 10000)
        for event in events {
            let line = "\(event.eventType),\(isoFormatter.string(from: event.timestamp)),\(event.sessionDate),\(event.notes ?? "")"
            csv += line + "\n"
        }
        
        // Export the event ledger, including retrospective provenance, extra
        // doses and non-dose correction evidence; projections lose that history.
        for date in getAllSessionDates() {
            for event in fetchDoseEvents(sessionId: nil, sessionDate: date) {
                let details = (event.metadata ?? "").replacingOccurrences(of: "\"", with: "\"\"")
                csv += "\(event.eventType),\(isoFormatter.string(from: event.timestamp)),\(event.sessionDate),\"\(details)\"\n"
            }
        }
        
        // Export medication events
        let medications = fetchAllMedicationEvents(limit: 10000)
        for med in medications {
            let details = "\(med.medicationId)|\(med.doseMg)mg|\(med.notes ?? "")"
            csv += "medication,\(isoFormatter.string(from: med.takenAtUTC)),\(med.sessionDate),\(details)\n"
        }
        
        return csv
    }
    
    /// Export combined data with separate CSV files (for advanced export)
    public func exportCombinedData() -> (events: String, doses: String, medications: String) {
        let eventsCSV = exportSleepEventsToCSV()
        let dosesCSV = exportDoseEventsToCSV()
        let medicationsCSV = exportMedicationEventsToCSV()
        return (eventsCSV, dosesCSV, medicationsCSV)
    }

    /// Export sleep events to CSV
    private func exportSleepEventsToCSV() -> String {
        var csv = "id,event_type,timestamp,session_date,color_hex,notes\n"
        let events = fetchAllSleepEventsLocal(limit: 10000)
        for event in events {
            let escapedNotes = (event.notes ?? "").replacingOccurrences(of: "\"", with: "\"\"")
            csv += "\(event.id),\(event.eventType),\(isoFormatter.string(from: event.timestamp)),\(event.sessionDate),\(event.colorHex ?? ""),\"\(escapedNotes)\"\n"
        }
        return csv
    }
    
    /// Export dose events to CSV
    private func exportDoseEventsToCSV() -> String {
        var csv = "session_date,dose1_time,dose2_time,snooze_count,dose2_skipped\n"
        let sessions = fetchRecentSessionsLocal(days: 365)
        for session in sessions {
            let d1 = session.dose1Time.map { isoFormatter.string(from: $0) } ?? ""
            let d2 = session.dose2Time.map { isoFormatter.string(from: $0) } ?? ""
            csv += "\(session.sessionDate),\(d1),\(d2),\(session.snoozeCount),\(session.dose2Skipped ? 1 : 0)\n"
        }
        return csv
    }
    
    // MARK: - Medication Event Operations
    
    /// Insert a medication event (Adderall, etc.)
    @discardableResult
    public func insertMedicationEvent(_ entry: StoredMedicationEntry) -> Bool {
        upsertMedicationEvent(entry)
    }

    /// Upsert a medication event by primary key. Used by local logging and sync import.
    @discardableResult
    public func upsertMedicationEvent(_ entry: StoredMedicationEntry) -> Bool {
        guard databaseInitializationFailure == nil, db != nil, injectedMedicationFailure(at: .insert) == nil else { return false }
        let sql = """
        INSERT OR REPLACE INTO medication_events (id, session_id, session_date, medication_id, dose_mg, dose_unit, formulation, taken_at_utc, local_offset_minutes, notes, confirmed_duplicate)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            storageLog.error("Failed to prepare medication event insert")
            return false
        }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_text(stmt, 1, entry.id, -1, SQLITE_TRANSIENT)
        
        if let sessionId = entry.sessionId {
            sqlite3_bind_text(stmt, 2, sessionId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        
        sqlite3_bind_text(stmt, 3, entry.sessionDate, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, entry.medicationId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 5, Int32(entry.doseMg))
        sqlite3_bind_text(stmt, 6, entry.doseUnit, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 7, entry.formulation, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 8, isoFormatter.string(from: entry.takenAtUTC), -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 9, Int32(entry.localOffsetMinutes))
        
        if let notes = entry.notes {
            sqlite3_bind_text(stmt, 10, notes, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 10)
        }
        
        sqlite3_bind_int(stmt, 11, entry.confirmedDuplicate ? 1 : 0)
        
        if sqlite3_step(stmt) != SQLITE_DONE {
            storageLog.error("Failed to upsert medication event: \(String(cString: sqlite3_errmsg(self.db)))")
            return false
        } else {
            storageLog.debug("Medication event upserted: \(entry.medicationId) \(entry.doseMg)\(entry.doseUnit)")
            return sqlite3_changes(db) == 1
        }
    }
    
    /// Fetch medication events for a session date
    public func fetchMedicationEvents(sessionDate: String) -> [StoredMedicationEntry] {
        var entries: [StoredMedicationEntry] = []
        let sql = """
        SELECT id, session_id, session_date, medication_id, dose_mg, dose_unit, formulation, taken_at_utc, local_offset_minutes, notes, confirmed_duplicate, created_at
        FROM medication_events
        WHERE session_date = ?
        ORDER BY taken_at_utc DESC
        """
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return entries }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_text(stmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
        
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let entry = parseMedicationRow(stmt) {
                entries.append(entry)
            }
        }
        
        return entries
    }
    
    /// Fetch all medication events (for export)
    public func fetchAllMedicationEvents(limit: Int = 1000) -> [StoredMedicationEntry] {
        var entries: [StoredMedicationEntry] = []
        let sql = """
        SELECT id, session_id, session_date, medication_id, dose_mg, dose_unit, formulation, taken_at_utc, local_offset_minutes, notes, confirmed_duplicate, created_at
        FROM medication_events
        ORDER BY taken_at_utc DESC
        LIMIT ?
        """
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return entries }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_int(stmt, 1, Int32(limit))
        
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let entry = parseMedicationRow(stmt) {
                entries.append(entry)
            }
        }
        
        return entries
    }
    
    /// Delete a medication event
    public func deleteMedicationEvent(id: String, recordCloudKitDeletion: Bool = true) {
        do {
            try deleteRecordByIdOrThrow(
                table: "medication_events",
                id: id,
                tombstoneRecordType: recordCloudKitDeletion ? "DoseTapMedicationEvent" : nil
            )
        } catch {
            storageLog.error("Failed to delete medication event \(id, privacy: .private): \(error.localizedDescription)")
        }
    }
    
    /// Find recent medication entry for duplicate guard
    public func findRecentMedicationEntry(medicationId: String, sessionDate: String, withinMinutes: Int, ofTime takenAt: Date) -> StoredMedicationEntry? {
        let entries = fetchMedicationEvents(sessionDate: sessionDate)
        
        for entry in entries where entry.medicationId == medicationId {
            let deltaSeconds = abs(takenAt.timeIntervalSince(entry.takenAtUTC))
            let deltaMinutes = Int(deltaSeconds / 60)
            if deltaMinutes < withinMinutes {
                return entry
            }
        }
        
        return nil
    }
    
    /// Parse a medication row from SQLite result
    /// Column order: id, session_id, session_date, medication_id, dose_mg, dose_unit, formulation, taken_at_utc, local_offset_minutes, notes, confirmed_duplicate, created_at
    private func parseMedicationRow(_ stmt: OpaquePointer?) -> StoredMedicationEntry? {
        guard let stmt = stmt else { return nil }
        
        let id = String(cString: sqlite3_column_text(stmt, 0))
        
        let sessionId: String?
        if sqlite3_column_type(stmt, 1) != SQLITE_NULL {
            sessionId = String(cString: sqlite3_column_text(stmt, 1))
        } else {
            sessionId = nil
        }
        
        let sessionDate = String(cString: sqlite3_column_text(stmt, 2))
        let medicationId = String(cString: sqlite3_column_text(stmt, 3))
        let doseMg = Int(sqlite3_column_int(stmt, 4))
        
        let doseUnit: String
        if sqlite3_column_type(stmt, 5) != SQLITE_NULL {
            doseUnit = String(cString: sqlite3_column_text(stmt, 5))
        } else {
            doseUnit = "mg"
        }
        
        let formulation: String
        if sqlite3_column_type(stmt, 6) != SQLITE_NULL {
            formulation = String(cString: sqlite3_column_text(stmt, 6))
        } else {
            formulation = "ir"
        }
        
        let takenAtStr = String(cString: sqlite3_column_text(stmt, 7))
        guard let takenAtUTC = isoFormatter.date(from: takenAtStr) else { return nil }
        
        let localOffsetMinutes: Int
        if sqlite3_column_type(stmt, 8) != SQLITE_NULL {
            localOffsetMinutes = Int(sqlite3_column_int(stmt, 8))
        } else {
            localOffsetMinutes = 0
        }
        
        let notes: String?
        if sqlite3_column_type(stmt, 9) != SQLITE_NULL {
            notes = String(cString: sqlite3_column_text(stmt, 9))
        } else {
            notes = nil
        }
        
        let confirmedDuplicate = sqlite3_column_int(stmt, 10) == 1
        
        let createdAtStr = String(cString: sqlite3_column_text(stmt, 11))
        let createdAt = isoFormatter.date(from: createdAtStr) ?? Date()
        
        return StoredMedicationEntry(
            id: id,
            sessionId: sessionId,
            sessionDate: sessionDate,
            medicationId: medicationId,
            doseMg: doseMg,
            takenAtUTC: takenAtUTC,
            doseUnit: doseUnit,
            formulation: formulation,
            localOffsetMinutes: localOffsetMinutes,
            notes: notes,
            confirmedDuplicate: confirmedDuplicate,
            createdAt: createdAt
        )
    }

    // MARK: - Inventory Snapshot Operations

    public func upsertInventorySnapshot(_ snapshot: StoredInventorySnapshot) {
        let sql = """
        INSERT OR REPLACE INTO inventory_snapshots (
            id,
            as_of_utc,
            medication_name,
            bottles_remaining,
            doses_remaining,
            estimated_days_left,
            next_refill_date,
            notes
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            storageLog.error("Failed to prepare inventory snapshot upsert")
            return
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, snapshot.id, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, isoFormatter.string(from: snapshot.asOfUTC), -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, snapshot.medicationName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 4, Int32(snapshot.bottlesRemaining))
        sqlite3_bind_int(stmt, 5, Int32(snapshot.dosesRemaining))

        if let estimatedDaysLeft = snapshot.estimatedDaysLeft {
            sqlite3_bind_int(stmt, 6, Int32(estimatedDaysLeft))
        } else {
            sqlite3_bind_null(stmt, 6)
        }

        if let nextRefillDate = snapshot.nextRefillDate {
            sqlite3_bind_text(stmt, 7, isoFormatter.string(from: nextRefillDate), -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 7)
        }

        if let notes = snapshot.notes {
            sqlite3_bind_text(stmt, 8, notes, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 8)
        }

        if sqlite3_step(stmt) != SQLITE_DONE {
            storageLog.error("Failed to upsert inventory snapshot: \(String(cString: sqlite3_errmsg(self.db)))")
        } else {
            storageLog.debug("Inventory snapshot upserted for \(snapshot.medicationName, privacy: .private)")
        }
    }

    public func fetchInventorySnapshots(limit: Int = 500) -> [StoredInventorySnapshot] {
        let sql = """
        SELECT id, as_of_utc, medication_name, bottles_remaining, doses_remaining, estimated_days_left, next_refill_date, notes
        FROM inventory_snapshots
        ORDER BY as_of_utc DESC
        LIMIT ?
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(limit))

        var snapshots: [StoredInventorySnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let snapshot = parseInventorySnapshotRow(stmt) {
                snapshots.append(snapshot)
            }
        }
        return snapshots
    }

    public func fetchLatestInventorySnapshot() -> StoredInventorySnapshot? {
        fetchInventorySnapshots(limit: 1).first
    }

    public func deleteInventorySnapshot(id: String) {
        let sql = "DELETE FROM inventory_snapshots WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) != SQLITE_DONE {
            storageLog.error("Failed to delete inventory snapshot: \(String(cString: sqlite3_errmsg(self.db)))")
        }
    }

    private func parseInventorySnapshotRow(_ stmt: OpaquePointer?) -> StoredInventorySnapshot? {
        guard let stmt,
              let idPtr = sqlite3_column_text(stmt, 0),
              let asOfPtr = sqlite3_column_text(stmt, 1),
              let medicationPtr = sqlite3_column_text(stmt, 2) else {
            return nil
        }

        let asOfString = String(cString: asOfPtr)
        guard let asOfUTC = isoFormatter.date(from: asOfString) else { return nil }

        let estimatedDaysLeft: Int?
        if sqlite3_column_type(stmt, 5) != SQLITE_NULL {
            estimatedDaysLeft = Int(sqlite3_column_int(stmt, 5))
        } else {
            estimatedDaysLeft = nil
        }

        let nextRefillDate: Date?
        if sqlite3_column_type(stmt, 6) != SQLITE_NULL,
           let nextRefillPtr = sqlite3_column_text(stmt, 6) {
            nextRefillDate = isoFormatter.date(from: String(cString: nextRefillPtr))
        } else {
            nextRefillDate = nil
        }

        let notes: String?
        if sqlite3_column_type(stmt, 7) != SQLITE_NULL,
           let notesPtr = sqlite3_column_text(stmt, 7) {
            notes = String(cString: notesPtr)
        } else {
            notes = nil
        }

        return StoredInventorySnapshot(
            id: String(cString: idPtr),
            asOfUTC: asOfUTC,
            medicationName: String(cString: medicationPtr),
            bottlesRemaining: Int(sqlite3_column_int(stmt, 3)),
            dosesRemaining: Int(sqlite3_column_int(stmt, 4)),
            estimatedDaysLeft: estimatedDaysLeft,
            nextRefillDate: nextRefillDate,
            notes: notes
        )
    }
    
    /// Export medication events to CSV
    public func exportMedicationEventsToCSV() -> String {
        var csv = "id,session_id,session_date,medication_id,dose_mg,dose_unit,formulation,taken_at_utc,local_offset_minutes,notes,confirmed_duplicate,created_at\n"
        
        let entries = fetchAllMedicationEvents(limit: 10000)
        for entry in entries {
            let escapedNotes = (entry.notes ?? "").replacingOccurrences(of: "\"", with: "\"\"")
            csv += "\(entry.id),\(entry.sessionId ?? ""),\(entry.sessionDate),\(entry.medicationId),\(entry.doseMg),\(entry.doseUnit),\(entry.formulation),\(isoFormatter.string(from: entry.takenAtUTC)),\(entry.localOffsetMinutes),\"\(escapedNotes)\",\(entry.confirmedDuplicate ? 1 : 0),\(isoFormatter.string(from: entry.createdAt))\n"
        }
        
        return csv
    }
}

enum ExportReadError: Error, LocalizedError {
    case unreadable
    case incompatibleSchema

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return "Some stored records could not be read completely. Keep your records intact and try again. If it continues, report this message."
        case .incompatibleSchema:
            return "This database contains collections this version of DoseTap cannot export. Use a compatible version to create a full archive."
        }
    }
}

struct StoredEventExportRecord: Encodable {
    let sourceTable: String
    let id: String
    let sessionId: String?
    let sessionDate: String
    let eventType: String
    let timestampUTC: Date
    let timestampStoredUTC: String
    let createdAtStoredUTC: String?
    let details: String?
    let colorHex: String?
}

struct StoredMedicationExportRecord: Encodable {
    let id: String
    let sessionId: String?
    let sessionDate: String
    let medicationId: String
    let doseMg: Int
    let doseUnit: String
    let formulation: String
    let takenAtUTC: Date
    let notes: String?
    let localOffsetMinutes: Int
    let confirmedDuplicate: Bool?
    let takenAtStoredUTC: String
    let createdAtStoredUTC: String?
}

struct StoredInventoryExportRecord {
    let id: String
    let asOfStoredUTC: String
    let medicationName: String
    let bottlesRemaining: Int
    let dosesRemaining: Int
    let estimatedDaysLeft: Int?
    let nextRefillStoredUTC: String?
    let notes: String?
    let createdAtStoredUTC: String?
}


/// Minimal support bundle exporter that emits metadata headers using EventStorage.
@MainActor
struct SupportBundleExporter {
    private let storage: EventStorage

    init(storage: EventStorage) {
        self.storage = storage
    }

    func makeBundleSummary() -> String {
        let schemaVersion = storage.getSchemaVersion()
        let constantsVersion = EventStorage.constantsVersion
        let sessionCount = storage.getAllSessionDates().count
        return """
        DoseTap Support Bundle
        schema_version=\(schemaVersion)
        constants_version=\(constantsVersion)
        session_count=\(sessionCount)
        """
    }
}

// MARK: - Encrypted Local Backup & Lossless Restore (DOSETAP-107, DATA-010)

enum RestoreBoundary {
    case snapshot, checkpoint, close, publish, replace, reopen, migrate, readback, commit
    case rollbackCopy, rollbackReplace, rollbackOpen, rollbackMigrate, rollbackReadback, rollbackCommit
    case removeSnapshot, removeMarker
}

struct RestoreFiles {
    let live: URL
    let backup: URL
    let marker: URL
    let candidate: URL
    let scratch: URL

    @MainActor init(_ path: String) {
        live = URL(fileURLWithPath: path)
        backup = EventStorage.preRestoreRecoveryURL(for: path)
        marker = URL(fileURLWithPath: path + ".restore-pending")
        candidate = URL(fileURLWithPath: path + ".restore-stage")
        scratch = URL(fileURLWithPath: path + ".restore-copy")
    }

    // fileExists also returns false for inaccessible evidence. Only ENOENT establishes absence.
    func exists(_ file: URL) throws -> Bool {
        var info = stat()
        if lstat(file.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw EncryptedBackupError.recoveryRequired }
            return true
        }
        guard errno == ENOENT else { throw EncryptedBackupError.recoveryRequired }
        return false
    }

    func sidecars(_ file: URL) -> [URL] {
        ["-wal", "-shm", "-journal"].map { URL(fileURLWithPath: file.path + $0) }
    }

    private static let stagePrefix = "dosetap-backup-stage-"

    static func isBackupStageName(_ name: String) -> Bool {
        guard name.hasPrefix(stagePrefix) else { return false }
        let rest = name.dropFirst(stagePrefix.count)
        let id = String(rest.prefix(36))
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return false }
        switch rest.dropFirst(36) {
        case ".sqlite", ".sqlite-wal", ".sqlite-shm", ".sqlite-journal": return true
        default: return false
        }
    }

    // Unlink one regular child of the pinned temp directory. Never recurse or
    // follow a symlink, even if a directory replaces the item during cleanup.
    @discardableResult
    static func removeBackupStage(_ name: String, in directory: URL) -> Bool {
        guard isBackupStageName(name), directory.isFileURL else { return false }
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return false }
        return unlinkat(fd, name, 0) == 0
    }

    // Main-actor backup creation is synchronous. No other snapshot is active
    // during this sweep, but an encrypted share sheet may still be open.
    @MainActor
    func withBackupStage<T>(in directory: URL = FileManager.default.temporaryDirectory,
                            _ read: (URL) throws -> T) throws -> T {
        var root = stat()
        guard directory.isFileURL, lstat(directory.path, &root) == 0,
              root.st_mode & S_IFMT == S_IFDIR else { throw EncryptedBackupError.databaseUnavailable }
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            Self.removeBackupStage(name, in: directory)
        }
        let stage = directory.appendingPathComponent(Self.stagePrefix + UUID().uuidString + ".sqlite")
        defer {
            for file in sidecars(stage) + [stage] {
                Self.removeBackupStage(file.lastPathComponent, in: directory)
            }
        }
        try createTemporary(stage)
        return try read(stage)
    }

    // Never turn an inaccessible file into a missing file. Re-read URL keys after writes
    // because replacement and SQLite sidecar creation can invalidate previous metadata.
    func protect(_ file: URL, protection: FileProtectionType = .complete, excluding: Bool? = true,
                 requirePrimary: Bool = true, fault: ((URL) throws -> Void)? = nil) throws {
        let fm = FileManager.default
        for item in [file] + sidecars(file) {
            guard try exists(item) else {
                if requirePrimary && item == file { throw EncryptedBackupError.databaseUnavailable }
                continue
            }
            try fault?(item)
            if try fm.attributesOfItem(atPath: item.path)[.protectionKey] as? FileProtectionType != protection {
                try fm.setAttributes([.protectionKey: protection], ofItemAtPath: item.path)
                #if !targetEnvironment(simulator)
                guard try fm.attributesOfItem(atPath: item.path)[.protectionKey] as? FileProtectionType == protection else {
                    throw EncryptedBackupError.databaseUnavailable
                }
                #endif
            }
            guard let excluding else { continue }
            func excluded() throws -> Bool? {
                try URL(fileURLWithPath: item.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
            }
            if try excluded() != excluding {
                var values = URLResourceValues(), url = URL(fileURLWithPath: item.path)
                values.isExcludedFromBackup = excluding
                try url.setResourceValues(values)
                guard try excluded() == excluding else { throw EncryptedBackupError.databaseUnavailable }
            }
        }
    }

    // Apply both attributes while still empty, before writing any plaintext.
    func createTemporary(_ file: URL, contents: Data? = nil) throws {
        try Data().write(to: file, options: [.withoutOverwriting, .completeFileProtection])
        try protect(file)
        if let contents {
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: contents)
            try handle.close()
            try protect(file)
        }
    }

    func protectRecoveryFiles() throws {
        for file in [backup, marker, candidate, scratch] { try protect(file, requirePrimary: false) }
    }

    func copySnapshotForRollback() throws {
        try createTemporary(scratch)
        let reader = try FileHandle(forReadingFrom: backup)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: scratch)
        while let bytes = try reader.read(upToCount: 1 << 20), !bytes.isEmpty {
            try writer.write(contentsOf: bytes)
        }
        try writer.close()
        try protect(scratch)
    }

    func identity(_ file: URL) throws -> ino_t {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw EncryptedBackupError.databaseUnavailable
        }
        return info.st_ino
    }

    func requireStandalone(_ file: URL) throws {
        guard try !sidecars(file).contains(where: exists) else { throw EncryptedBackupError.recoveryRequired }
    }

    func discardScratch() throws {
        for file in [candidate, scratch] {
            for item in sidecars(file) + [file] where try exists(item) {
                try FileManager.default.removeItem(at: item)
            }
        }
    }

    func sync(_ file: URL) throws {
        let fd = Darwin.open(file.path, O_RDONLY)
        guard fd >= 0 else { throw EncryptedBackupError.recoveryRequired }
        defer { Darwin.close(fd) }
        guard fsync(fd) == 0 else { throw EncryptedBackupError.recoveryRequired }
    }

    func install(_ file: URL, at destination: URL) throws {
        try requireStandalone(file)
        try requireStandalone(destination)
        try sync(file)
        guard Darwin.rename(file.path, destination.path) == 0 else { throw EncryptedBackupError.recoveryRequired }
        try sync(live.deletingLastPathComponent())
    }

    func writeMarker(_ state: Data) throws {
        try state.write(to: marker, options: [.atomic, .completeFileProtection])
        try protect(marker)
        try sync(marker)
        try sync(live.deletingLastPathComponent())
    }

    // Bind pending recovery to the exact verified standalone snapshot, even after a restart.
    func digest(_ file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return Data(hash.finalize())
    }

    // A pending digest covers the rollback snapshot. After commit, remember which
    // live file passed readback so a different SQLite file cannot inherit that result.
    static let legacyVerified = Data("verified-v1".utf8)
    static let verifiedPrefix = Data("verified-v2:".utf8)
    static func verified(_ identity: ino_t) -> Data { verifiedPrefix + Data(String(identity).utf8) }
}

public enum EncryptedBackupError: LocalizedError, Equatable {
    case databaseUnavailable
    case weakPassphrase
    case sqliteBackupFailed(Int32)
    case cryptoFailure
    case backupTooLarge
    case invalidEnvelope
    case unsupportedVersion(Int)
    case invalidPassphraseOrCorrupted
    case integrityCheckFailed
    case restoreReopenFailed
    case recoveryRequired

    public var errorDescription: String? {
        switch self {
        case .databaseUnavailable:
            return "Local database is unavailable. Reopen DoseTap and try again."
        case .weakPassphrase:
            return "Choose a passphrase with at least 8 characters."
        case .sqliteBackupFailed(let code):
            return "Could not capture a consistent SQLite snapshot (SQLite \(code))."
        case .cryptoFailure:
            return "Encryption or key derivation failed."
        case .backupTooLarge:
            let limitMiB = EncryptedBackupCrypto.maxBackupBytes / (1024 * 1024)
            return "The encrypted backup exceeds the \(limitMiB) MiB restore limit. No backup was written. Your records are unchanged."
        case .invalidEnvelope:
            return "This file is not a valid DoseTap encrypted backup."
        case .unsupportedVersion(let v):
            return "This backup requires a newer version of DoseTap (schema/format \(v))."
        case .invalidPassphraseOrCorrupted:
            return "Incorrect passphrase or the backup file was modified."
        case .integrityCheckFailed:
            return "Database schema or record verification failed. Your current data was not changed."
        case .restoreReopenFailed:
            return "Restore failed. DoseTap reopened and verified your previous database."
        case .recoveryRequired:
            return "Database recovery is incomplete. Keep the app installed and reopen DoseTap to retry. Do not rely on the displayed records until recovery succeeds."
        }
    }
}

public struct EncryptedBackupMetadata: Equatable, Sendable {
    public let formatVersion: Int
    public let schemaVersion: Int
    public let createdAtUTC: String
    public let byteCount: Int
    public let plaintextSHA256: String
}

private struct EncryptedBackupEnvelope: Codable {
    let formatVersion: Int
    let appVersion: String
    let schemaVersion: Int
    let createdAtUTC: String
    let kdf: String
    let iterations: Int
    let saltBase64: String
    let plaintextSHA256: String
    let ciphertextBase64: String

    var aadData: Data {
        Data("DoseTapBackup:v\(formatVersion):schema\(schemaVersion):\(kdf):\(iterations):\(saltBase64)".utf8)
    }
}

enum EncryptedBackupCrypto {
    static let currentFormatVersion = 1
    static let kdfName = "pbkdf2-hmac-sha256"
    static let defaultIterations = 200_000
    static let minIterations = 100_000
    static let maxIterations = 1_000_000
    static let maxBackupBytes = 100 * 1024 * 1024 // Inclusive limit on the entire encoded file.
    static let saltByteCount = 32
    static let keyByteCount = 32

    static func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        guard iterations >= minIterations, iterations <= maxIterations,
              let iterUInt32 = UInt32(exactly: iterations) else {
            throw EncryptedBackupError.invalidEnvelope
        }
        let passwordBytes = Array(passphrase.utf8)
        let saltBytes = Array(salt)
        var derived = [UInt8](repeating: 0, count: keyByteCount)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passwordBytes,
            passwordBytes.count,
            saltBytes,
            saltBytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            iterUInt32,
            &derived,
            derived.count
        )
        guard status == kCCSuccess else { throw EncryptedBackupError.cryptoFailure }
        return SymmetricKey(data: Data(derived))
    }

    static func randomSalt() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: saltByteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw EncryptedBackupError.cryptoFailure
        }
        return Data(bytes)
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
extension EventStorage {
    /// Create a lossless, password-encrypted SQLite snapshot covering all 28 tables and schema metadata (DOSETAP-107).
    public func createEncryptedBackup(passphrase: String, to destinationURL: URL) throws -> EncryptedBackupMetadata {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { throw EncryptedBackupError.weakPassphrase }
        guard databaseInitializationFailure == nil, let srcDB = db else {
            throw EncryptedBackupError.databaseUnavailable
        }

        let files = RestoreFiles(dbPath)
        let plaintext = try files.withBackupStage { stagingURL in
            try readBackupSnapshot(from: srcDB, at: stagingURL, files: files)
        }
        return try encryptBackup(plaintext, passphrase: trimmed, to: destinationURL)
    }

    private func readBackupSnapshot(from srcDB: OpaquePointer, at stagingURL: URL, files: RestoreFiles) throws -> Data {
        var destDB: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FILEPROTECTION_COMPLETE
        let openRC = sqlite3_open_v2(stagingURL.path, &destDB, openFlags, nil)
        guard openRC == SQLITE_OK, let destDB else {
            if let destDB { sqlite3_close(destDB) }
            throw EncryptedBackupError.sqliteBackupFailed(openRC)
        }

        let backupHandle = sqlite3_backup_init(destDB, "main", srcDB, "main")
        guard let backupHandle else {
            let err = sqlite3_errcode(destDB)
            sqlite3_close(destDB)
            throw EncryptedBackupError.sqliteBackupFailed(err)
        }
        let stepRC = sqlite3_backup_step(backupHandle, -1)
        let finishRC = sqlite3_backup_finish(backupHandle)
        if stepRC == SQLITE_DONE, finishRC == SQLITE_OK {
            // Convert standalone snapshot to rollback journal mode so it is 100% self-contained without WAL/SHM sidecars.
            var modeStmt: OpaquePointer?
            if sqlite3_prepare_v2(destDB, "PRAGMA journal_mode = DELETE", -1, &modeStmt, nil) == SQLITE_OK {
                sqlite3_step(modeStmt)
            }
            sqlite3_finalize(modeStmt)
        }
        sqlite3_close(destDB)
        try files.protect(stagingURL)
        guard stepRC == SQLITE_DONE, finishRC == SQLITE_OK else {
            throw EncryptedBackupError.sqliteBackupFailed(finishRC != SQLITE_OK ? finishRC : stepRC)
        }

        // Base64 alone needs four bytes per three input bytes. At this size
        // the envelope cannot fit, even before encryption and JSON overhead.
        if let bytes = try? stagingURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           bytes >= EncryptedBackupCrypto.maxBackupBytes / 4 * 3 {
            throw EncryptedBackupError.backupTooLarge
        }

        return try Data(contentsOf: stagingURL)
    }

    private func encryptBackup(_ plaintext: Data, passphrase trimmed: String, to destinationURL: URL) throws -> EncryptedBackupMetadata {
        let digest = EncryptedBackupCrypto.sha256Hex(plaintext)
        let salt = try EncryptedBackupCrypto.randomSalt()
        let key = try EncryptedBackupCrypto.deriveKey(
            passphrase: trimmed,
            salt: salt,
            iterations: EncryptedBackupCrypto.defaultIterations
        )
        let createdAt = isoFormatter.string(from: nowProvider())
        let schemaVer = getSchemaVersion()
        let saltB64 = salt.base64EncodedString()
        let aad = Data("DoseTapBackup:v\(EncryptedBackupCrypto.currentFormatVersion):schema\(schemaVer):\(EncryptedBackupCrypto.kdfName):\(EncryptedBackupCrypto.defaultIterations):\(saltB64)".utf8)

        guard let sealed = try? AES.GCM.seal(plaintext, using: key, authenticating: aad),
              let combined = sealed.combined else {
            throw EncryptedBackupError.cryptoFailure
        }

        let envelope = EncryptedBackupEnvelope(
            formatVersion: EncryptedBackupCrypto.currentFormatVersion,
            appVersion: AppBuildInfo.version,
            schemaVersion: schemaVer,
            createdAtUTC: createdAt,
            kdf: EncryptedBackupCrypto.kdfName,
            iterations: EncryptedBackupCrypto.defaultIterations,
            saltBase64: saltB64,
            plaintextSHA256: digest,
            ciphertextBase64: combined.base64EncodedString()
        )
        let encoded = try JSONEncoder().encode(envelope)
        try Self.writeEncodedBackup(encoded, to: destinationURL)

        return EncryptedBackupMetadata(
            formatVersion: envelope.formatVersion,
            schemaVersion: envelope.schemaVersion,
            createdAtUTC: envelope.createdAtUTC,
            byteCount: encoded.count,
            plaintextSHA256: envelope.plaintextSHA256
        )
    }

    static func writeEncodedBackup(_ encoded: Data, to destinationURL: URL) throws {
        // Only the final byte count includes all JSON metadata and escaping.
        guard encoded.count <= EncryptedBackupCrypto.maxBackupBytes else {
            throw EncryptedBackupError.backupTooLarge
        }
        try encoded.write(to: destinationURL, options: [.atomic, .completeFileProtection])
    }

    static func preRestoreRecoveryURL(for dbPath: String) -> URL {
        URL(fileURLWithPath: dbPath + ".pre-restore.bak")
    }

    private func closeForRestore() throws {
        guard let db else { return }
        try restoreFaultInjector?(.checkpoint)
        guard sqlite3_get_autocommit(db) != 0, sqlite3_next_stmt(db, nil) == nil,
              sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK else {
            throw EncryptedBackupError.databaseUnavailable
        }
        try restoreFaultInjector?(.close)
        // Apple SQLite can persist an empty WAL and its index after close. Let
        // SQLite retire both under its own locks. Never unlink a live journal.
        var persist: Int32 = 0
        guard sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist) == SQLITE_OK,
              sqlite3_close(db) == SQLITE_OK else { throw EncryptedBackupError.databaseUnavailable }
        self.db = nil
    }

    // Recovery owns both verified rollback and failed recovery. Neither can
    // fall through to CREATE or be mistaken for a missing transferred diary.
    enum DiaryOpening { case existing, missing, handledByRecovery }

    func recoverInterruptedRestoreIfNeeded() -> DiaryOpening {
        guard !dbPath.isEmpty, dbPath != ":memory:" else { return .existing }
        let files = RestoreFiles(dbPath)
        do {
            let marked = try files.exists(files.marker), saved = try files.exists(files.backup)
            try applyDatabaseFileProtection(requirePrimary: false, replacing: marked || saved)
            try files.protectRecoveryFiles()
            try files.requireStandalone(files.backup)
            if !marked && !saved {
                let exists = try files.exists(files.live)
                if !exists {
                    try files.requireStandalone(files.live)
                    try files.requireStandalone(files.candidate)
                    try files.requireStandalone(files.scratch)
                    guard try !files.exists(files.candidate), try !files.exists(files.scratch) else {
                        throw EncryptedBackupError.recoveryRequired
                    }
                }
                try files.discardScratch()
                return exists ? .existing : .missing
            }
            if marked {
                let state = try Data(contentsOf: files.marker)
                if state == RestoreFiles.legacyVerified || state.starts(with: RestoreFiles.verifiedPrefix) {
                    let verified = try files.identity(files.live)
                    guard state == RestoreFiles.legacyVerified || state == RestoreFiles.verified(verified) else {
                        throw EncryptedBackupError.recoveryRequired
                    }
                    try openRestoredDatabase(rollback: false, installed: verified)
                    try finishRecovery(files, verified: verified)
                    return .handledByRecovery
                }
            } else {
                // Legacy unmarked backups may also be left after a successful restore. Prefer a fully
                // validated live DB. A corrupt or incompatible live file still needs verified rollback.
                if try files.exists(files.live) {
                    let original = try files.identity(files.live)
                    do { try openRestoredDatabase(rollback: false, installed: original) }
                    catch EncryptedBackupError.databaseUnavailable { throw EncryptedBackupError.recoveryRequired }
                    catch {
                        let code = (db.map(sqlite3_errcode) ?? databaseInitializationFailure?.sqliteCode ?? SQLITE_OK) & 0xff
                        guard [SQLITE_OK, SQLITE_ERROR, SQLITE_CORRUPT, SQLITE_NOTADB].contains(code) else { throw error }
                        // Even checkpointing can fail on a corrupt legacy file. Close without
                        // forced checkpoint and still require sidecar absence before replacement.
                        if let db, sqlite3_close(db) != SQLITE_OK { throw error }
                        db = nil
                    }
                    if db != nil {
                        try finishRecovery(files, verified: original)
                        return .handledByRecovery
                    }
                }
                try files.writeMarker(files.digest(files.backup))
            }
            try rollbackRestore(files)
        } catch {
            _ = requireRecovery()
        }
        return .handledByRecovery
    }

    private func requireRecovery() -> EncryptedBackupError {
        if let db { sqlite3_close_v2(db) }
        db = nil
        restoreRecoveryRequired = true
        databaseInitializationFailure = MedicationStorageInjectedFailure(code: .databaseUnavailable,
            detail: EncryptedBackupError.recoveryRequired.localizedDescription)
        storageLog.error("Encrypted restore recovery required. Database access blocked.")
        return .recoveryRequired
    }

    private func openRestoredDatabase(rollback: Bool, installed expected: ino_t) throws {
        let files = RestoreFiles(dbPath)
        try restoreFaultInjector?(rollback ? .rollbackOpen : .reopen)
        guard try files.identity(files.live) == expected else { throw EncryptedBackupError.databaseUnavailable }
        guard openDatabase(allowCreate: false) else { throw EncryptedBackupError.databaseUnavailable }
        databaseInitializationFailure = nil
        try checkRestoreSource()
        guard try restoreValues("PRAGMA journal_mode") == ["wal"],
              sqlite3_exec(db, "PRAGMA synchronous=FULL", nil, nil, nil) == SQLITE_OK else {
            throw EncryptedBackupError.databaseUnavailable
        }
        try restoreFaultInjector?(rollback ? .rollbackMigrate : .migrate)
        guard createTables() else { throw EncryptedBackupError.integrityCheckFailed }
        try restoreFaultInjector?(rollback ? .rollbackReadback : .readback)
        try validateRestoredDatabase()
        try restoreFaultInjector?(rollback ? .rollbackCommit : .commit)
        try verifyLivePolicy(files, expected: expected)
    }

    private func verifyLivePolicy(_ files: RestoreFiles, expected: ino_t) throws {
        guard try files.identity(files.live) == expected else { throw EncryptedBackupError.databaseUnavailable }
        try applyDatabaseFileProtection(replacing: true)
    }

    private func rollbackRestore(_ files: RestoreFiles) throws {
        try restoreFaultInjector?(.rollbackCopy)
        try files.requireStandalone(files.backup)
        guard try files.exists(files.backup), try files.exists(files.marker) else { throw EncryptedBackupError.recoveryRequired }
        let expected = try Data(contentsOf: files.marker)
        guard try files.digest(files.backup) == expected else { throw EncryptedBackupError.recoveryRequired }
        try files.discardScratch()
        try files.copySnapshotForRollback()
        guard try files.digest(files.scratch) == expected else {
            throw EncryptedBackupError.recoveryRequired
        }
        try verifyStagedBackupDatabase(at: files.scratch.path)
        let original = try files.identity(files.scratch)
        // Only SQLite may drain a live WAL. Never unlink sidecars or rename a new DB over them.
        if db == nil, try files.sidecars(files.live).contains(where: files.exists) {
            guard try files.exists(files.live), openDatabase(allowCreate: false) else {
                throw EncryptedBackupError.recoveryRequired
            }
        }
        try closeForRestore()
        try restoreFaultInjector?(.rollbackReplace)
        guard try files.identity(files.scratch) == original else { throw EncryptedBackupError.recoveryRequired }
        try files.install(files.scratch, at: files.live)
        try verifyLivePolicy(files, expected: original)
        try openRestoredDatabase(rollback: true, installed: original)
        try finishRecovery(files, verified: original)
    }

    private func finishRecovery(_ files: RestoreFiles, verified: ino_t) throws {
        // Persist the outcome first. A crash during cleanup must revalidate the chosen database,
        // never replay an older snapshot over it or allow creation if the live file vanished.
        try verifyLivePolicy(files, expected: verified)
        try files.writeMarker(RestoreFiles.verified(verified))
        try files.discardScratch()
        try restoreFaultInjector?(.removeSnapshot)
        try verifyLivePolicy(files, expected: verified)
        if try files.exists(files.backup) { try FileManager.default.removeItem(at: files.backup) }
        try files.sync(files.live.deletingLastPathComponent())
        try restoreFaultInjector?(.removeMarker)
        try verifyLivePolicy(files, expected: verified)
        try FileManager.default.removeItem(at: files.marker)
        try files.sync(files.live.deletingLastPathComponent())
    }

    /// Verify and crash-atomically restore a password-encrypted DoseTap backup,
    /// preserving current data across both errors and process interruption (DOSETAP-107, P0-04, P1-06, P1-07).
    @discardableResult
    public func restoreEncryptedBackup(from sourceURL: URL, passphrase: String) throws -> EncryptedBackupMetadata {
        try restoreEncryptedBackup(from: sourceURL, passphrase: passphrase, inspectCandidate: nil)
    }

    func restoreEncryptedBackup(from sourceURL: URL, passphrase: String,
                                inspectCandidate: ((EventStorage) throws -> Void)?) throws -> EncryptedBackupMetadata {
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EncryptedBackupError.weakPassphrase }
        guard !restoreRecoveryRequired else { throw EncryptedBackupError.recoveryRequired }
        guard !dbPath.isEmpty, dbPath != ":memory:", databaseInitializationFailure == nil,
              let active = db, sqlite3_get_autocommit(active) != 0 else { throw EncryptedBackupError.databaseUnavailable }

        if let fileSize = try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           fileSize > EncryptedBackupCrypto.maxBackupBytes {
            throw EncryptedBackupError.invalidEnvelope
        }

        let input = try FileHandle(forReadingFrom: sourceURL)
        defer { try? input.close() }
        guard let encoded = try input.read(upToCount: EncryptedBackupCrypto.maxBackupBytes + 1),
              encoded.count <= EncryptedBackupCrypto.maxBackupBytes else {
            throw EncryptedBackupError.invalidEnvelope
        }

        let envelope: EncryptedBackupEnvelope
        do {
            envelope = try JSONDecoder().decode(EncryptedBackupEnvelope.self, from: encoded)
        } catch {
            throw EncryptedBackupError.invalidEnvelope
        }

        guard envelope.formatVersion == EncryptedBackupCrypto.currentFormatVersion else {
            throw EncryptedBackupError.unsupportedVersion(envelope.formatVersion)
        }
        guard envelope.schemaVersion <= EventStorage.schemaUserVersion else {
            throw EncryptedBackupError.unsupportedVersion(envelope.schemaVersion)
        }
        guard envelope.kdf == EncryptedBackupCrypto.kdfName,
              envelope.iterations >= EncryptedBackupCrypto.minIterations,
              envelope.iterations <= EncryptedBackupCrypto.maxIterations,
              let salt = Data(base64Encoded: envelope.saltBase64),
              salt.count == EncryptedBackupCrypto.saltByteCount,
              let combined = Data(base64Encoded: envelope.ciphertextBase64) else {
            throw EncryptedBackupError.invalidEnvelope
        }

        let key = try EncryptedBackupCrypto.deriveKey(
            passphrase: trimmed,
            salt: salt,
            iterations: envelope.iterations
        )
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            plaintext = try AES.GCM.open(box, using: key, authenticating: envelope.aadData)
        } catch {
            throw EncryptedBackupError.invalidPassphraseOrCorrupted
        }

        guard EncryptedBackupCrypto.sha256Hex(plaintext) == envelope.plaintextSHA256 else {
            throw EncryptedBackupError.invalidPassphraseOrCorrupted
        }

        let files = RestoreFiles(dbPath)
        guard try files.exists(files.live) else { throw EncryptedBackupError.databaseUnavailable }
        do {
            try files.protectRecoveryFiles()
            guard try !files.exists(files.marker), try !files.exists(files.backup) else {
                throw EncryptedBackupError.recoveryRequired
            }
            try files.requireStandalone(files.backup)
            try files.discardScratch()
        } catch { throw requireRecovery() }

        let candidate: ino_t
        do {
            try files.createTemporary(files.candidate, contents: plaintext)
            candidate = try files.identity(files.candidate)
            try verifyStagedBackupDatabase(at: files.candidate.path, version: envelope.schemaVersion, inspect: inspectCandidate)
            try restoreFaultInjector?(.snapshot)
            try snapshotDatabase(from: active, to: files.scratch)
            try files.requireStandalone(files.scratch)
            try verifyStagedBackupDatabase(at: files.scratch.path, migrate: false)
            try closeForRestore()
        } catch {
            do { try files.discardScratch() } catch { throw requireRecovery() }
            throw error
        }

        let prior: Data
        do {
            prior = try files.digest(files.scratch)
            try files.install(files.scratch, at: files.backup)
            try files.protect(files.backup)
            try restoreFaultInjector?(.publish)
            try files.writeMarker(prior)
        } catch { throw requireRecovery() }
        do {
            try restoreFaultInjector?(.replace)
            guard try files.identity(files.candidate) == candidate, try files.digest(files.backup) == prior,
                  try Data(contentsOf: files.marker) == prior else {
                throw EncryptedBackupError.recoveryRequired
            }
            try files.install(files.candidate, at: files.live)
            try verifyLivePolicy(files, expected: candidate)
            try openRestoredDatabase(rollback: false, installed: candidate)
        } catch {
            do { try rollbackRestore(files) } catch { throw requireRecovery() }
            throw EncryptedBackupError.restoreReopenFailed
        }
        do { try finishRecovery(files, verified: candidate) } catch { throw requireRecovery() }
        return EncryptedBackupMetadata(
            formatVersion: envelope.formatVersion,
            schemaVersion: envelope.schemaVersion,
            createdAtUTC: envelope.createdAtUTC,
            byteCount: encoded.count,
            plaintextSHA256: envelope.plaintextSHA256
        )
    }

    private func snapshotDatabase(from sourceDB: OpaquePointer, to destinationURL: URL) throws {
        let files = RestoreFiles(dbPath)
        try files.createTemporary(destinationURL)
        var destDB: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FILEPROTECTION_COMPLETE
        let openRC = sqlite3_open_v2(destinationURL.path, &destDB, openFlags, nil)
        guard openRC == SQLITE_OK, let destDB else {
            if let destDB { sqlite3_close(destDB) }
            throw EncryptedBackupError.sqliteBackupFailed(openRC)
        }
        let handle = sqlite3_backup_init(destDB, "main", sourceDB, "main")
        guard let handle else {
            let err = sqlite3_errcode(destDB)
            sqlite3_close(destDB)
            throw EncryptedBackupError.sqliteBackupFailed(err)
        }
        let stepRC = sqlite3_backup_step(handle, -1)
        let finishRC = sqlite3_backup_finish(handle)
        let closeRC = sqlite3_close(destDB)
        try files.protect(destinationURL)
        guard stepRC == SQLITE_DONE, finishRC == SQLITE_OK, closeRC == SQLITE_OK else {
            throw EncryptedBackupError.sqliteBackupFailed(finishRC != SQLITE_OK ? finishRC : (closeRC != SQLITE_OK ? closeRC : stepRC))
        }
    }

    // Only disposable, protected copies are migrated here. Never open the recovery evidence for writing.
    private func verifyStagedBackupDatabase(at path: String, version: Int? = nil, migrate: Bool = true,
                                            inspect: ((EventStorage) throws -> Void)? = nil) throws {
        let stage = EventStorage(unopenedRestorePath: path)
        do {
            guard sqlite3_open_v2(path, &stage.db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FILEPROTECTION_COMPLETE, nil) == SQLITE_OK,
                  try stage.restoreValues("PRAGMA journal_mode=DELETE") == ["delete"],
                  sqlite3_exec(stage.db, "PRAGMA foreign_keys=ON", nil, nil, nil) == SQLITE_OK else {
                throw EncryptedBackupError.integrityCheckFailed
            }
            try stage.applyDatabaseFileProtection()
            try stage.checkRestoreSource(version: version)
            guard !migrate || stage.createTables() else { throw EncryptedBackupError.integrityCheckFailed }
            try stage.validateRestoredDatabase()
        } catch {
            throw EncryptedBackupError.integrityCheckFailed
        }
        try inspect?(stage)
        do {
            guard sqlite3_close(stage.db) == SQLITE_OK else { throw EncryptedBackupError.integrityCheckFailed }
            stage.db = nil
            try stage.applyDatabaseFileProtection()
            // On iOS, switching a disposable WAL copy to DELETE may leave its
            // shared-memory index behind. Only discard this copy's index after a
            // successful close and proof that neither journal can carry records.
            let files = RestoreFiles(dbPath)
            let staged = URL(fileURLWithPath: path)
            guard staged == files.candidate || staged == files.scratch,
                  try !files.exists(URL(fileURLWithPath: path + "-wal")),
                  try !files.exists(URL(fileURLWithPath: path + "-journal")) else {
                throw EncryptedBackupError.integrityCheckFailed
            }
            let index = URL(fileURLWithPath: path + "-shm")
            if try files.exists(index) { try FileManager.default.removeItem(at: index) }
        } catch {
            throw EncryptedBackupError.integrityCheckFailed
        }
    }

    private func restoreValues(_ sql: String) throws -> [String] {
        try readExportRows(sql) { row in
            guard let value = sqlite3_column_text(row, 0) else { throw EncryptedBackupError.integrityCheckFailed }
            return String(cString: value)
        }
    }

    // Check before CREATE IF NOT EXISTS can turn a blank SQLite file into an apparent success.
    private func checkRestoreSource(version: Int? = nil) throws {
        let versions = try restoreValues("PRAGMA user_version")
        let core: Set<String> = ["dose_events", "sleep_sessions", "sleep_events", "current_session",
                                 "morning_checkins", "pre_sleep_logs", "schema_migrations"]
        guard versions.count == 1, let actual = Int(versions[0]), (0...Self.schemaUserVersion).contains(actual),
              version == nil || version == actual,
              try restoreValues("PRAGMA integrity_check") == ["ok"],
              try core.isSubset(of: restoreValues("SELECT name FROM sqlite_schema WHERE type='table'")),
              try restoreValues("SELECT name FROM sqlite_schema WHERE type IN ('trigger','view')").isEmpty else {
            throw EncryptedBackupError.integrityCheckFailed
        }
    }

    private func validateRestoredDatabase() throws {
        let expected = EventStorage(dbPath: ":memory:")
        // Compare with the executable schema, including columns not referenced by migration indexes.
        let columns = """
            SELECT s.name || ':' || p.name || ':' || upper(p.type) || ':' || p.pk
            FROM sqlite_schema s JOIN pragma_table_info(s.name) p WHERE s.type='table'
            """
        let receipts = "SELECT id FROM schema_migrations WHERE applied_at IS NOT NULL"
        try withSQLiteTransaction {
            guard isForeignKeysEnabled(),
                  try restoreValues("PRAGMA user_version") == [String(Self.schemaUserVersion)],
                  try restoreValues("PRAGMA integrity_check") == ["ok"],
                  try restoreValues("PRAGMA foreign_key_check").isEmpty,
                  try Set(expected.restoreValues(columns)).isSubset(of: restoreValues(columns)),
                  try Set(expected.restoreValues(receipts)).isSubset(of: restoreValues(receipts)) else {
                throw EncryptedBackupError.integrityCheckFailed
            }
            try validateRestoreMedication()
            _ = try medicationPresetExportSnapshot()
            _ = try daytimeEvents()
            _ = try daytimeCheckIns()
            for day in try restoreValues("SELECT DISTINCT session_date FROM sleep_events") {
                _ = try eventExportRecords(sessionDate: day)
            }
            for day in try restoreValues("SELECT DISTINCT session_date FROM medication_events") {
                _ = try medicationExportRecords(sessionDate: day)
            }
        }
    }

    // A best-effort ledger or a nil timestamp cannot prove absence. Check every row through SQLITE_DONE,
    // including closed nights, then reconcile the active projection within the same read transaction.
    private func validateRestoreMedication() throws {
        let invalid = EncryptedBackupError.integrityCheckFailed
        let ids = try readExportRows("SELECT id FROM current_session") { try StoredExportColumn(statement: $0, index: 0).integer }
        let state = loadCurrentSessionState()
        guard !state.readFailed, ids == (state.sessionDate == nil ? [] : [1]) else { throw invalid }
        _ = try supplyDoseEvidence()
        var active: [CanonicalDoseEventType: [Date]] = [:]
        _ = try readExportRows("SELECT id, event_type, timestamp, session_date, metadata, session_id FROM dose_events") { row in
            let event = try checkedMedicationEvent(row)
            guard let type = CanonicalDoseEventType(canonicalizing: event.eventType) else { throw invalid }
            let day = event.sessionDate
            if state.sessionEnd == nil, let currentID = state.sessionId ?? state.sessionDate,
               event.sessionId == currentID || ((event.sessionId == nil || event.sessionId == day) && day == state.sessionDate) {
                guard event.eventType == type.rawValue, day == state.sessionDate else { throw invalid }
                active[type, default: []].append(event.timestamp)
            }
        }
        func matches(_ type: CanonicalDoseEventType, _ time: Date?) -> Bool {
            let events = active[type] ?? []
            guard let time else { return events.isEmpty }
            return events.count == 1 && abs(events[0].timeIntervalSince(time)) <= 0.001
        }
        guard state.sessionEnd == nil else { return }
        guard matches(.dose1, state.dose1Time), matches(.dose2, state.dose2Time),
              (active[.dose2Skipped]?.count ?? 0) == (state.dose2Skipped ? 1 : 0),
              (active[.snooze] != nil) == (state.snoozeCount > 0),
              state.dose1Time != nil || (state.dose2Time == nil && state.snoozeCount == 0),
              state.dose2Time != nil || active[.extraDose] == nil,
              !state.dose2Skipped || state.dose2Time == nil,
              try medicationEvidenceInTransaction(for: state.sessionDate ?? currentSessionDate()).violations.isEmpty else { throw invalid }
    }
}
