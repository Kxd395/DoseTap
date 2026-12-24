import Foundation
import SQLite3
import DoseCore

struct WatchCommandReceiptRow: Equatable, Sendable {
    enum Status: String, Sendable {
        case inFlight = "in_flight"
        case final = "final"
    }

    let commandId: UUID
    let kind: WatchCommandKind
    let transport: WatchTransport
    let issuedAt: Date
    let occurredAt: Date?
    let receivedAt: Date
    let expectedSessionId: String?
    let status: Status
    let ackJson: String?
    let resultEventId: String?
    let resultSessionId: String?
    let updatedAt: Date

    var decodedAck: WatchCommandAck? {
        guard let ackJson, let data = ackJson.data(using: .utf8) else { return nil }
        if case .success(let ack) = WatchWireCodec.decodeAckData(data) {
            return ack
        }
        return nil
    }
}

@MainActor
extension EventStorage {
    var isWatchStorageAvailable: Bool {
        databaseInitializationFailure == nil && db != nil
    }

    func fetchWatchReceipt(commandId: UUID) -> WatchCommandReceiptRow? {
        guard isWatchStorageAvailable, let db else { return nil }
        let sql = """
        SELECT command_id, kind, transport, issued_at_utc, occurred_at_utc, received_at_utc,
               expected_session_id, status, ack_json, result_event_id, result_session_id, updated_at_utc
        FROM watch_command_receipts
        WHERE command_id = ?
        LIMIT 1
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, commandId.uuidString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeWatchReceiptRow(stmt)
    }

    @discardableResult
    func insertWatchReceiptInFlight(
        _ command: WatchCommand,
        transport: WatchTransport,
        receivedAt: Date
    ) -> Bool {
        guard isWatchStorageAvailable, let db else { return false }
        let sql = """
        INSERT INTO watch_command_receipts (
            command_id, kind, transport, issued_at_utc, occurred_at_utc, received_at_utc,
            expected_session_id, status, ack_json, result_event_id, result_session_id, updated_at_utc
        ) VALUES (?, ?, ?, ?, ?, ?, ?, 'in_flight', NULL, NULL, NULL, ?)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }

        let issuedStr = isoFormatter.string(from: command.issuedAt)
        let receivedStr = isoFormatter.string(from: receivedAt)
        sqlite3_bind_text(stmt, 1, command.commandId.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, command.kind.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, transport.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, issuedStr, -1, SQLITE_TRANSIENT)
        if let occurredAt = command.occurredAt {
            sqlite3_bind_text(stmt, 5, isoFormatter.string(from: occurredAt), -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        sqlite3_bind_text(stmt, 6, receivedStr, -1, SQLITE_TRANSIENT)
        if let expectedSessionId = command.expectation.sessionId {
            sqlite3_bind_text(stmt, 7, expectedSessionId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 7)
        }
        sqlite3_bind_text(stmt, 8, receivedStr, -1, SQLITE_TRANSIENT)

        return sqlite3_step(stmt) == SQLITE_DONE
    }

    @discardableResult
    func finalizeWatchReceipt(
        commandId: UUID,
        ack: WatchCommandAck,
        eventId: String?,
        sessionId: String?,
        updatedAt: Date
    ) -> Bool {
        guard isWatchStorageAvailable, let db else { return false }
        guard let ackData = try? WatchWireCodec.encodeAckData(ack),
              let ackString = String(data: ackData, encoding: .utf8) else {
            return false
        }
        let sql = """
        UPDATE watch_command_receipts
        SET status = 'final', ack_json = ?, result_event_id = ?, result_session_id = ?, updated_at_utc = ?
        WHERE command_id = ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, ackString, -1, SQLITE_TRANSIENT)
        if let eventId {
            sqlite3_bind_text(stmt, 2, eventId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        if let sessionId {
            sqlite3_bind_text(stmt, 3, sessionId, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        sqlite3_bind_text(stmt, 4, isoFormatter.string(from: updatedAt), -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 5, commandId.uuidString, -1, SQLITE_TRANSIENT)

        return sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) == 1
    }

    @discardableResult
    func upsertFinalWatchReceiptTombstone(
        targetCommandId: UUID,
        ack: WatchCommandAck,
        receivedAt: Date
    ) -> Bool {
        guard isWatchStorageAvailable, let db else { return false }
        guard let ackData = try? WatchWireCodec.encodeAckData(ack),
              let ackString = String(data: ackData, encoding: .utf8) else {
            return false
        }
        let sql = """
        INSERT INTO watch_command_receipts (
            command_id, kind, transport, issued_at_utc, occurred_at_utc, received_at_utc,
            expected_session_id, status, ack_json, result_event_id, result_session_id, updated_at_utc
        ) VALUES (?, ?, 'queued', ?, NULL, ?, NULL, 'final', ?, NULL, NULL, ?)
        ON CONFLICT(command_id) DO NOTHING
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }

        let nowStr = isoFormatter.string(from: receivedAt)
        sqlite3_bind_text(stmt, 1, targetCommandId.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, WatchCommandKind.logSleepEvent.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, nowStr, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, nowStr, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 5, ackString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 6, nowStr, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    @discardableResult
    func deleteWatchReceipt(commandId: UUID) -> Bool {
        guard isWatchStorageAvailable, let db else { return false }
        let sql = "DELETE FROM watch_command_receipts WHERE command_id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, commandId.uuidString, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    func fetchInFlightWatchReceipts() -> [WatchCommandReceiptRow] {
        guard isWatchStorageAvailable, let db else { return [] }
        let sql = """
        SELECT command_id, kind, transport, issued_at_utc, occurred_at_utc, received_at_utc,
               expected_session_id, status, ack_json, result_event_id, result_session_id, updated_at_utc
        FROM watch_command_receipts
        WHERE status = 'in_flight'
        ORDER BY received_at_utc ASC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [WatchCommandReceiptRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let row = decodeWatchReceiptRow(stmt) {
                rows.append(row)
            }
        }
        return rows
    }

    func fetchRecentFinalWatchAcks(limit: Int) -> [WatchCommandAck] {
        guard isWatchStorageAvailable, let db, limit > 0 else { return [] }
        let sql = """
        SELECT ack_json
        FROM watch_command_receipts
        WHERE status = 'final' AND ack_json IS NOT NULL
        ORDER BY updated_at_utc DESC, received_at_utc DESC
        LIMIT ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var acks: [WatchCommandAck] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let ptr = sqlite3_column_text(stmt, 0),
                  let data = String(cString: ptr).data(using: .utf8),
                  case .success(let ack) = WatchWireCodec.decodeAckData(data) else {
                continue
            }
            acks.append(ack)
        }
        return acks
    }

    func fetchWatchSourcedEventIds(in eventIds: [String]) -> Set<String> {
        guard isWatchStorageAvailable, let db, !eventIds.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: eventIds.count).joined(separator: ",")
        let sql = """
        SELECT result_event_id
        FROM watch_command_receipts
        WHERE status = 'final' AND result_event_id IN (\(placeholders))
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        for (idx, eventId) in eventIds.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), eventId, -1, SQLITE_TRANSIENT)
        }
        var result: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 0) {
                result.insert(String(cString: ptr))
            }
        }
        return result
    }

    func sleepEventExists(id: String) -> Bool {
        guard isWatchStorageAvailable, let db else { return false }
        let sql = "SELECT 1 FROM sleep_events WHERE id = ? LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    func fetchSleepSessionBounds(sessionId: String) -> WatchSessionBounds? {
        guard isWatchStorageAvailable, let db else { return nil }
        let sql = """
        SELECT session_id, session_date, start_utc, end_utc
        FROM sleep_sessions
        WHERE session_id = ?
        LIMIT 1
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, sessionId, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let idPtr = sqlite3_column_text(stmt, 0),
              let datePtr = sqlite3_column_text(stmt, 1),
              let startPtr = sqlite3_column_text(stmt, 2),
              let start = AppFormatters.parseISO8601Flexible(String(cString: startPtr)) else {
            return nil
        }
        let end: Date? = sqlite3_column_text(stmt, 3).flatMap {
            AppFormatters.parseISO8601Flexible(String(cString: $0))
        }
        return WatchSessionBounds(
            sessionId: String(cString: idPtr),
            sessionDate: String(cString: datePtr),
            start: start,
            end: end
        )
    }

    func pruneWatchCommandReceipts(now: Date) {
        guard isWatchStorageAvailable, let db else { return }
        let cutoff14Days = isoFormatter.string(from: now.addingTimeInterval(-14 * 86_400))
        let deleteOldSQL = """
        DELETE FROM watch_command_receipts
        WHERE status = 'final' AND received_at_utc < ?
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, deleteOldSQL, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, cutoff14Days, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)

        // Keep at most the newest 1000 final rows (never prunes in_flight rows)
        let capSQL = """
        DELETE FROM watch_command_receipts
        WHERE status = 'final' AND command_id NOT IN (
            SELECT command_id FROM watch_command_receipts
            WHERE status = 'final'
            ORDER BY received_at_utc DESC, updated_at_utc DESC
            LIMIT 1000
        )
        """
        sqlite3_exec(db, capSQL, nil, nil, nil)
    }

    private func decodeWatchReceiptRow(_ stmt: OpaquePointer?) -> WatchCommandReceiptRow? {
        guard let stmt,
              let idPtr = sqlite3_column_text(stmt, 0),
              let commandId = UUID(uuidString: String(cString: idPtr)),
              let kindPtr = sqlite3_column_text(stmt, 1),
              let kind = WatchCommandKind(rawValue: String(cString: kindPtr)),
              let transportPtr = sqlite3_column_text(stmt, 2),
              let transport = WatchTransport(rawValue: String(cString: transportPtr)),
              let issuedPtr = sqlite3_column_text(stmt, 3),
              let issuedAt = AppFormatters.parseISO8601Flexible(String(cString: issuedPtr)),
              let receivedPtr = sqlite3_column_text(stmt, 5),
              let receivedAt = AppFormatters.parseISO8601Flexible(String(cString: receivedPtr)),
              let statusPtr = sqlite3_column_text(stmt, 7),
              let status = WatchCommandReceiptRow.Status(rawValue: String(cString: statusPtr)),
              let updatedPtr = sqlite3_column_text(stmt, 11),
              let updatedAt = AppFormatters.parseISO8601Flexible(String(cString: updatedPtr)) else {
            return nil
        }
        let occurredAt = sqlite3_column_text(stmt, 4).flatMap {
            AppFormatters.parseISO8601Flexible(String(cString: $0))
        }
        let expectedSessionId = sqlite3_column_text(stmt, 6).map { String(cString: $0) }
        let ackJson = sqlite3_column_text(stmt, 8).map { String(cString: $0) }
        let resultEventId = sqlite3_column_text(stmt, 9).map { String(cString: $0) }
        let resultSessionId = sqlite3_column_text(stmt, 10).map { String(cString: $0) }
        return WatchCommandReceiptRow(
            commandId: commandId,
            kind: kind,
            transport: transport,
            issuedAt: issuedAt,
            occurredAt: occurredAt,
            receivedAt: receivedAt,
            expectedSessionId: expectedSessionId,
            status: status,
            ackJson: ackJson,
            resultEventId: resultEventId,
            resultSessionId: resultSessionId,
            updatedAt: updatedAt
        )
    }
}
