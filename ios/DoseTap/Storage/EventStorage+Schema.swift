import Foundation
import SQLite3
import DoseCore
import CryptoKit

@MainActor
extension EventStorage {
    // MARK: - Database Setup
    
    /// Class C keeps the live diary available after first unlock. Staging stays Class A.
    func applyDatabaseFileProtection(requirePrimary: Bool = true, replacing: Bool = false) throws {
        guard !dbPath.isEmpty, dbPath != ":memory:" else { return }
        appliedDatabaseFileProtection = nil
        let files = RestoreFiles(dbPath)
        let protection: FileProtectionType = isRestoreStage ? .complete : .completeUntilFirstUserAuthentication
        // A promoted staging file carries its exclusion across rename. Clear that flag
        // on developer restores, leaving ordinary developer installs untouched.
        let excluded: Bool? = isRestoreStage || excludeLiveDiaryFromBackup ? true : (replacing ? false : nil)
        do {
            try files.protect(files.live, protection: protection, excluding: excluded,
                              requirePrimary: requirePrimary, fault: databaseFilePolicyFault)
            if requirePrimary { appliedDatabaseFileProtection = protection }
        } catch {
            throw EncryptedBackupError.databaseUnavailable
        }
    }

    private func secureOpenedDatabase() -> Bool {
        do { try applyDatabaseFileProtection(); return true }
        catch {
            databaseInitializationFailure = medicationStorageFailure(sqliteCode: SQLITE_IOERR,
                detail: "Unable to verify diary file protection")
            sqlite3_close_v2(db)
            db = nil
            return false
        }
    }

    @discardableResult
    func openDatabase(allowCreate: Bool = true) -> Bool {
        if let injected = injectedMedicationFailure(at: .open) {
            databaseInitializationFailure = injected
            db = nil
            return false
        }

        let openFlags = SQLITE_OPEN_READWRITE
            | (allowCreate ? SQLITE_OPEN_CREATE : 0)
            | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        let openResult = sqlite3_open_v2(dbPath, &db, openFlags, nil)
        if openResult != SQLITE_OK {
            let detail = db.map { String(cString: sqlite3_errmsg($0)) }
                ?? "SQLite did not return a database handle"
            databaseInitializationFailure = medicationStorageFailure(
                sqliteCode: openResult,
                detail: detail
            )
            storageLog.error("Failed to open database: \(detail)")
            sqlite3_close(db)
            db = nil
            return false
        }
        
        guard secureOpenedDatabase() else { return false }
        // Enable foreign key enforcement (required for CASCADE to work)
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA foreign_keys = ON", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)

        // Improve crash resilience and concurrent read/write behavior.
        if sqlite3_prepare_v2(db, "PRAGMA journal_mode = WAL", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)

        return secureOpenedDatabase()
    }
    
    /// Check if foreign keys are enabled (for test assertions)
    public func isForeignKeysEnabled() -> Bool {
        var stmt: OpaquePointer?
        var enabled = false
        if sqlite3_prepare_v2(db, "PRAGMA foreign_keys", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                enabled = sqlite3_column_int(stmt, 0) == 1
            }
        }
        sqlite3_finalize(stmt)
        return enabled
    }
    
    @discardableResult
    func createTables() -> Bool {
        guard let db, sqlite3_get_autocommit(db) != 0 else {
            databaseInitializationFailure = medicationStorageFailure(sqliteCode: SQLITE_MISUSE, detail: "Schema initialization requires an available idle connection")
            return false
        }
        let createSQL = """
        CREATE TABLE IF NOT EXISTS daytime_events (
            revision_id TEXT PRIMARY KEY, event_id TEXT NOT NULL, payload TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_daytime_event ON daytime_events(event_id);
        CREATE TABLE IF NOT EXISTS daytime_checkins (
            revision_id TEXT PRIMARY KEY, observation_id TEXT NOT NULL, payload TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_daytime_observation ON daytime_checkins(observation_id);
        CREATE TABLE IF NOT EXISTS medication_preset_revisions (
            id TEXT PRIMARY KEY, preset_id TEXT NOT NULL, predecessor_id TEXT,
            recorded_at_utc TEXT NOT NULL, payload TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS confirmed_medication_administrations (
            id TEXT PRIMARY KEY, revision_id TEXT NOT NULL REFERENCES medication_preset_revisions(id),
            recorded_at_utc TEXT NOT NULL, occurred_at_utc TEXT, payload TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS daytime_prompt_state (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            payload TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS supply_state (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            payload TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS work_block_context (
            id INTEGER PRIMARY KEY CHECK (id = 1), payload TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS physician_review_records (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL CHECK (kind IN ('visit', 'report')), payload TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS nap_diary (
            id INTEGER PRIMARY KEY CHECK (id = 1), payload TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS work_wake_schedule (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            payload TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );

        -- Sleep events table
        CREATE TABLE IF NOT EXISTS sleep_events (
            id TEXT PRIMARY KEY,
            event_type TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            session_date TEXT NOT NULL,
            session_id TEXT,
            color_hex TEXT,
            notes TEXT,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        
        -- Dose events table
        CREATE TABLE IF NOT EXISTS dose_events (
            id TEXT PRIMARY KEY,
            event_type TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            session_date TEXT NOT NULL,
            session_id TEXT,
            metadata TEXT,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        
        -- Current session state
        CREATE TABLE IF NOT EXISTS current_session (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            dose1_time TEXT,
            dose2_time TEXT,
            snooze_count INTEGER DEFAULT 0,
            dose2_skipped INTEGER DEFAULT 0,
            session_date TEXT NOT NULL,
            session_id TEXT,
            session_start_utc TEXT,
            session_end_utc TEXT,
            updated_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        
        -- Sleep session metadata (non-calendar lifecycle)
        CREATE TABLE IF NOT EXISTS dashboard_dose_reviews (
            observation_id TEXT PRIMARY KEY,
            session_date TEXT NOT NULL,
            payload TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS dashboard_provider_associations (
            episode_id TEXT PRIMARY KEY, provider TEXT NOT NULL, session_id TEXT NOT NULL,
            session_date TEXT NOT NULL, session_fingerprint TEXT NOT NULL, episode_fingerprint TEXT NOT NULL,
            revision TEXT NOT NULL, recorded_at TEXT NOT NULL, UNIQUE(provider, session_id)
        );

        CREATE TABLE IF NOT EXISTS sleep_sessions (
            session_id TEXT PRIMARY KEY,
            session_date TEXT NOT NULL,
            start_utc TEXT NOT NULL,
            end_utc TEXT,
            terminal_state TEXT,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP,
            updated_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        
        -- Pre-sleep log table (context capture before session)
        CREATE TABLE IF NOT EXISTS pre_sleep_logs (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            created_at_utc TEXT NOT NULL,
            local_offset_minutes INTEGER NOT NULL,
            completion_state TEXT NOT NULL DEFAULT 'partial',
            answers_json TEXT NOT NULL DEFAULT '{}',
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        
        -- Morning check-in table (Phase 2: comprehensive morning questionnaire)
        CREATE TABLE IF NOT EXISTS morning_checkins (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            session_date TEXT NOT NULL,
            
            -- Core sleep assessment (always captured)
            sleep_quality REAL NOT NULL DEFAULT 3,
            feel_rested TEXT NOT NULL DEFAULT 'moderate',
            grogginess TEXT NOT NULL DEFAULT 'mild',
            sleep_inertia_duration TEXT NOT NULL DEFAULT 'fiveToFifteen',
            dream_recall TEXT NOT NULL DEFAULT 'none',
            
            -- Physical symptoms (optional - JSON blob for flexibility, includes painNotes)
            has_physical_symptoms INTEGER NOT NULL DEFAULT 0,
            physical_symptoms_json TEXT,
            
            -- Respiratory symptoms (optional - JSON blob, includes respiratoryNotes)
            has_respiratory_symptoms INTEGER NOT NULL DEFAULT 0,
            respiratory_symptoms_json TEXT,
            
            -- Mental state (always captured)
            mental_clarity INTEGER NOT NULL DEFAULT 5,
            mood TEXT NOT NULL DEFAULT 'neutral',
            anxiety_level TEXT NOT NULL DEFAULT 'none',
            stress_level INTEGER,
            stress_context_json TEXT,
            readiness_for_day INTEGER NOT NULL DEFAULT 3,
            
            -- Narcolepsy-specific flags
            had_sleep_paralysis INTEGER NOT NULL DEFAULT 0,
            had_hallucinations INTEGER NOT NULL DEFAULT 0,
            had_automatic_behavior INTEGER NOT NULL DEFAULT 0,
            fell_out_of_bed INTEGER NOT NULL DEFAULT 0,
            had_confusion_on_waking INTEGER NOT NULL DEFAULT 0,
            
            -- Sleep Therapy Device (NEW)
            used_sleep_therapy INTEGER NOT NULL DEFAULT 0,
            sleep_therapy_json TEXT,
            timing_context_json TEXT,

            -- Notes
            notes TEXT,
            
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );

        -- Normalized questionnaire submissions (pre-night + morning)
        -- Keeps question-id keyed answers and versioning for trend analysis.
        CREATE TABLE IF NOT EXISTS checkin_submissions (
            id TEXT PRIMARY KEY,
            source_record_id TEXT NOT NULL,
            session_id TEXT,
            session_date TEXT NOT NULL,
            checkin_type TEXT NOT NULL,
            questionnaire_version TEXT NOT NULL,
            user_id TEXT NOT NULL,
            submitted_at_utc TEXT NOT NULL,
            local_offset_minutes INTEGER NOT NULL,
            responses_json TEXT NOT NULL,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP,
            UNIQUE(source_record_id, checkin_type)
        );

        -- CloudKit tombstones for outbound delete sync
        CREATE TABLE IF NOT EXISTS cloudkit_tombstones (
            key TEXT PRIMARY KEY,
            record_type TEXT NOT NULL,
            record_name TEXT NOT NULL,
            created_at TEXT NOT NULL
        );

        -- Database-scoped migration ledger. UserDefaults flags are not enough
        -- because the SQLite file can be restored or moved independently.
        CREATE TABLE IF NOT EXISTS schema_migrations (
            id TEXT PRIMARY KEY,
            applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        );
        
        -- Indexes for performance
        
        -- Medication events (Adderall, etc.) - local-only, session-linked
        CREATE TABLE IF NOT EXISTS medication_events (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            session_date TEXT NOT NULL,
            medication_id TEXT NOT NULL,
            dose_mg INTEGER NOT NULL,
            dose_unit TEXT NOT NULL DEFAULT 'mg',
            formulation TEXT NOT NULL DEFAULT 'ir',
            taken_at_utc TEXT NOT NULL,
            local_offset_minutes INTEGER NOT NULL DEFAULT 0,
            notes TEXT,
            confirmed_duplicate INTEGER DEFAULT 0,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        
        -- Indexes for medication events

        -- Medication inventory snapshots used by Studio export.
        CREATE TABLE IF NOT EXISTS inventory_snapshots (
            id TEXT PRIMARY KEY,
            as_of_utc TEXT NOT NULL,
            medication_name TEXT NOT NULL,
            bottles_remaining INTEGER NOT NULL DEFAULT 0 CHECK (bottles_remaining >= 0),
            doses_remaining INTEGER NOT NULL DEFAULT 0 CHECK (doses_remaining >= 0),
            estimated_days_left INTEGER,
            next_refill_date TEXT,
            notes TEXT,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );


        -- Native symptom event foundation for future body-map check-ins.
        CREATE TABLE IF NOT EXISTS symptom_events (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            session_date TEXT NOT NULL,
            phase TEXT NOT NULL,
            source TEXT NOT NULL,
            source_record_id TEXT,
            source_entry_key TEXT,
            kind TEXT NOT NULL,
            noticed_at TEXT NOT NULL,
            severity_0_10 INTEGER CHECK (severity_0_10 IS NULL OR severity_0_10 BETWEEN 0 AND 10),
            sleep_disruption INTEGER NOT NULL DEFAULT 0 CHECK (sleep_disruption IN (0, 1)),
            still_present INTEGER NOT NULL DEFAULT 0 CHECK (still_present IN (0, 1)),
            functional_impact TEXT,
            note TEXT,
            schema_version INTEGER NOT NULL DEFAULT 1,
            app_version TEXT NOT NULL,
            created_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS symptom_locations (
            id TEXT PRIMARY KEY,
            event_id TEXT NOT NULL,
            body_side TEXT NOT NULL,
            body_region_id TEXT NOT NULL,
            anatomy_layer TEXT NOT NULL,
            precision TEXT NOT NULL,
            confidence TEXT NOT NULL,
            FOREIGN KEY(event_id) REFERENCES symptom_events(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS body_map_points (
            id TEXT PRIMARY KEY,
            location_id TEXT NOT NULL,
            map_id TEXT NOT NULL,
            normalized_x REAL NOT NULL CHECK (normalized_x >= 0.0 AND normalized_x <= 1.0),
            normalized_y REAL NOT NULL CHECK (normalized_y >= 0.0 AND normalized_y <= 1.0),
            zoom_level REAL NOT NULL DEFAULT 1.0 CHECK (zoom_level > 0.0),
            body_view TEXT NOT NULL,
            FOREIGN KEY(location_id) REFERENCES symptom_locations(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS symptom_command_log (
            idempotency_key TEXT PRIMARY KEY,
            command_type TEXT NOT NULL,
            source TEXT NOT NULL,
            source_record_id TEXT,
            source_entry_key TEXT,
            session_id TEXT,
            session_date TEXT,
            status TEXT NOT NULL,
            created_event_id TEXT,
            error_code TEXT,
            created_at TEXT NOT NULL,
            completed_at TEXT
        );

        CREATE TABLE IF NOT EXISTS symptom_summaries (
            session_date TEXT PRIMARY KEY,
            session_id TEXT,
            symptom_count INTEGER NOT NULL,
            highest_severity INTEGER,
            sleep_disruption_count INTEGER NOT NULL,
            still_present_count INTEGER NOT NULL,
            summary_hash TEXT NOT NULL,
            rebuilt_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS watch_command_receipts (
            command_id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            transport TEXT NOT NULL,
            issued_at_utc TEXT NOT NULL,
            occurred_at_utc TEXT,
            received_at_utc TEXT NOT NULL,
            expected_session_id TEXT,
            status TEXT NOT NULL CHECK (status IN ('in_flight', 'final')),
            ack_json TEXT,
            result_event_id TEXT,
            result_session_id TEXT,
            updated_at_utc TEXT NOT NULL
        );

        """

        let indexSQL = """
        CREATE INDEX IF NOT EXISTS idx_preset_revision_owner ON medication_preset_revisions(preset_id);
        CREATE INDEX IF NOT EXISTS idx_confirmed_medication_recorded ON confirmed_medication_administrations(recorded_at_utc);
        CREATE INDEX IF NOT EXISTS idx_sleep_events_session ON sleep_events(session_date);
        CREATE INDEX IF NOT EXISTS idx_sleep_events_timestamp ON sleep_events(timestamp);
        CREATE INDEX IF NOT EXISTS idx_sleep_events_session_type ON sleep_events(session_date, event_type);
        CREATE INDEX IF NOT EXISTS idx_sleep_events_session_id ON sleep_events(session_id);
        CREATE INDEX IF NOT EXISTS idx_dose_events_session ON dose_events(session_date);
        CREATE INDEX IF NOT EXISTS idx_dose_events_session_type ON dose_events(session_date, event_type);
        CREATE INDEX IF NOT EXISTS idx_dose_events_session_id ON dose_events(session_id);
        CREATE INDEX IF NOT EXISTS idx_morning_checkins_session ON morning_checkins(session_date);
        CREATE INDEX IF NOT EXISTS idx_morning_checkins_session_id ON morning_checkins(session_id);
        CREATE INDEX IF NOT EXISTS idx_checkin_submissions_session_date ON checkin_submissions(session_date);
        CREATE INDEX IF NOT EXISTS idx_checkin_submissions_session_id ON checkin_submissions(session_id);
        CREATE INDEX IF NOT EXISTS idx_checkin_submissions_type_time ON checkin_submissions(checkin_type, submitted_at_utc);
        CREATE INDEX IF NOT EXISTS idx_pre_sleep_logs_session_id ON pre_sleep_logs(session_id);
        CREATE INDEX IF NOT EXISTS idx_sleep_sessions_date ON sleep_sessions(session_date);
        CREATE INDEX IF NOT EXISTS idx_cloudkit_tombstones_created ON cloudkit_tombstones(created_at);
        CREATE INDEX IF NOT EXISTS idx_medication_events_session ON medication_events(session_id);
        CREATE INDEX IF NOT EXISTS idx_medication_events_session_date ON medication_events(session_date);
        CREATE INDEX IF NOT EXISTS idx_medication_events_medication ON medication_events(medication_id);
        CREATE INDEX IF NOT EXISTS idx_medication_events_taken_at ON medication_events(taken_at_utc);
        CREATE INDEX IF NOT EXISTS idx_inventory_snapshots_as_of ON inventory_snapshots(as_of_utc);
        CREATE INDEX IF NOT EXISTS idx_inventory_snapshots_medication ON inventory_snapshots(medication_name);
        CREATE INDEX IF NOT EXISTS idx_symptom_events_session_date ON symptom_events(session_date);
        CREATE INDEX IF NOT EXISTS idx_symptom_events_session_id ON symptom_events(session_id);
        CREATE INDEX IF NOT EXISTS idx_symptom_events_phase_kind ON symptom_events(phase, kind);
        CREATE INDEX IF NOT EXISTS idx_symptom_events_source_record ON symptom_events(source, source_record_id);
        CREATE INDEX IF NOT EXISTS idx_symptom_locations_event ON symptom_locations(event_id);
        CREATE INDEX IF NOT EXISTS idx_body_map_points_location ON body_map_points(location_id);
        CREATE INDEX IF NOT EXISTS idx_symptom_command_log_status ON symptom_command_log(status);
        CREATE INDEX IF NOT EXISTS idx_symptom_command_log_source_record ON symptom_command_log(source, source_record_id);
        CREATE INDEX IF NOT EXISTS idx_watch_receipts_received ON watch_command_receipts(received_at_utc);
        """
        var began = false
        do {
            let version = try checkedSchemaUserVersion()
            guard version <= EventStorage.schemaUserVersion else {
                throw SchemaMigrationFailure(sqliteCode: SQLITE_MISMATCH)
            }
            try executeSchemaMigration("BEGIN IMMEDIATE TRANSACTION")
            began = true
            try applyDatabaseFileProtection()
            try executeSchemaMigration(createSQL)
            try migrateDatabase()
            try executeSchemaMigration(indexSQL)
            try migrateEventTypesIfNeeded()
            try migrateBriefWakeAliasIfNeeded()
            try migrateSessionIdsToUUIDIfNeeded()
            try deduplicateLegacyEntriesIfNeeded()
            try executeSchemaMigration("PRAGMA user_version = \(EventStorage.schemaUserVersion)")
            guard try checkedSchemaUserVersion() == EventStorage.schemaUserVersion else { throw schemaFailure() }
            try applyDatabaseFileProtection()
            try executeSchemaMigration("COMMIT")
            try applyDatabaseFileProtection()
            databaseInitializationFailure = nil
            return true
        } catch {
            let code = (error as? SchemaMigrationFailure)?.sqliteCode ?? (error is EncryptedBackupError ? SQLITE_IOERR : SQLITE_ERROR)
            let rollbackFailed = began && sqlite3_get_autocommit(db) == 0
                && sqlite3_exec(db, "ROLLBACK", nil, nil, nil) != SQLITE_OK
            databaseInitializationFailure = medicationStorageFailure(sqliteCode: code,
                detail: rollbackFailed ? "Schema initialization and rollback failed; reopen required" : "Schema initialization failed; reopen required")
            storageLog.error("Schema initialization failed sqlite=\(code, privacy: .public) rollback_failed=\(rollbackFailed, privacy: .public)")
            sqlite3_close_v2(db)
            self.db = nil
            return false
        }
    }

    /// Add new columns if they don't exist (safe migration)
    private func migrateDatabase() throws {
        let migrations = [
            // Morning check-in sleep therapy columns
            AddColumnMigration(table: "morning_checkins", column: "used_sleep_therapy", sql: "ALTER TABLE morning_checkins ADD COLUMN used_sleep_therapy INTEGER NOT NULL DEFAULT 0"),
            AddColumnMigration(table: "morning_checkins", column: "sleep_therapy_json", sql: "ALTER TABLE morning_checkins ADD COLUMN sleep_therapy_json TEXT"),
            // P0: Session terminal state - distinguishes: completed, skipped, expired, aborted
            AddColumnMigration(table: "current_session", column: "terminal_state", sql: "ALTER TABLE current_session ADD COLUMN terminal_state TEXT"),
            AddColumnMigration(table: "current_session", column: "pending_alarm_event_id", sql: "ALTER TABLE current_session ADD COLUMN pending_alarm_event_id TEXT"),
            // Session lifecycle metadata (non-calendar)
            AddColumnMigration(table: "current_session", column: "session_id", sql: "ALTER TABLE current_session ADD COLUMN session_id TEXT"),
            AddColumnMigration(table: "current_session", column: "session_start_utc", sql: "ALTER TABLE current_session ADD COLUMN session_start_utc TEXT"),
            AddColumnMigration(table: "current_session", column: "session_end_utc", sql: "ALTER TABLE current_session ADD COLUMN session_end_utc TEXT"),
            // Session identity on events
            AddColumnMigration(table: "sleep_events", column: "session_id", sql: "ALTER TABLE sleep_events ADD COLUMN session_id TEXT"),
            AddColumnMigration(table: "dose_events", column: "session_id", sql: "ALTER TABLE dose_events ADD COLUMN session_id TEXT"),
            // Sleep Environment feature - captures sleep setup and aids for Morning Check-in
            AddColumnMigration(table: "morning_checkins", column: "has_sleep_environment", sql: "ALTER TABLE morning_checkins ADD COLUMN has_sleep_environment INTEGER NOT NULL DEFAULT 0"),
            AddColumnMigration(table: "morning_checkins", column: "sleep_environment_json", sql: "ALTER TABLE morning_checkins ADD COLUMN sleep_environment_json TEXT"),
            AddColumnMigration(table: "morning_checkins", column: "stress_level", sql: "ALTER TABLE morning_checkins ADD COLUMN stress_level INTEGER"),
            AddColumnMigration(table: "morning_checkins", column: "stress_context_json", sql: "ALTER TABLE morning_checkins ADD COLUMN stress_context_json TEXT"),
            AddColumnMigration(table: "morning_checkins", column: "timing_context_json", sql: "ALTER TABLE morning_checkins ADD COLUMN timing_context_json TEXT"),
            // Dose 3 Hazard Safety: Add hazard flag to dose_events
            AddColumnMigration(table: "dose_events", column: "is_hazard", sql: "ALTER TABLE dose_events ADD COLUMN is_hazard INTEGER DEFAULT 0"),
            // Medication events schema v2: Add missing columns
            AddColumnMigration(table: "medication_events", column: "dose_unit", sql: "ALTER TABLE medication_events ADD COLUMN dose_unit TEXT NOT NULL DEFAULT 'mg'"),
            AddColumnMigration(table: "medication_events", column: "formulation", sql: "ALTER TABLE medication_events ADD COLUMN formulation TEXT NOT NULL DEFAULT 'ir'"),
            AddColumnMigration(table: "medication_events", column: "local_offset_minutes", sql: "ALTER TABLE medication_events ADD COLUMN local_offset_minutes INTEGER NOT NULL DEFAULT 0"),
            // Symptom event source identity: lets edited check-ins replace their derived symptom rows.
            AddColumnMigration(table: "symptom_events", column: "source_record_id", sql: "ALTER TABLE symptom_events ADD COLUMN source_record_id TEXT"),
            AddColumnMigration(table: "symptom_events", column: "source_entry_key", sql: "ALTER TABLE symptom_events ADD COLUMN source_entry_key TEXT"),
            AddColumnMigration(table: "symptom_command_log", column: "source_record_id", sql: "ALTER TABLE symptom_command_log ADD COLUMN source_record_id TEXT"),
            AddColumnMigration(table: "symptom_command_log", column: "source_entry_key", sql: "ALTER TABLE symptom_command_log ADD COLUMN source_entry_key TEXT")
        ]
        
        for migration in migrations {
            if try !columnExists(migration.column, in: migration.table) {
                try executeSchemaMigration(migration.sql)
            }
        }
        
        // Backfill NULL session_id values (P0 data integrity fix)
        try backfillNullSessionIds()
    }

    private struct AddColumnMigration {
        let table: String
        let column: String
        let sql: String
    }

    private func columnExists(_ column: String, in table: String) throws -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(stmt) }
        var found = false
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            guard let name = sqlite3_column_text(stmt, 1) else { throw schemaFailure() }
            found = found || String(cString: name).caseInsensitiveCompare(column) == .orderedSame
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw schemaFailure() }
        return found
    }

    // MARK: - Event Type Normalization Migration

    private func migrateEventTypesIfNeeded() throws {
        try runSchemaMigration(id: "event_types_normalized_v1") {
            let updates = [
                // Lights out
                "UPDATE sleep_events SET event_type = 'lights_out' WHERE lower(event_type) IN ('lights out', 'lightsout', 'lights_out', 'lightout')",
                // Brief wake
                "UPDATE sleep_events SET event_type = 'wake_temp' WHERE lower(event_type) IN ('brief wake', 'briefwake', 'brief_wake')",
                // In bed
                "UPDATE sleep_events SET event_type = 'in_bed' WHERE lower(event_type) IN ('in bed', 'inbed', 'in_bed')",
                // Heart racing
                "UPDATE sleep_events SET event_type = 'heart_racing' WHERE lower(event_type) IN ('heart racing', 'heartracing', 'heart_racing')",
                // Nap start/end
                "UPDATE sleep_events SET event_type = 'nap_start' WHERE lower(event_type) IN ('nap start', 'napstart', 'nap_start')",
                "UPDATE sleep_events SET event_type = 'nap_end' WHERE lower(event_type) IN ('nap end', 'napend', 'nap_end')",
                // Wake final variants
                "UPDATE sleep_events SET event_type = 'wake_final' WHERE lower(event_type) IN ('wake final', 'wakefinal', 'wake_final', 'wake up', 'wakeup')",
                // Common canonical lowercase for simple types
                "UPDATE sleep_events SET event_type = lower(event_type) WHERE lower(event_type) IN ('bathroom','water','snack','pain','anxiety','noise','dream','temperature')"
            ]

            let deleteDoseEvents = """
            DELETE FROM sleep_events
            WHERE lower(event_type) IN (
                'dose 1','dose1','dose_1','dose1_taken',
                'dose 2','dose2','dose_2','dose2_taken',
                'dose 2 (early)','dose2 (early)','dose2_early',
                'dose 2 (late)','dose2 (late)','dose2_late',
                'dose 2 skipped','dose2 skipped','dose2_skipped','dose2skipped',
                'extra dose','extra_dose'
            ) AND EXISTS (
                SELECT 1 FROM dose_events AS canonical
                WHERE canonical.timestamp = sleep_events.timestamp
                  AND (canonical.session_id = sleep_events.session_id
                    OR ((canonical.session_id IS NULL OR canonical.session_id = canonical.session_date)
                      AND (sleep_events.session_id IS NULL OR sleep_events.session_id = sleep_events.session_date)
                      AND canonical.session_date = sleep_events.session_date))
                  AND canonical.event_type = CASE
                    WHEN lower(sleep_events.event_type) IN ('dose 1','dose1','dose_1','dose1_taken') THEN 'dose1'
                    WHEN lower(sleep_events.event_type) IN ('dose 2 skipped','dose2 skipped','dose2_skipped','dose2skipped') THEN 'dose2_skipped'
                    WHEN lower(sleep_events.event_type) IN ('extra dose','extra_dose') THEN 'extra_dose'
                    ELSE 'dose2'
                  END
            )
            """

            for sql in updates {
                try executeSchemaMigration(sql)
            }
            try executeSchemaMigration(deleteDoseEvents)

            storageLog.info("EventStorage: Normalized sleep_events types and removed confirmed duplicate dose rows")
        }
    }

    private func migrateBriefWakeAliasIfNeeded() throws {
        try runSchemaMigration(id: "brief_wake_alias_migration_v1") {
            try executeSchemaMigration("UPDATE sleep_events SET event_type = 'wake_temp' WHERE lower(event_type) = 'brief_wake'")

            storageLog.info("EventStorage: Migrated brief_wake aliases to wake_temp")
        }
    }

    // MARK: - Session ID UUID Migration

    private func migrateSessionIdsToUUIDIfNeeded() throws {
        try runSchemaMigration(id: "session_id_uuid_migration_v1") {
            let legacyIds = try fetchLegacySessionIds()
            guard !legacyIds.isEmpty else { return }

            for legacyId in legacyIds {
                let newId = deterministicSessionUUID(for: legacyId)
                if legacyId == newId { continue }
                try updateSessionId(in: "dose_events", oldId: legacyId, newId: newId)
                try updateSessionId(in: "sleep_events", oldId: legacyId, newId: newId)
                try updateSessionId(in: "sleep_sessions", oldId: legacyId, newId: newId)
                try updateSessionId(in: "current_session", oldId: legacyId, newId: newId)
                try updateSessionId(in: "morning_checkins", oldId: legacyId, newId: newId)
                try updateSessionId(in: "checkin_submissions", oldId: legacyId, newId: newId)
                try updateSessionId(in: "pre_sleep_logs", oldId: legacyId, newId: newId)
                try updateSessionId(in: "medication_events", oldId: legacyId, newId: newId)
                try updateSessionId(in: "symptom_events", oldId: legacyId, newId: newId)
            }

            storageLog.info("EventStorage: Migrated \(legacyIds.count) legacy session IDs to UUIDs")
        }
    }

    private func fetchLegacySessionIds() throws -> [String] {
        let sql = """
        SELECT DISTINCT session_id FROM dose_events WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM sleep_events WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM sleep_sessions WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM current_session WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM morning_checkins WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM checkin_submissions WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM pre_sleep_logs WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM medication_events WHERE session_id IS NOT NULL
        UNION SELECT DISTINCT session_id FROM symptom_events WHERE session_id IS NOT NULL
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(stmt) }

        var results: [String] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            guard let valuePtr = sqlite3_column_text(stmt, 0) else { throw schemaFailure() }
            let value = String(cString: valuePtr)
            if isLegacySessionKey(value) {
                results.append(value)
            }
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw schemaFailure() }
        return results
    }

    private func isLegacySessionKey(_ value: String) -> Bool {
        guard value.count == 10 else { return false }
        let chars = Array(value)
        guard chars[4] == "-", chars[7] == "-" else { return false }
        let digitIndices = [0, 1, 2, 3, 5, 6, 8, 9]
        return digitIndices.allSatisfy { chars[$0].isNumber }
    }

    /// Produce a deterministic UUID for legacy session keys to keep migrations stable.
    private func deterministicSessionUUID(for legacyId: String) -> String {
        let digest = SHA256.hash(data: Data(legacyId.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // Version 5-style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC4122 variant

        let hex = bytes.map { String(format: "%02x", $0) }
        return "\(hex[0])\(hex[1])\(hex[2])\(hex[3])-\(hex[4])\(hex[5])-\(hex[6])\(hex[7])-\(hex[8])\(hex[9])-\(hex[10])\(hex[11])\(hex[12])\(hex[13])\(hex[14])\(hex[15])"
    }

    private func updateSessionId(in table: String, oldId: String, newId: String) throws {
        let sql = "UPDATE \(table) SET session_id = ? WHERE session_id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(stmt) }

        guard sqlite3_bind_text(stmt, 1, newId, -1, SQLITE_TRANSIENT) == SQLITE_OK,
              sqlite3_bind_text(stmt, 2, oldId, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw schemaFailure() }
    }

    // MARK: - Deduplication (DOSETAP-125: Lossless exact-content deduplication only)

    private func deduplicateLegacyEntriesIfNeeded() throws {
        try runSchemaMigration(id: "event_deduplication_v1") {
            // Only remove strictly identical duplicate rows matching every semantic column
            // (full timestamp, session_date, metadata/notes/color_hex). Never collapse distinct
            // records that merely share a truncated timestamp prefix.
            let statements = [
                """
                DELETE FROM dose_events
                WHERE rowid NOT IN (
                    SELECT MIN(rowid)
                    FROM dose_events
                    GROUP BY
                        event_type,
                        COALESCE(session_id, ''),
                        session_date,
                        timestamp,
                        COALESCE(metadata, '')
                )
                """,
                """
                DELETE FROM sleep_events
                WHERE rowid NOT IN (
                    SELECT MIN(rowid)
                    FROM sleep_events
                    GROUP BY
                        event_type,
                        COALESCE(session_id, ''),
                        session_date,
                        timestamp,
                        COALESCE(color_hex, ''),
                        COALESCE(notes, '')
                )
                """
            ]

            for sql in statements {
                try executeSchemaMigration(sql)
            }

            storageLog.info("EventStorage: Deduplicated exact duplicate legacy dose/sleep events")
        }
    }

    // MARK: - Migration Ledger

    private struct SchemaMigrationFailure: Error {
        let sqliteCode: Int32
    }

    private func schemaFailure() -> SchemaMigrationFailure {
        let code = db.map(sqlite3_extended_errcode) ?? SQLITE_CANTOPEN
        return SchemaMigrationFailure(sqliteCode: code == SQLITE_OK ? SQLITE_ERROR : code)
    }

    private func executeSchemaMigration(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw schemaFailure() }
    }

    private func runSchemaMigration(id: String, _ operation: () throws -> Void) throws {
        if try hasAppliedSchemaMigration(id) { return }
        // The enclosing initialization transaction owns all operations and markers.
        guard let db, sqlite3_get_autocommit(db) == 0 else { throw schemaFailure() }
        try operation()
        try markSchemaMigrationApplied(id)
    }

    private func hasAppliedSchemaMigration(_ id: String) throws -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM schema_migrations WHERE id = ? LIMIT 1", -1, &stmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
        let status = sqlite3_step(stmt)
        guard status == SQLITE_ROW || status == SQLITE_DONE else { throw schemaFailure() }
        return status == SQLITE_ROW
    }

    private func markSchemaMigrationApplied(_ id: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO schema_migrations (id, applied_at) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT) == SQLITE_OK,
              sqlite3_bind_text(stmt, 2, isoFormatter.string(from: nowProvider()), -1, SQLITE_TRANSIENT) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw schemaFailure() }
    }

    private func checkedSchemaUserVersion() throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw schemaFailure() }
        let version = Int(sqlite3_column_int(stmt, 0))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw schemaFailure() }
        return version
    }

    // MARK: - Session ID Backfill Migration
    
    /// Backfill legacy sleep/dose identities. Independent medication session IDs remain NULL.
    /// This is idempotent - safe to run multiple times.
    /// Fixes the "I logged it and it vanished" bug class by ensuring all rows have session_id.
    public func backfillNullSessionIds() throws {
        try backfillPreSleepLogSessionIds()
        try backfillDoseEventSessionIds()
        try backfillSleepEventSessionIds()
        try backfillCurrentSessionIdIfNeeded()
    }
    
    /// Backfill pre_sleep_logs.session_id from created_at_utc
    private func backfillPreSleepLogSessionIds() throws {
        let selectSQL = "SELECT id, created_at_utc, local_offset_minutes FROM pre_sleep_logs WHERE session_id IS NULL"
        var selectStmt: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(selectStmt) }
        
        var rowsToUpdate: [(id: String, sessionKey: String)] = []
        
        var status = sqlite3_step(selectStmt)
        while status == SQLITE_ROW {
            defer { status = sqlite3_step(selectStmt) }
            guard let idPtr = sqlite3_column_text(selectStmt, 0),
                  let timestampPtr = sqlite3_column_text(selectStmt, 1) else { throw schemaFailure() }
            
            let id = String(cString: idPtr)
            let timestampStr = String(cString: timestampPtr)
            let offsetMinutes = Int(sqlite3_column_int(selectStmt, 2))
            
            // Parse ISO8601 timestamp and compute session key
            guard let date = parseISO8601(timestampStr),
                  let tz = TimeZone(secondsFromGMT: offsetMinutes * 60) else { throw schemaFailure() }
            do {
                // Use the local timezone that was stored with the record
                let key = sessionKey(for: date, timeZone: tz, rolloverHour: 18)
                rowsToUpdate.append((id: id, sessionKey: key))
            }
        }
        
        // Update rows
        guard status == SQLITE_DONE else { throw schemaFailure() }

        let updateSQL = "UPDATE pre_sleep_logs SET session_id = ? WHERE id = ?"
        var updateStmt: OpaquePointer?
        
        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(updateStmt) }
        
        for row in rowsToUpdate {
            guard sqlite3_reset(updateStmt) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_bind_text(updateStmt, 1, row.sessionKey, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_bind_text(updateStmt, 2, row.id, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_step(updateStmt) == SQLITE_DONE else { throw schemaFailure() }
        }
        
        if !rowsToUpdate.isEmpty {
            storageLog.debug("EventStorage: Backfilled \(rowsToUpdate.count) pre_sleep_logs with session_id")
        }
    }
    
    /// Backfill dose_events.session_id from session_date
    private func backfillDoseEventSessionIds() throws {
        let selectSQL = "SELECT id, session_date FROM dose_events WHERE session_id IS NULL"
        var selectStmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(selectStmt) }

        var rowsToUpdate: [(id: String, sessionId: String)] = []

        var status = sqlite3_step(selectStmt)
        while status == SQLITE_ROW {
            defer { status = sqlite3_step(selectStmt) }
            guard let idPtr = sqlite3_column_text(selectStmt, 0),
                  let sessionPtr = sqlite3_column_text(selectStmt, 1) else { throw schemaFailure() }
            let id = String(cString: idPtr)
            let sessionId = String(cString: sessionPtr)
            rowsToUpdate.append((id, sessionId))
        }

        guard status == SQLITE_DONE else { throw schemaFailure() }

        let updateSQL = "UPDATE dose_events SET session_id = ? WHERE id = ?"
        var updateStmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(updateStmt) }

        for row in rowsToUpdate {
            guard sqlite3_reset(updateStmt) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_bind_text(updateStmt, 1, row.sessionId, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_bind_text(updateStmt, 2, row.id, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_step(updateStmt) == SQLITE_DONE else { throw schemaFailure() }
        }

        if !rowsToUpdate.isEmpty {
            storageLog.debug("EventStorage: Backfilled \(rowsToUpdate.count) dose_events with session_id")
        }
    }

    /// Backfill sleep_events.session_id from session_date
    private func backfillSleepEventSessionIds() throws {
        let selectSQL = "SELECT id, session_date FROM sleep_events WHERE session_id IS NULL"
        var selectStmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(selectStmt) }

        var rowsToUpdate: [(id: String, sessionId: String)] = []

        var status = sqlite3_step(selectStmt)
        while status == SQLITE_ROW {
            defer { status = sqlite3_step(selectStmt) }
            guard let idPtr = sqlite3_column_text(selectStmt, 0),
                  let sessionPtr = sqlite3_column_text(selectStmt, 1) else { throw schemaFailure() }
            let id = String(cString: idPtr)
            let sessionId = String(cString: sessionPtr)
            rowsToUpdate.append((id, sessionId))
        }

        guard status == SQLITE_DONE else { throw schemaFailure() }

        let updateSQL = "UPDATE sleep_events SET session_id = ? WHERE id = ?"
        var updateStmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else { throw schemaFailure() }
        defer { sqlite3_finalize(updateStmt) }

        for row in rowsToUpdate {
            guard sqlite3_reset(updateStmt) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_bind_text(updateStmt, 1, row.sessionId, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_bind_text(updateStmt, 2, row.id, -1, SQLITE_TRANSIENT) == SQLITE_OK else { throw schemaFailure() }
            guard sqlite3_step(updateStmt) == SQLITE_DONE else { throw schemaFailure() }
        }

        if !rowsToUpdate.isEmpty {
            storageLog.debug("EventStorage: Backfilled \(rowsToUpdate.count) sleep_events with session_id")
        }
    }

    /// Ensure current_session has a session_id when legacy data exists.
    private func backfillCurrentSessionIdIfNeeded() throws {
        try executeSchemaMigration("UPDATE current_session SET session_id = session_date WHERE id = 1 AND session_id IS NULL")
    }

    /// Parse ISO8601 date string
    private func parseISO8601(_ string: String) -> Date? {
        AppFormatters.parseISO8601Flexible(string)
    }
    
    // MARK: - Diagnostic: Count NULL session_id rows
    
    /// Returns count of rows with NULL session_id (for support bundle / diagnostics)
    public func countNullSessionIdRows() -> (preSleepLogs: Int, medicationEvents: Int) {
        var preSleepCount = 0
        var medicationCount = 0
        
        let sql1 = "SELECT COUNT(*) FROM pre_sleep_logs WHERE session_id IS NULL"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql1, -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                preSleepCount = Int(sqlite3_column_int(stmt, 0))
            }
        }
        sqlite3_finalize(stmt)
        
        let sql2 = "SELECT COUNT(*) FROM medication_events WHERE session_id IS NULL"
        if sqlite3_prepare_v2(db, sql2, -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                medicationCount = Int(sqlite3_column_int(stmt, 0))
            }
        }
        sqlite3_finalize(stmt)
        
        return (preSleepCount, medicationCount)
    }

    /// Override the clock for testing or coordinated time updates.
    public func setNowProvider(_ provider: @escaping () -> Date) {
        nowProvider = provider
    }

    /// Override timezone provider for deterministic behavior.
    public func setTimeZoneProvider(_ provider: @escaping () -> TimeZone) {
        timeZoneProvider = provider
    }
    
}
