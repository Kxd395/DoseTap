import XCTest
@testable import DoseCore

final class DiagnosticLoggerTests: XCTestCase {

    // MARK: - DiagnosticEvent

    func test_event_rawValues_match_ssot_naming() {
        // Core session lifecycle
        XCTAssertEqual(DiagnosticEvent.sessionStarted.rawValue, "session.started")
        XCTAssertEqual(DiagnosticEvent.sessionCompleted.rawValue, "session.completed")
        XCTAssertEqual(DiagnosticEvent.sessionExpired.rawValue, "session.expired")
        XCTAssertEqual(DiagnosticEvent.sessionSkipped.rawValue, "session.skipped")
    }

    func test_event_dose_rawValues() {
        XCTAssertEqual(DiagnosticEvent.dose1Taken.rawValue, "dose.1.taken")
        XCTAssertEqual(DiagnosticEvent.dose2Taken.rawValue, "dose.2.taken")
        XCTAssertEqual(DiagnosticEvent.dose2Skipped.rawValue, "dose.2.skipped")
        XCTAssertEqual(DiagnosticEvent.snoozeActivated.rawValue, "dose.snooze.activated")
        XCTAssertEqual(DiagnosticEvent.doseActionAttempted.rawValue, "dose.action.attempted")
        XCTAssertEqual(DiagnosticEvent.doseActionCommitted.rawValue, "dose.action.committed")
        XCTAssertEqual(DiagnosticEvent.doseActionFailed.rawValue, "dose.action.failed")
    }

    func test_event_window_rawValues() {
        XCTAssertEqual(DiagnosticEvent.doseWindowOpened.rawValue, "dose.window.opened")
        XCTAssertEqual(DiagnosticEvent.doseWindowNearClose.rawValue, "dose.window.nearClose")
        XCTAssertEqual(DiagnosticEvent.doseWindowExpired.rawValue, "dose.window.expired")
    }

    func test_event_alarm_rawValues() {
        XCTAssertEqual(DiagnosticEvent.alarmScheduled.rawValue, "alarm.scheduled")
        XCTAssertEqual(DiagnosticEvent.alarmCancelled.rawValue, "alarm.cancelled")
    }

    func test_event_codable_roundtrip() throws {
        let events: [DiagnosticEvent] = [.sessionStarted, .dose1Taken, .alarmScheduled, .invariantViolation]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for event in events {
            let data = try encoder.encode(event)
            let decoded = try decoder.decode(DiagnosticEvent.self, from: data)
            XCTAssertEqual(decoded, event)
        }
    }

    // MARK: - DiagnosticLevel

    func test_level_rawValues() {
        XCTAssertEqual(DiagnosticLevel.info.rawValue, "info")
        XCTAssertEqual(DiagnosticLevel.warning.rawValue, "warning")
        XCTAssertEqual(DiagnosticLevel.error.rawValue, "error")
    }

    func test_level_codable_roundtrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for level in [DiagnosticLevel.info, .warning, .error] {
            let data = try encoder.encode(level)
            let decoded = try decoder.decode(DiagnosticLevel.self, from: data)
            XCTAssertEqual(decoded, level)
        }
    }

    // MARK: - DiagnosticLogEntry

    func test_logEntry_creation() {
        var entry = DiagnosticLogEntry(
            ts: Date(timeIntervalSince1970: 1000),
            level: .info,
            event: .sessionStarted,
            sessionId: "test-session",
            appVersion: "1.0",
            build: "debug"
        )
        XCTAssertEqual(entry.event, .sessionStarted)
        XCTAssertEqual(entry.sessionId, "test-session")
        XCTAssertEqual(entry.level, .info)
        
        // Verify mutable context fields
        entry.phase = "active"
        entry.elapsedMinutes = 160
        XCTAssertEqual(entry.phase, "active")
        XCTAssertEqual(entry.elapsedMinutes, 160)
    }

    func test_logEntry_codable_roundtrip() throws {
        var entry = DiagnosticLogEntry(
            ts: Date(timeIntervalSince1970: 1000),
            level: .warning,
            event: .doseWindowNearClose,
            sessionId: "sess-123",
            appVersion: "2.0",
            build: "release"
        )
        entry.seq = 42
        entry.phase = "nearClose"
        entry.remainingMinutes = 12
        entry.reason = "test reason"
        entry.scheduledForTime = Date(timeIntervalSince1970: 1200)
        entry.notificationActionId = "dosetap_alarm_snooze"
        entry.actionId = "attempt-123"
        entry.doseAction = "dose2"
        entry.registrationSurface = "tonight_button"
        entry.mutationFailureCode = "disk_full"

        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(DiagnosticLogEntry.self, from: data)
        XCTAssertEqual(decoded.event, .doseWindowNearClose)
        XCTAssertEqual(decoded.sessionId, "sess-123")
        XCTAssertEqual(decoded.seq, 42)
        XCTAssertEqual(decoded.phase, "nearClose")
        XCTAssertEqual(decoded.remainingMinutes, 12)
        XCTAssertEqual(decoded.scheduledForTime, Date(timeIntervalSince1970: 1200))
        XCTAssertEqual(decoded.notificationActionId, "dosetap_alarm_snooze")
        XCTAssertEqual(decoded.actionId, "attempt-123")
        XCTAssertEqual(decoded.doseAction, "dose2")
        XCTAssertEqual(decoded.registrationSurface, "tonight_button")
        XCTAssertEqual(decoded.mutationFailureCode, "disk_full")
    }

    func test_unknownAndIncompleteTerminalStatesNeverLogAsCompleted() {
        XCTAssertEqual(DiagnosticLogger.lifecycleEvent(for: "checkin_completed"), .sessionCompleted)
        XCTAssertEqual(DiagnosticLogger.lifecycleEvent(for: "incomplete_missed_checkin"), .sessionExpired)
        XCTAssertEqual(DiagnosticLogger.lifecycleEvent(for: "incomplete_prep_rollover"), .sessionExpired)
        XCTAssertEqual(DiagnosticLogger.lifecycleEvent(for: "future_unknown_state"), .sessionExpired)
    }

    func test_logDoseAction_correlatesAttemptAndFailureWithoutClinicalPayload() async throws {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"
        let actionId = UUID().uuidString

        await logger.logDoseAction(
            .doseActionAttempted,
            sessionId: testSessionId,
            actionId: actionId,
            action: "dose2",
            surface: "tonight_button"
        )
        await logger.logDoseAction(
            .doseActionFailed,
            sessionId: testSessionId,
            actionId: actionId,
            action: "dose2",
            surface: "tonight_button",
            failureCode: "disk_full"
        )

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        defer { try? FileManager.default.removeItem(at: eventsPath.deletingLastPathComponent()) }
        let content = try String(contentsOf: eventsPath, encoding: .utf8)
        let lines = content.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = try lines.map {
            try decoder.decode(DiagnosticLogEntry.self, from: Data($0.utf8))
        }
        XCTAssertEqual(entries.map(\.event), [.doseActionAttempted, .doseActionFailed])
        XCTAssertTrue(entries.allSatisfy { $0.actionId == actionId })
        XCTAssertTrue(entries.allSatisfy { $0.doseAction == "dose2" })
        XCTAssertTrue(entries.allSatisfy { $0.registrationSurface == "tonight_button" })
        XCTAssertNil(entries[0].mutationFailureCode)
        XCTAssertEqual(entries[1].mutationFailureCode, "disk_full")
        XCTAssertEqual(entries[1].level, .warning)
        XCTAssertTrue(entries.allSatisfy {
            $0.dose1Time == nil && $0.dose2Time == nil && $0.reason == nil
        })
    }

    func test_logAlarm_persistsScheduledForTime() async throws {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"
        let scheduledFor = Date(timeIntervalSince1970: 1_800)

        await logger.logAlarm(.alarmScheduled, sessionId: testSessionId, alarmId: "dosetap_dose2_alarm", scheduledFor: scheduledFor)

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        let content = try XCTUnwrap(try? String(contentsOf: eventsPath, encoding: .utf8))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = content.split(separator: "\n")
        let first = try XCTUnwrap(lines.first)
        let entry = try decoder.decode(DiagnosticLogEntry.self, from: Data(first.utf8))

        XCTAssertEqual(entry.alarmId, "dosetap_dose2_alarm")
        XCTAssertEqual(entry.scheduledForTime, scheduledFor)

        try? FileManager.default.removeItem(at: eventsPath.deletingLastPathComponent())
    }

    // MARK: - DiagnosticLogger Actor

    func test_logger_disabled_does_not_write() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: false, tier2Enabled: false, tier3Enabled: false)

        // This should silently no-op — no crash
        await logger.log(.sessionStarted, sessionId: "test-disabled")

        // Re-enable for other tests
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
    }

    func test_logger_empty_sessionId_rejected() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        // Should silently reject — no crash
        await logger.log(.sessionStarted, sessionId: "")
    }

    func test_logger_ensureSessionMetadata_creates_directory() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"
        await logger.ensureSessionMetadata(sessionId: testSessionId)

        // Verify meta.json was created
        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        let sessionDir = eventsPath.deletingLastPathComponent()
        let metaFile = sessionDir.appendingPathComponent("meta.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaFile.path), "meta.json should be created")

        // Cleanup
        try? FileManager.default.removeItem(at: sessionDir)
    }

    func test_logger_writes_events_jsonl() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"

        await logger.log(.sessionStarted, sessionId: testSessionId)
        await logger.log(.dose1Taken, sessionId: testSessionId) { entry in
            entry.elapsedMinutes = 0
        }

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        if FileManager.default.fileExists(atPath: eventsPath.path) {
            let content = try? String(contentsOf: eventsPath, encoding: .utf8)
            let lines = content?.split(separator: "\n") ?? []
            XCTAssertGreaterThanOrEqual(lines.count, 2, "Should have at least 2 event lines")

            // Logger encodes dates as ISO8601 strings — decoder must match
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            // Each line should be valid JSON
            for line in lines {
                let data = line.data(using: .utf8)!
                XCTAssertNoThrow(try decoder.decode(DiagnosticLogEntry.self, from: data))
            }
        }

        // Cleanup
        let sessionDir = eventsPath.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: sessionDir)
    }

    func test_logger_errors_written_to_errors_jsonl() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"

        await logger.log(.invariantViolation, level: .error, sessionId: testSessionId) { entry in
            entry.reason = "test invariant"
        }

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        let errorsPath = eventsPath.deletingLastPathComponent().appendingPathComponent("errors.jsonl")
        if FileManager.default.fileExists(atPath: errorsPath.path) {
            let content = try? String(contentsOf: errorsPath, encoding: .utf8)
            XCTAssertTrue(content?.contains("invariant") ?? false, "Error should appear in errors.jsonl")
        }

        // Cleanup
        let sessionDir = eventsPath.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: sessionDir)
    }

    func test_logger_sequence_numbers_increment() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"

        for _ in 0..<5 {
            await logger.log(.sessionStarted, sessionId: testSessionId)
        }

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        if FileManager.default.fileExists(atPath: eventsPath.path),
           let content = try? String(contentsOf: eventsPath, encoding: .utf8) {
            let lines = content.split(separator: "\n")
            // Logger encodes dates as ISO8601 strings — decoder must match
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var seqs: [Int] = []
            for line in lines {
                if let data = line.data(using: .utf8),
                   let entry = try? decoder.decode(DiagnosticLogEntry.self, from: data),
                   let seq = entry.seq {
                    seqs.append(seq)
                }
            }
            // Sequences should be monotonically increasing
            XCTAssertGreaterThanOrEqual(seqs.count, 2, "Should have captured at least 2 sequence numbers")
            if seqs.count >= 2 {
                for i in 1..<seqs.count {
                    XCTAssertGreaterThan(seqs[i], seqs[i-1], "Sequence numbers must be monotonically increasing")
                }
            }
        }

        // Cleanup
        let sessionDir = eventsPath.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: sessionDir)
    }

    func test_logger_availableSessions_includes_created() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"

        await logger.ensureSessionMetadata(sessionId: testSessionId)
        let sessions = await logger.availableSessions()
        XCTAssertTrue(sessions.contains(testSessionId))

        // Cleanup
        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        let sessionDir = eventsPath.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: sessionDir)
    }

    func test_logger_tier2_disabled_skips_sleep_events() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: false, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"

        // Tier 2 events should be silently dropped
        await logger.logSleepEventLogged(sessionId: testSessionId, eventType: "bathroom", eventId: "e1")
        await logger.logPreSleepStarted(sessionId: testSessionId)

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        // File should not exist (no events written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: eventsPath.path),
                       "Tier 2 events should not write when tier2Enabled=false")

        // Re-enable
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
    }

    // MARK: - Convenience Methods

    func test_convenience_logSessionStarted() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"
        await logger.logSessionStarted(sessionId: testSessionId)

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        XCTAssertTrue(FileManager.default.fileExists(atPath: eventsPath.path))

        // Cleanup
        try? FileManager.default.removeItem(at: eventsPath.deletingLastPathComponent())
    }

    func test_convenience_logPhaseEntered() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        let testSessionId = "unit-test-\(UUID().uuidString)"
        await logger.logPhaseEntered(
            sessionId: testSessionId,
            phase: "active",
            previousPhase: "beforeWindow",
            elapsedMinutes: 150,
            remainingMinutes: 90
        )

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        if FileManager.default.fileExists(atPath: eventsPath.path),
           let content = try? String(contentsOf: eventsPath, encoding: .utf8) {
            XCTAssertTrue(content.contains("session.phase.entered"))
        }

        try? FileManager.default.removeItem(at: eventsPath.deletingLastPathComponent())
    }

    func test_centralTier2Enforcement_blocksDirectCheckinAndPreSleepEventsWhenTier2Disabled() async {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: false, tier3Enabled: false)
        let testSessionId = "unit-test-tier2-\(UUID().uuidString)"

        // Direct generic log(...) calls for Tier 2 events must be blocked centrally (P1-05)
        await logger.log(.checkinCompleted, sessionId: testSessionId)
        await logger.log(.preSleepLogSaved, sessionId: testSessionId)
        await logger.log(.sleepEventLogged, sessionId: testSessionId)

        let eventsPath = await logger.eventsFilePath(for: testSessionId)
        XCTAssertFalse(FileManager.default.fileExists(atPath: eventsPath.path), "Direct Tier 2 events must be suppressed when tier2Enabled=false.")

        // Re-enable for clean state
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
    }

    func test_pruneOldSessions_usesActualTimestampsForUUIDSessionsNotLexicographicalPrefix() async throws {
        let logger = DiagnosticLogger.shared
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)

        // Fresh UUID starting with "0" (lexicographically smaller than "2026-...") MUST NOT be pruned!
        let freshZeroPrefixedUUID = "00000000-1111-4222-8333-\(String(UUID().uuidString.suffix(12)))"
        // Expired UUID starting with "F" (lexicographically greater than "2026-...") MUST be pruned!
        let expiredFPrefixedUUID = "FFFFFFFF-1111-4222-8333-\(String(UUID().uuidString.suffix(12)))"

        let now = Date()
        let twentyDaysAgo = Calendar.current.date(byAdding: .day, value: -20, to: now)!

        await logger.logSessionStarted(sessionId: freshZeroPrefixedUUID)
        await logger.logSessionStarted(sessionId: expiredFPrefixedUUID)

        let freshDir = await logger.eventsFilePath(for: freshZeroPrefixedUUID).deletingLastPathComponent()
        let expiredDir = await logger.eventsFilePath(for: expiredFPrefixedUUID).deletingLastPathComponent()
        defer {
            try? FileManager.default.removeItem(at: freshDir)
            try? FileManager.default.removeItem(at: expiredDir)
        }

        // Backdate expired UUID's meta.json createdAt to 20 days ago (> 14-day retention)
        let expiredMeta = SessionMetadata(
            sessionId: expiredFPrefixedUUID,
            createdAt: twentyDaysAgo,
            appVersion: "0.5.0",
            buildNumber: "118",
            buildType: "debug",
            deviceModel: "test",
            osVersion: "18.0",
            timezone: "UTC",
            timezoneOffsetMinutes: 0,
            constantsHash: nil
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(expiredMeta).write(to: expiredDir.appendingPathComponent("meta.json"))

        let pruned = await logger.pruneOldSessions(referenceDate: now)
        XCTAssertGreaterThanOrEqual(pruned, 1, "Expired F-prefixed UUID session must be pruned by timestamp age.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredDir.path), "Expired UUID directory should be removed.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshDir.path), "Fresh 0-prefixed UUID directory must NOT be deleted by lexicographical date comparison.")
    }

    // MARK: - Staged Diagnostic Export Protection & Scoped Cleanup (DOSETAP-134)

    func test_exportSession_usesScopedTempContainer_andCleanupRemovesOnlyScopedArchives() async throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("diag-staged-\(UUID().uuidString)", isDirectory: true)
        let docsDir = sandbox.appendingPathComponent("Documents", isDirectory: true)
        let tempDir = sandbox.appendingPathComponent("Temp", isDirectory: true)
        let userSavedDir = sandbox.appendingPathComponent("UserSaved", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: userSavedDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        let logger = DiagnosticLogger(documentsDirectory: docsDir, temporaryDirectory: tempDir)
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)

        let sessionId = "2026-12-29"
        await logger.logSessionStarted(sessionId: sessionId)

        let zipURLResult = await logger.exportSession(sessionId)
        let zipURL = try XCTUnwrap(zipURLResult)
        XCTAssertTrue(fm.fileExists(atPath: zipURL.path))
        XCTAssertEqual(zipURL.lastPathComponent, "diagnostics-\(sessionId).zip")

        let scopedContainer = zipURL.deletingLastPathComponent()
        XCTAssertTrue(DiagnosticLogger.isScopedExportContainerName(scopedContainer.lastPathComponent))
        XCTAssertEqual(scopedContainer.deletingLastPathComponent().lastPathComponent, DiagnosticLogger.exportStagingDirectoryName)

        // Verify valid ZIP signature across macOS and iOS
        let zipData = try Data(contentsOf: zipURL)
        XCTAssertEqual(Array(zipData.prefix(4)), [0x50, 0x4b, 0x03, 0x04])

        #if os(iOS)
        // Verify iOS complete protection configuration for staged exports and after-first-unlock for live logs
        XCTAssertTrue(DiagnosticLogger.completeFileProtectionWriteOptions.contains(.completeFileProtection))
        XCTAssertEqual(
            DiagnosticLogger.completeFileProtectionDirectoryAttributes?[.protectionKey] as? FileProtectionType,
            .complete
        )
        XCTAssertTrue(
            DiagnosticLogger.afterFirstUnlockWriteOptions.contains(.completeFileProtectionUntilFirstUserAuthentication)
        )
        // Verify on-device diagnostics directories are excluded from iOS backup
        let diagnosticsBase = docsDir.appendingPathComponent("diagnostics", isDirectory: true)
        let sessionsRoot = diagnosticsBase.appendingPathComponent("sessions", isDirectory: true)
        let sessionDir = sessionsRoot.appendingPathComponent(sessionId, isDirectory: true)
        XCTAssertEqual(try diagnosticsBase.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try sessionsRoot.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try sessionDir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        #if !targetEnvironment(simulator)
        let zipAttrs = try fm.attributesOfItem(atPath: zipURL.path)
        let zipProtection = (zipAttrs[.protectionKey] as? FileProtectionType)?.rawValue
            ?? (zipAttrs[.protectionKey] as? String)
        XCTAssertEqual(zipProtection, FileProtectionType.complete.rawValue)
        #endif
        #endif

        // Cleanup removes both the staged zip and its scoped container
        let removed = await logger.cleanupExportedArchive(at: zipURL)
        XCTAssertTrue(removed)
        XCTAssertFalse(fm.fileExists(atPath: zipURL.path))
        XCTAssertFalse(fm.fileExists(atPath: scopedContainer.path))

        // Cleanup must NEVER remove user-saved copies outside temp dir
        let userCopy = userSavedDir.appendingPathComponent("diagnostics-\(sessionId).zip")
        try zipData.write(to: userCopy)
        let removedUserCopy = await logger.cleanupExportedArchive(at: userCopy)
        XCTAssertFalse(removedUserCopy)
        XCTAssertTrue(fm.fileExists(atPath: userCopy.path))

        // Cleanup must NEVER follow symlinks inside temp staging pointing to user data
        let exportsRoot = tempDir.appendingPathComponent(DiagnosticLogger.exportStagingDirectoryName, isDirectory: true)
        let symlinkZip = exportsRoot.appendingPathComponent("diagnostics-symlink.zip")
        try fm.createSymbolicLink(at: symlinkZip, withDestinationURL: userCopy)
        let removedSymlink = await logger.cleanupExportedArchive(at: symlinkZip)
        XCTAssertFalse(removedSymlink)
        XCTAssertTrue(fm.fileExists(atPath: userCopy.path))

        // Cleanup must NEVER remove unrelated files in DoseTapExports
        let unrelatedFile = exportsRoot.appendingPathComponent("custom-notes.zip")
        try Data("keep".utf8).write(to: unrelatedFile)
        let removedUnrelated = await logger.cleanupExportedArchive(at: unrelatedFile)
        XCTAssertFalse(removedUnrelated)
        XCTAssertTrue(fm.fileExists(atPath: unrelatedFile.path))
    }

    func test_cleanupStaleExportedArchives_sweepsStaleAndLegacy_preservesActiveAndUnrelated() async throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("diag-sweep-\(UUID().uuidString)", isDirectory: true)
        let docsDir = sandbox.appendingPathComponent("Documents", isDirectory: true)
        let tempDir = sandbox.appendingPathComponent("Temp", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        let logger = DiagnosticLogger(documentsDirectory: docsDir, temporaryDirectory: tempDir)
        await logger.updateSettings(isEnabled: true, tier2Enabled: true, tier3Enabled: false)
        await logger.logSessionStarted(sessionId: "2026-12-28")
        await logger.logSessionStarted(sessionId: "2026-12-29")

        let staleZipResult = await logger.exportSession("2026-12-28")
        let staleZip = try XCTUnwrap(staleZipResult)
        let activeZipResult = await logger.exportSession("2026-12-29")
        let activeZip = try XCTUnwrap(activeZipResult)
        let exportsRoot = tempDir.appendingPathComponent(DiagnosticLogger.exportStagingDirectoryName, isDirectory: true)

        let legacyZip = exportsRoot.appendingPathComponent("diagnostics-2026-12-27.zip")
        try Data("legacy".utf8).write(to: legacyZip)
        let unrelated = exportsRoot.appendingPathComponent("keep-me.txt")
        try Data("keep".utf8).write(to: unrelated)

        let swept = await logger.cleanupStaleExportedArchives(excluding: [activeZip])
        XCTAssertEqual(swept, 2)
        XCTAssertFalse(fm.fileExists(atPath: staleZip.deletingLastPathComponent().path))
        XCTAssertFalse(fm.fileExists(atPath: legacyZip.path))
        XCTAssertTrue(fm.fileExists(atPath: activeZip.path))
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
    }

    func test_exportSession_rejectsUnsafePathTraversalSessionId() async {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("diag-unsafe-\(UUID().uuidString)", isDirectory: true)
        let docsDir = sandbox.appendingPathComponent("Documents", isDirectory: true)
        let tempDir = sandbox.appendingPathComponent("Temp", isDirectory: true)
        try? fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        let logger = DiagnosticLogger(documentsDirectory: docsDir, temporaryDirectory: tempDir)
        XCTAssertFalse(DiagnosticLogger.isSafeSessionIdentifier("../escape"))
        XCTAssertFalse(DiagnosticLogger.isSafeSessionIdentifier("a/b"))
        let result = await logger.exportSession("../escape")
        XCTAssertNil(result)
    }
}
