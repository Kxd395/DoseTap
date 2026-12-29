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

    /// Checked reads distinguish a missing row from a failed or partial query.
    func checkedWatchReceipt(_ id: UUID) throws -> WatchCommandReceiptRow? {
        let rows: [WatchCommandReceiptRow] = try readExportRows("""
            SELECT command_id, kind, transport, issued_at_utc, occurred_at_utc, received_at_utc,
                   expected_session_id, status, ack_json, result_event_id, result_session_id, updated_at_utc
            FROM watch_command_receipts WHERE command_id = ?
            """, binding: id.uuidString) { stmt in
            for column in 0..<sqlite3_column_count(stmt) where sqlite3_column_type(stmt, column) != SQLITE_NULL {
                guard let text = try StoredExportColumn(statement: stmt, index: column).text,
                      !text.utf8.contains(0) else { throw ExportReadError.unreadable }
            }
            guard let row = decodeWatchReceiptRow(stmt), row.commandId == id,
                  row.occurredAt != nil || sqlite3_column_type(stmt, 4) == SQLITE_NULL else {
                throw ExportReadError.unreadable
            }
            switch row.status {
            case .final:
                guard let ack = row.decodedAck, ack.commandId == id, ack.kind == row.kind,
                      ack.outcome.isStoredInLedger, !ack.isReplay,
                      ack.committedEventId == row.resultEventId, ack.committedSessionId == row.resultSessionId else {
                    throw ExportReadError.unreadable
                }
            case .inFlight:
                guard row.ackJson == nil, row.resultEventId == nil, row.resultSessionId == nil else {
                    throw ExportReadError.unreadable
                }
            }
            return row
        }
        guard rows.count <= 1 else { throw ExportReadError.unreadable }
        return rows.first
    }

    struct WatchSleepRow {
        let id: String
        let session: String
        let type: String
        let occurred: Date
        let hasNotes: Bool

        func matches(_ receipt: WatchCommandReceiptRow) -> Bool {
            receipt.kind == .logSleepEvent && id == receipt.commandId.uuidString &&
                occurred == receipt.occurredAt && WatchSleepEventKind(rawValue: type) != nil &&
                (receipt.expectedSessionId == nil || receipt.expectedSessionId == session) &&
                (receipt.resultSessionId == nil || receipt.resultSessionId == session)
        }
    }

    func checkedWatchSleepRow(_ id: UUID) throws -> WatchSleepRow? {
        let rows: [WatchSleepRow] = try readExportRows("""
            SELECT session_id, event_type, timestamp, notes IS NOT NULL FROM sleep_events WHERE id = ?
            """, binding: id.uuidString) { stmt in
            guard let session = try StoredExportColumn(statement: stmt, index: 0).text, !session.isEmpty,
                  let type = try StoredExportColumn(statement: stmt, index: 1).text,
                  let raw = try StoredExportColumn(statement: stmt, index: 2).text,
                  let occurred = AppFormatters.parseISO8601Flexible(raw) else { throw ExportReadError.unreadable }
            return WatchSleepRow(id: id.uuidString, session: session, type: type, occurred: occurred,
                                 hasNotes: sqlite3_column_int(stmt, 3) != 0)
        }
        guard rows.count <= 1 else { throw ExportReadError.unreadable }
        return rows.first
    }

    private func verifiedFinal(_ ack: WatchCommandAck) throws -> WatchCommandReceiptRow {
        let json = try WatchWireCodec.encodeAckData(ack)
        guard let receipt = try checkedWatchReceipt(ack.commandId), receipt.status == .final,
              receipt.ackJson?.utf8.elementsEqual(json) == true else { throw ExportReadError.unreadable }
        return receipt
    }

    /// The caller owns the transaction. An ignored UPDATE or a rewritten ACK must roll it back.
    @discardableResult
    private func finishWatchCommand(_ ack: WatchCommandAck) throws -> WatchCommandReceiptRow {
        guard finalizeWatchReceipt(commandId: ack.commandId, ack: ack, eventId: ack.committedEventId,
                                   sessionId: ack.committedSessionId, updatedAt: ack.decidedAt) else {
            throw ExportReadError.unreadable
        }
        return try verifiedFinal(ack)
    }

    /// A log can have committed just before interruption or failure of the final receipt write.
    /// Never discard a pending row on a failed read, or repeat the insert over an existing event.
    func recoverWatchLog(_ id: UUID, now: Date) throws -> WatchCommandReceiptRow? {
        try withSQLiteTransaction {
            guard let pending = try checkedWatchReceipt(id), pending.kind == .logSleepEvent,
                  pending.status == .inFlight else { throw ExportReadError.unreadable }
            guard let event = try checkedWatchSleepRow(id) else {
                guard deleteWatchReceipt(commandId: id), try checkedWatchReceipt(id) == nil else {
                    throw ExportReadError.unreadable
                }
                return nil
            }
            guard event.matches(pending) else { throw ExportReadError.unreadable }
            return try finishWatchCommand(.init(commandId: id, kind: .logSleepEvent, outcome: .committed,
                message: "Saved", committedEventId: event.id, committedSessionId: event.session, decidedAt: now))
        }
    }

    func finishWatchLog(_ ack: WatchCommandAck) throws {
        try withSQLiteTransaction {
            guard let row = try checkedWatchReceipt(ack.commandId),
                  row.kind == .logSleepEvent, row.status == .inFlight else { throw ExportReadError.unreadable }
            if ack.outcome.isSuccessLike {
                guard let event = try checkedWatchSleepRow(row.commandId), event.matches(row),
                      ack.committedEventId == event.id, ack.committedSessionId == event.session else {
                    throw ExportReadError.unreadable
                }
            }
            try finishWatchCommand(ack)
        }
    }

    /// Do not expose a legacy split-write success in a snapshot or a direct replay
    /// unless the matching log was durably cancelled or is still absent after deletion.
    private func verifyWatchUndoReplay(_ ack: WatchCommandAck) throws {
        guard let id = ack.committedEventId.flatMap(UUID.init(uuidString:)),
              let target = try checkedWatchReceipt(id), target.kind == .logSleepEvent,
              target.decodedAck?.outcome == .blocked(.cancelledByUndo) ||
                (target.decodedAck?.outcome == .committed && target.resultEventId == id.uuidString),
              try checkedWatchSleepRow(id) == nil else { throw ExportReadError.unreadable }
    }

    /// No suspension or repository publication until SQLite commits the entire Undo.
    func commitWatchUndo(_ command: WatchCommand, transport: WatchTransport, now: Date) throws
        -> (ack: WatchCommandAck, deleted: WatchSleepRow?) {
        guard isWatchStorageAvailable, command.kind == .undoSleepEvent,
              case .undoSleepEvent(let targetID) = command.payload else { throw ExportReadError.unreadable }
        let id = command.commandId
        let eventID = targetID.uuidString
        return try withSQLiteTransaction {
            if let prior = try checkedWatchReceipt(id) {
                guard prior.kind == .undoSleepEvent,
                      isoFormatter.string(from: prior.issuedAt) == isoFormatter.string(from: command.issuedAt),
                      prior.expectedSessionId == command.expectation.sessionId else { throw ExportReadError.unreadable }
                if let ack = prior.decodedAck {
                    if ack.outcome.isSuccessLike {
                        guard ack.committedEventId == eventID else { throw ExportReadError.unreadable }
                        try verifyWatchUndoReplay(ack)
                    }
                    return (ack.asReplay(), nil)
                }
            } else {
                guard insertWatchReceiptInFlight(command, transport: transport, receivedAt: now) else {
                    throw ExportReadError.unreadable
                }
            }
            @MainActor func refuse(_ outcome: WatchCommandOutcome, _ message: String) throws -> (WatchCommandAck, WatchSleepRow?) {
                let ack = WatchCommandAck(commandId: id, kind: .undoSleepEvent, outcome: outcome,
                                          message: message, decidedAt: now)
                try finishWatchCommand(ack)
                return (ack, nil)
            }
            if let rejection = WatchCommandValidator.validate(command, transport: transport, receivedAt: now) {
                return try refuse(.rejected(rejection), "Undo could not be verified.")
            }
            let target = try checkedWatchReceipt(targetID)
            let event = try checkedWatchSleepRow(targetID)
            let missing = "Review this event in iPhone History."
            if let target {
                guard target.kind == .logSleepEvent else { return try refuse(.blocked(.undoTargetMissing), missing) }
                if target.decodedAck?.outcome == .blocked(.cancelledByUndo) {
                    guard event == nil else { throw ExportReadError.unreadable }
                } else {
                    if target.status == .final {
                        guard target.decodedAck?.outcome == .committed, target.resultEventId == eventID,
                              event != nil else { return try refuse(.blocked(.undoTargetMissing), missing) }
                    }
                    guard let occurred = target.occurredAt else { throw ExportReadError.unreadable }
                    let age = command.issuedAt.timeIntervalSince(occurred)
                    guard age >= 0, age <= WatchCompanionSchema.undoServerLimit else {
                        return try refuse(.blocked(.undoWindowExpired), "Undo window expired. Edit in iPhone History.")
                    }
                    if let event, !event.matches(target) || event.hasNotes {
                        return try refuse(.blocked(.undoTargetMissing), missing)
                    }
                }
            } else if event != nil {
                return try refuse(.blocked(.undoTargetMissing), missing)
            }

            if let event {
                try enqueueCloudKitTombstoneOrThrow(recordType: "DoseTapSleepEvent", recordName: event.id)
                guard sqlite3_changes(db) == 1 else { throw ExportReadError.unreadable }
                try deleteRecordByIdInCurrentTransactionOrThrow(table: "sleep_events", id: event.id)
                guard sqlite3_changes(db) == 1 else { throw ExportReadError.unreadable }
            }
            let expectedTarget: WatchCommandReceiptRow
            if let target, target.status == .final {
                expectedTarget = target
            } else {
                let cancellation = WatchCommandAck(commandId: targetID, kind: .logSleepEvent,
                    outcome: .blocked(.cancelledByUndo), message: "Cancelled on watch.", decidedAt: now)
                if target != nil {
                    expectedTarget = try finishWatchCommand(cancellation)
                } else {
                    guard upsertFinalWatchReceiptTombstone(targetCommandId: targetID, ack: cancellation, receivedAt: now)
                    else { throw ExportReadError.unreadable }
                    expectedTarget = try verifiedFinal(cancellation)
                }
            }
            let ack = WatchCommandAck(commandId: id, kind: .undoSleepEvent, outcome: .committed,
                message: event == nil ? "Undo recorded." : "Event removed.", committedEventId: eventID,
                committedSessionId: event?.session ?? target?.expectedSessionId, decidedAt: now)
            try finishWatchCommand(ack)
            guard try checkedWatchReceipt(targetID) == expectedTarget, try checkedWatchSleepRow(targetID) == nil else {
                throw ExportReadError.unreadable
            }
            if event != nil {
                let tombstones = try readExportRows("""
                    SELECT 1 FROM cloudkit_tombstones WHERE key = 'DoseTapSleepEvent:' || ?1
                      AND record_type = 'DoseTapSleepEvent' AND record_name = ?1
                    """, binding: eventID) { _ in true }
                guard tombstones == [true] else { throw ExportReadError.unreadable }
            }
            return (ack, event)
        }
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

        return sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) == 1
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
        WHERE command_id = ? AND status = 'in_flight'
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
        return sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) == 1
    }

    @discardableResult
    func deleteWatchReceipt(commandId: UUID) -> Bool {
        guard isWatchStorageAvailable, let db else { return false }
        let sql = "DELETE FROM watch_command_receipts WHERE command_id = ? AND status = 'in_flight'"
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
            if ack.kind == .undoSleepEvent && ack.outcome.isSuccessLike {
                do {
                    guard try checkedWatchReceipt(ack.commandId)?.decodedAck == ack else { continue }
                    try verifyWatchUndoReplay(ack)
                } catch { continue }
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
