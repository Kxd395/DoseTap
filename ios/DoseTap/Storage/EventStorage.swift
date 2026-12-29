import Foundation
import Combine
import SQLite3
import DoseCore
import CryptoKit
import os.log

let storageLog = Logger(subsystem: "com.dosetap.app", category: "EventStorage")

// MARK: - SQLite Helpers
// SQLITE_TRANSIENT is a C macro that doesn't exist in Swift
// We use unsafeBitCast to create the equivalent behavior
let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum MedicationStorageFaultPoint: Equatable {
    case open
    case preflight
    case begin
    case delete
    case insert
    case update
    case commit
    case rollback

    var stage: MedicationMutationFailure.Stage {
        switch self {
        case .open: return .open
        case .preflight: return .preflight
        case .begin: return .begin
        case .delete: return .delete
        case .insert: return .insert
        case .update: return .update
        case .commit: return .commit
        case .rollback: return .rollback
        }
    }
}

struct MedicationStorageInjectedFailure: Error, Equatable {
    let code: MedicationMutationFailure.Code
    let sqliteCode: Int32?
    let detail: String

    init(
        code: MedicationMutationFailure.Code,
        sqliteCode: Int32? = nil,
        detail: String
    ) {
        self.code = code
        self.sqliteCode = sqliteCode
        self.detail = detail
    }
}

typealias MedicationStorageFaultInjector = (MedicationStorageFaultPoint) -> MedicationStorageInjectedFailure?

// MARK: - Event Storage (SQLite)
/// Persists sleep events and dose logs to local SQLite database
@MainActor
public class EventStorage {
    public static let shared = EventStorage()
    public enum CheckInType: String, CaseIterable {
        case preNight = "pre_night"
        case morning = "morning"
        case nightOutcome = "night_outcome"
    }

    enum CheckInQuestionnaireVersion {
        static let preNight = "pre_night.v3.2026-09-10"
        static let morning = "morning.v3.2026-09-10"
    }
    static let localUserIdentifierDefaultsKey = "dosetap.local.user_identifier"
    
    // A replaced database can contain the same IDs and timestamps as the live one.
    var db: OpaquePointer? {
        didSet { medicationUndo = nil }
    }
    @Published var medicationUndo: MedicationUndo?
    let dbPath: String
    var nowProvider: () -> Date = { Date() }
    var timeZoneProvider: () -> TimeZone = { TimeZone.current }
    var medicationFaultInjector: MedicationStorageFaultInjector?
    var databaseInitializationFailure: MedicationStorageInjectedFailure?
    public internal(set) var lastDataResetFailure: DataResetFailure?
    public internal(set) var appliedDatabaseFileProtection: FileProtectionType?
    #if DOSETAP_IPHONE_ONLY
    private(set) var excludeLiveDiaryFromBackup = true
    private(set) var keepsCloudDeletionQueue = false
    #else
    private(set) var excludeLiveDiaryFromBackup = false
    private(set) var keepsCloudDeletionQueue = true
    #endif
    private(set) var isRestoreStage = false
    var databaseFilePolicyFault: ((URL) throws -> Void)?
    
    // ISO8601 formatter for date serialization — reuse shared instance
    var isoFormatter: ISO8601DateFormatter { AppFormatters.iso8601Fractional }

    public struct CurrentSessionState {
        public let sessionId: String?
        public let sessionDate: String?
        public let sessionStart: Date?
        public let sessionEnd: Date?
        public let dose1Time: Date?
        public let dose2Time: Date?
        public let snoozeCount: Int
        public let dose2Skipped: Bool
        public let terminalState: String?
        public let readFailed: Bool

        public init(
            sessionId: String?,
            sessionDate: String?,
            sessionStart: Date?,
            sessionEnd: Date?,
            dose1Time: Date?,
            dose2Time: Date?,
            snoozeCount: Int,
            dose2Skipped: Bool,
            terminalState: String?,
            readFailed: Bool = false
        ) {
            self.sessionId = sessionId
            self.sessionDate = sessionDate
            self.sessionStart = sessionStart
            self.sessionEnd = sessionEnd
            self.dose1Time = dose1Time
            self.dose2Time = dose2Time
            self.snoozeCount = snoozeCount
            self.dose2Skipped = dose2Skipped
            self.terminalState = terminalState
            self.readFailed = readFailed
        }
    }
    
    public internal(set) var restoreRecoveryRequired = false
    var restoreFaultInjector: ((RestoreBoundary) throws -> Void)?
    public static let constantsVersion = "1.0.0"
    public static let schemaUserVersion = 5

    init(
        dbPath: String,
        medicationFaultInjector: MedicationStorageFaultInjector?,
        excludeLiveDiaryFromBackup: Bool? = nil,
        keepsCloudDeletionQueue: Bool? = nil,
        recoveryNoticeDefaults: UserDefaults? = nil
    ) {
        self.dbPath = dbPath
        self.medicationFaultInjector = medicationFaultInjector
        #if DEBUG
        if let excludeLiveDiaryFromBackup { self.excludeLiveDiaryFromBackup = excludeLiveDiaryFromBackup }
        if let keepsCloudDeletionQueue { self.keepsCloudDeletionQueue = keepsCloudDeletionQueue }
        #endif
        // The app delegate can open the Store diary before DoseTapApp.init runs.
        if let defaults = recoveryNoticeDefaults {
            DiaryRecoveryNotice.migrateSetupIfNeeded(defaults: defaults)
        }
        let completedSetup = recoveryNoticeDefaults?.bool(forKey: SetupWizardService.setupCompletedKey) == true
        let opening = recoverInterruptedRestoreIfNeeded()
        guard opening != .handledByRecovery else { return }
        if openDatabase(), createTables() {
            if let defaults = recoveryNoticeDefaults {
                DiaryRecoveryNotice.recordOpening(
                    defaults: defaults, completedSetup: completedSetup, existed: opening == .existing,
                    opened: databaseInitializationFailure == nil && db != nil
                )
            }
            storageLog.info("EventStorage initialized at: \(self.dbPath)")
        }
    }

    // Validation must not recursively run startup recovery, create a database or lower file protection.
    init(unopenedRestorePath: String) {
        dbPath = unopenedRestorePath
        isRestoreStage = true
    }

    public convenience init(dbPath: String) {
        self.init(dbPath: dbPath, medicationFaultInjector: nil)
    }

    private convenience init() {
        #if DEBUG && targetEnvironment(simulator)
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--uitesting"), process.arguments.contains("--uitesting-independent-diary"),
           let identifier = process.environment["DOSETAP_DIARY_TEST_ID"].flatMap(UUID.init(uuidString:)) {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("ui-diary-\(identifier.uuidString).sqlite")
            do {
                if !FileManager.default.fileExists(atPath: url.path) {
                    guard let encoded = process.environment["DOSETAP_DIARY_TEST_FIXTURE"],
                          let data = Data(base64Encoded: encoded) else { throw CocoaError(.fileReadCorruptFile) }
                    let sqlite = try (data as NSData).decompressed(using: .zlib)
                    try (sqlite as Data).write(to: url, options: .atomic)
                }
                self.init(dbPath: url.path)
            } catch {
                // A failed fixture gets an isolated empty store. The intended records must exist for the test to pass.
                storageLog.error("Diary UI test fixture could not be opened.")
                self.init(dbPath: ":memory:")
            }
            return
        }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--uitesting"),
           let token = ProcessInfo.processInfo.environment["DOSETAP_DAYTIME_TEST_ID"], let id = UUID(uuidString: token) {
            self.init(dbPath: FileManager.default.temporaryDirectory.appendingPathComponent("daytime-ui-\(id.uuidString).sqlite").path)
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--uitesting-daytime-correction") {
                do {
                    if try daytimeCheckIns().revisions.isEmpty,
                       let observationID = UUID(uuidString: "00000000-0000-4000-8000-000000000107") {
                        let assessedAt = Date(timeIntervalSince1970: 1_700_000_000)
                        _ = try saveDaytimeCheckIn(DaytimeCheckIn(id: observationID, assessedAt: assessedAt,
                            recordedAt: assessedAt.addingTimeInterval(300), timeZoneIdentifier: "America/New_York", response: 3))
                    }
                } catch { storageLog.error("Isolated correction UI fixture could not be prepared") }
            }
            if ProcessInfo.processInfo.arguments.contains("--uitesting-reset-delete-failure") {
                let result = sqlite3_exec(db, "CREATE TRIGGER IF NOT EXISTS reject_ui_reset BEFORE DELETE ON daytime_checkins BEGIN SELECT RAISE(ABORT, 'synthetic reset failure'); END", nil, nil, nil)
                if result != SQLITE_OK { storageLog.error("Isolated reset failure fixture could not be prepared") }
            }
            #endif
            if ProcessInfo.processInfo.arguments.contains("--uitesting-daytime-overlap") {
                do {
                    if try daytimeCheckIns().revisions.isEmpty {
                        let time = Date().addingTimeInterval(-600)
                        for (id, offset) in [("00000000-0000-4000-8000-000000000001", 0.0), ("00000000-0000-4000-8000-000000000002", 1.0)] {
                            guard let uuid = UUID(uuidString: id) else { continue }
                            let observed = time.addingTimeInterval(offset)
                            _ = try saveDaytimeCheckIn(DaytimeCheckIn(id: uuid, assessedAt: observed, recordedAt: observed, timeZoneIdentifier: "UTC", response: 3))
                        }
                    }
                } catch { storageLog.error("Isolated daytime UI fixture could not be prepared") }
            }
            if ProcessInfo.processInfo.arguments.contains("--uitesting-daytime-source") {
                do {
                    if try napDiary() == nil {
                        let now = Date().addingTimeInterval(-600)
                        var document = NapDiaryDocument()
                        document.episodes = [NapEpisode(id: "synthetic-nap-source", day: NapEpisode.day(now, "UTC"), timeZoneID: "UTC", start: now.addingTimeInterval(-900), end: now.addingTimeInterval(-300), recordedAt: now)]
                        try saveNapDiary(document, expectedRevision: nil)
                    }
                } catch { storageLog.error("Isolated nap-source UI fixture could not be prepared") }
            }
            return
        }
        #endif
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let database = documentsPath.appendingPathComponent("dosetap_events.sqlite")
        #if DOSETAP_IPHONE_ONLY
        self.init(dbPath: database.path, medicationFaultInjector: nil, recoveryNoticeDefaults: .standard)
        #else
        self.init(dbPath: database.path)
        #endif
    }

    #if DEBUG
    public static func inMemory() -> EventStorage {
        EventStorage(dbPath: ":memory:")
    }
    #endif
    
    deinit {
        sqlite3_close(db)
    }

    func injectedMedicationFailure(
        at point: MedicationStorageFaultPoint
    ) -> MedicationStorageInjectedFailure? {
        medicationFaultInjector?(point)
    }

    func medicationStorageFailure(
        sqliteCode: Int32,
        detail: String
    ) -> MedicationStorageInjectedFailure {
        let primaryCode = sqliteCode & 0xFF
        let code: MedicationMutationFailure.Code
        switch primaryCode {
        case SQLITE_CANTOPEN:
            code = .databaseUnavailable
        case SQLITE_FULL:
            code = .diskFull
        case SQLITE_CORRUPT, SQLITE_NOTADB:
            code = .corrupted
        case SQLITE_CONSTRAINT:
            code = .constraint
        case SQLITE_BUSY, SQLITE_LOCKED:
            code = .busy
        case SQLITE_IOERR:
            code = .io
        default:
            code = .statement
        }
        return MedicationStorageInjectedFailure(
            code: code,
            sqliteCode: sqliteCode,
            detail: detail
        )
    }
    
    // MARK: - Sleep Event Operations
    
    /// Insert a sleep event
    @discardableResult
    public func insertSleepEvent(
        id: String,
        eventType: String,
        timestamp: Date,
        colorHex: String?,
        notes: String? = nil,
        sessionId: String? = nil,
        sessionDate: String? = nil
    ) -> Bool {
        let resolvedSessionDate = sessionDate ?? currentSessionDate()
        let saved = insertSleepEvent(
            id: id,
            eventType: eventType,
            timestamp: timestamp,
            sessionDate: resolvedSessionDate,
            sessionId: sessionId,
            colorHex: colorHex,
            notes: notes
        )
        guard saved else { return false }
        #if DEBUG
        let timestampStr = isoFormatter.string(from: timestamp)
        storageLog.debug("Sleep event saved: \(eventType, privacy: .public) at \(timestampStr, privacy: .public)")
        #endif
        return true
    }
    
    /// Fetch sleep events for current session (tonight)
    public func fetchTonightsSleepEvents() -> [StoredSleepEvent] {
        let sessionDate = currentSessionDate()
        return fetchSleepEvents(forSession: sessionDate)
    }
    
    /// Fetch sleep events for a specific session date
    public func fetchSleepEvents(forSession sessionDate: String) -> [StoredSleepEvent] {
        let sql = """
        SELECT id, event_type, timestamp, session_date, color_hex, notes
        FROM sleep_events
        WHERE session_date = ?
        ORDER BY timestamp DESC
        """
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_text(stmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
        
        var events: [StoredSleepEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(stmt, 0))
            let eventType = String(cString: sqlite3_column_text(stmt, 1))
            let timestampStr = String(cString: sqlite3_column_text(stmt, 2))
            let timestamp = isoFormatter.date(from: timestampStr) ?? Date()
            
            var colorHex: String? = nil
            if let colorText = sqlite3_column_text(stmt, 4) {
                colorHex = String(cString: colorText)
            }
            
            var notes: String? = nil
            if let notesText = sqlite3_column_text(stmt, 5) {
                notes = String(cString: notesText)
            }
            
            events.append(StoredSleepEvent(
                id: id,
                eventType: eventType,
                timestamp: timestamp,
                sessionDate: sessionDate,
                colorHex: colorHex,
                notes: notes
            ))
        }
        
        return events
    }

    /// Fetch sleep events for a specific session id (preferred for active sessions)
    public func fetchSleepEvents(forSessionId sessionId: String) -> [StoredSleepEvent] {
        let sql = """
        SELECT id, event_type, timestamp, session_date, color_hex, notes
        FROM sleep_events
        WHERE session_id = ?
        ORDER BY timestamp DESC
        """
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_text(stmt, 1, sessionId, -1, SQLITE_TRANSIENT)
        
        var events: [StoredSleepEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(stmt, 0))
            let eventType = String(cString: sqlite3_column_text(stmt, 1))
            let timestampStr = String(cString: sqlite3_column_text(stmt, 2))
            let timestamp = isoFormatter.date(from: timestampStr) ?? Date()
            let sessionDate = String(cString: sqlite3_column_text(stmt, 3))
            
            var colorHex: String? = nil
            if let colorText = sqlite3_column_text(stmt, 4) {
                colorHex = String(cString: colorText)
            }
            
            var notes: String? = nil
            if let notesText = sqlite3_column_text(stmt, 5) {
                notes = String(cString: notesText)
            }
            
            events.append(StoredSleepEvent(
                id: id,
                eventType: eventType,
                timestamp: timestamp,
                sessionDate: sessionDate,
                colorHex: colorHex,
                notes: notes
            ))
        }
        
        return events
    }
    
    /// Get count of events for tonight
    public func tonightsEventCount() -> Int {
        let sessionDate = currentSessionDate()
        let sql = "SELECT COUNT(*) FROM sleep_events WHERE session_date = ?"
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_text(stmt, 1, sessionDate, -1, SQLITE_TRANSIENT)
        
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }
    
    /// Get all events grouped by session for history view
    public func fetchAllSessions(limit: Int = 30) -> [String: [StoredSleepEvent]] {
        let sql = """
        SELECT id, event_type, timestamp, session_date, color_hex, notes
        FROM sleep_events
        ORDER BY timestamp DESC
        LIMIT ?
        """
        
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return [:]
        }
        defer { sqlite3_finalize(stmt) }
        
        sqlite3_bind_int(stmt, 1, Int32(limit * 20)) // Assume ~20 events per session
        
        var sessionEvents: [String: [StoredSleepEvent]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = String(cString: sqlite3_column_text(stmt, 0))
            let eventType = String(cString: sqlite3_column_text(stmt, 1))
            let timestampStr = String(cString: sqlite3_column_text(stmt, 2))
            let sessionDate = String(cString: sqlite3_column_text(stmt, 3))
            let timestamp = isoFormatter.date(from: timestampStr) ?? Date()
            
            var colorHex: String? = nil
            if let colorText = sqlite3_column_text(stmt, 4) {
                colorHex = String(cString: colorText)
            }
            
            let event = StoredSleepEvent(
                id: id,
                eventType: eventType,
                timestamp: timestamp,
                sessionDate: sessionDate,
                colorHex: colorHex,
                notes: nil
            )
            
            if sessionEvents[sessionDate] == nil {
                sessionEvents[sessionDate] = []
            }
            sessionEvents[sessionDate]?.append(event)
        }
        
        return sessionEvents
    }
}

    
