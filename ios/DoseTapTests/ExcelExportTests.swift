import XCTest
import SQLite3
import DoseCore
@testable import DoseTap

@MainActor
final class ExcelExportTests: XCTestCase {
    func testWorkbookUsesFinalizedBundleWithoutChangingSourceOrRecords() throws {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage)
        XCTAssertEqual(sqlite3_exec(storage.db, """
        INSERT INTO dose_events(id,session_id,event_type,timestamp,session_date,metadata)
        VALUES('excel-dose','excel-session','dose1','2030-04-05T23:00:00Z','2030-04-05','{"amount_mg":4500,"dose2_reminder_enabled":false}'),
        ('excel-dose2','excel-session','dose2','2030-04-06T01:50:00Z','2030-04-05','{"recorded_at_utc":"2030-04-06T07:00:00Z","entry_mode":"retrospective","reason":"forgot_to_tap"}');
        INSERT INTO sleep_events(id,session_id,event_type,timestamp,session_date,notes)
        VALUES('excel-event','excel-session','future_quick_log','2030-04-06T01:00:00Z','2030-04-05','=1+1');
        """, nil, nil, nil), SQLITE_OK)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("excel-test-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try StudioBundleExporter().writeStudioExportBundleForTesting(using: repo, to: folder, sessionDates: ["2030-04-05"])
        let input = folder.appendingPathComponent("insights_bundle.json")
        let original = try Data(contentsOf: input)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        XCTAssertEqual(root["schemaVersion"] as? Int, 5)
        let csv = try ReportCSV.rows(String(contentsOf: folder.appendingPathComponent("sessions.csv"), encoding: .utf8))
        XCTAssertEqual(csv.count, 2)
        XCTAssertEqual(csv[1][2], "")
        XCTAssertEqual(csv[1][9], "2030-04-05")
        XCTAssertEqual(csv[1][10], "excel-session")
        XCTAssertEqual(csv[1][11], "10200.0")
        XCTAssertEqual(csv[1][12], "available")
        let before = try storage.eventExportRecords(sessionDate: "2030-04-05")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let beforeData = try encoder.encode(before)
        let destination = folder.appendingPathComponent("review.xlsx")
        try ExcelWorkbookFileExporter.write(from: folder, to: destination)
        let data = try Data(contentsOf: destination)
        XCTAssertEqual(Array(data.prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        XCTAssertEqual(try Data(contentsOf: input), original)
        XCTAssertEqual(try encoder.encode(storage.eventExportRecords(sessionDate: "2030-04-05")), beforeData)
        let sheets = try StudioWorkbookProjection.sheets(bundleData: original,
            inventoryCSV: String(contentsOf: folder.appendingPathComponent("inventory.csv"), encoding: .utf8))
        XCTAssertEqual(sheets.count, 20)
        let summary = try XCTUnwrap(sheets.first { $0.name == "Dose Summary" })
        XCTAssertEqual(summary.rows.count, 1)
        XCTAssertEqual(summary.rows[0][try XCTUnwrap(summary.columns.firstIndex(of: "Dose interval"))], .durationMinutes(170))
        XCTAssertEqual(summary.rows[0][try XCTUnwrap(summary.columns.firstIndex(of: "Dose 1 amount"))], .number(4500))
        XCTAssertEqual(summary.rows[0][try XCTUnwrap(summary.columns.firstIndex(of: "Dose 2 reminder"))], .text("No alarm"))
        let log = try XCTUnwrap(sheets.first { $0.name == "Medication Log" })
        XCTAssertEqual(log.rows.count, 2)
        XCTAssertEqual(log.rows[1][try XCTUnwrap(log.columns.firstIndex(of: "Recording delay"))], .durationMinutes(310))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "org.openxmlformats.spreadsheetml.sheet")
        attachment.name = "DoseTap-synthetic-review.xlsx"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testIndependentLedgerExportsWithoutNightsThroughBothWriters() throws {
        let repository = SessionRepository(storage: EventStorage.inMemory())
        let now = Date(timeIntervalSince1970: 1_600_000_000)
        let part = try MedicationPresetComponent(id: UUID(), form: .capsule,
            strengthMilligrams: Decimal(string: "1.12345678901234567890123456789")!, unitCount: 1)
        let preset = try MedicationPresetRevision(presetID: UUID(), revisionID: UUID(), supersedesRevisionID: nil,
            labelName: "Synthetic XR", ingredient: "Synthetic ingredient", releaseProfile: .extendedRelease,
            components: [part], instructions: "Synthetic label", schedule: .scheduled,
            effectiveFrom: now, effectiveUntil: nil, recordedAt: now)
        try repository.saveMedicationPresetRevision(preset)
        for known in [false, true] {
            let actual = try ConfirmedMedicationAdministration(id: UUID(), preset: preset, actualComponents: [part],
                occurredAt: known ? now : nil, precision: known ? .approximate : .unknown,
                timeZoneIdentifier: known ? "America/New_York" : nil, utcOffsetSeconds: known ? -14400 : nil,
                confirmedAt: now, recordedAt: now.addingTimeInterval(known ? 60 : 0))
            try repository.saveConfirmedMedicationAdministration(actual)
        }
        let before = try repository.medicationPresetExportSnapshot()
        XCTAssertTrue(try repository.sessionDatesForExport().isEmpty)
        for local in [false, true] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("independent-export-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            if local { try StudioBundleExporter().writeLocalStudioExportBundle(using: repository, to: folder) }
            else { try StudioBundleExporter().writeStudioExportBundleForTesting(using: repository, to: folder, sessionDates: []) }
            let data = try Data(contentsOf: folder.appendingPathComponent("insights_bundle.json"))
            struct Envelope: Decodable { let medicationPresetLedger: MedicationPresetExportSnapshot }
            XCTAssertEqual(try JSONDecoder().decode(Envelope.self, from: data).medicationPresetLedger, before)
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual((root["dateGroups"] as? [Any])?.count, 0)
            let destination = folder.appendingPathComponent("independent.xlsx")
            try ExcelWorkbookFileExporter.write(from: folder, to: destination)
            let attachment = XCTAttachment(data: try Data(contentsOf: destination), uniformTypeIdentifier: "org.openxmlformats.spreadsheetml.sheet")
            attachment.name = "DoseTap-synthetic-independent-medications.xlsx"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertEqual(try repository.medicationPresetExportSnapshot(), before)
    }

    func testQuickLogAndPresetAreVisibleInHistoryAndBothExportFormats() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let repo = SessionRepository(storage: EventStorage.inMemory(), clock: { now })
        _ = try repo.logMedicationEntry(entryID: "review-quick", medicationId: "adderall_ir", doseMg: 10, takenAt: now)
        let component = try MedicationPresetComponent(id: UUID(), form: .capsule, strengthMilligrams: 20, unitCount: 1)
        let preset = try MedicationPresetRevision(presetID: UUID(), revisionID: UUID(), supersedesRevisionID: nil,
            labelName: "Synthetic XR", ingredient: "Synthetic", releaseProfile: .extendedRelease, components: [component],
            instructions: "Test", schedule: .scheduled, effectiveFrom: now, effectiveUntil: nil, recordedAt: now)
        try repo.saveMedicationPresetRevision(preset)
        let actual = try ConfirmedMedicationAdministration(id: UUID(), preset: preset, actualComponents: [component],
            occurredAt: nil, precision: .unknown, timeZoneIdentifier: nil, utcOffsetSeconds: nil, confirmedAt: now, recordedAt: now)
        try repo.saveConfirmedMedicationAdministration(actual)
        let rows = try repo.medicationHistory()
        XCTAssertEqual(Set(rows.map(\.id)), ["quick:review-quick", "preset:" + actual.id.uuidString])
        XCTAssertNil(repo.dose1Time)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try StudioBundleExporter().writeLocalStudioExportBundle(using: repo, to: folder)
        let bundle = try Data(contentsOf: folder.appendingPathComponent("insights_bundle.json"))
        let sheets = try StudioWorkbookProjection.sheets(bundleData: bundle,
            inventoryCSV: String(contentsOf: folder.appendingPathComponent("inventory.csv"), encoding: .utf8))
        let quick = try XCTUnwrap(sheets.first { $0.name == "Medication Log" })
        XCTAssertTrue(quick.rows.flatMap { $0 }.contains(.text("review-quick")))
        let confirmed = try XCTUnwrap(sheets.first { $0.name == "Confirmed Medications" })
        XCTAssertEqual(confirmed.rows.count, 1)
        XCTAssertTrue(confirmed.rows[0].contains(.text(actual.id.uuidString)))
        XCTAssertTrue(confirmed.rows[0].contains(.text("unknown")))
        let archive = try StudioBundleExporter().writeScheduledArchive(using: repo, to: folder)
        let attachment = XCTAttachment(data: try Data(contentsOf: archive), uniformTypeIdentifier: "public.zip-archive")
        attachment.name = "Medication-history-both-sources.zip"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertEqual(Set(try repo.medicationHistory().map(\.id)), Set(rows.map(\.id)))
    }

    func testInvalidInputCannotPublishWorkbook() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("excel-invalid-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("not json".utf8).write(to: folder.appendingPathComponent("insights_bundle.json"))
        try Data("id\n".utf8).write(to: folder.appendingPathComponent("inventory.csv"))
        let destination = folder.appendingPathComponent("review.xlsx")
        XCTAssertThrowsError(try ExcelWorkbookFileExporter.write(from: folder, to: destination))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testSupplyExportsThroughManualAndScheduledWritersWithoutChangingRecords() throws {
        let repo = SessionRepository(storage: EventStorage.inMemory())
        let time = Date(timeIntervalSince1970: 1_700_000_000.125), receipt = UUID(), opening = UUID()
        var value = SupplyBackup()
        try value.receiveBottles(id: receipt, count: 3, receivedAt: time, recordedAt: time, now: time)
        try value.startBottle(id: opening, receiptID: receipt, openedAt: time, recordedAt: time, now: time)
        try value.voidBottleStart(id: opening, at: time.addingTimeInterval(1), now: time.addingTimeInterval(1))
        try repo.saveSupply(value)
        for local in [false, true] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("supply-export-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let exporter = StudioBundleExporter()
            if local { try exporter.writeLocalStudioExportBundle(using: repo, to: folder) }
            else { try exporter.writeStudioExportBundleForTesting(using: repo, to: folder, sessionDates: []) }
            let bundle = try Data(contentsOf: folder.appendingPathComponent("insights_bundle.json"))
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: bundle) as? [String: Any])
            XCTAssertEqual(root["supplyStateEncoding"] as? String, "json-date-seconds-since-2001-v1")
            let source = try XCTUnwrap(root["supplyStateJSON"] as? String)
            XCTAssertEqual(try JSONDecoder().decode(SupplyBackup.self, from: Data(source.utf8)), value)
            let sheets = try StudioWorkbookProjection.sheets(bundleData: bundle,
                inventoryCSV: String(contentsOf: folder.appendingPathComponent("inventory.csv"), encoding: .utf8))
            XCTAssertEqual(try XCTUnwrap(sheets.first { $0.name == "Bottle & Supply" }).rows.count, 2)
            XCTAssertTrue(try XCTUnwrap(sheets.first { $0.name == "Inventory" }).rows.isEmpty)
            let archive = try exporter.archiveExportDirectory(folder)
            defer { try? FileManager.default.removeItem(at: archive) }
            try attach(Data(contentsOf: archive), name: "supply-\(local ? "scheduled" : "manual").zip", type: "public.zip-archive")
            let workbook = folder.appendingPathComponent("supply.xlsx")
            try ExcelWorkbookFileExporter.write(from: folder, to: workbook)
            try attach(Data(contentsOf: workbook), name: "supply-\(local ? "scheduled" : "manual").xlsx", type: "org.openxmlformats-officedocument.spreadsheetml.sheet")
            XCTAssertEqual(try repo.loadSupply(), value)
            XCTAssertTrue(try repo.sessionDatesForExport().isEmpty)
        }
    }

    func testCorruptSupplyCannotPublishIncompleteExport() throws {
        let storage = EventStorage.inMemory(), folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(sqlite3_exec(storage.db, "INSERT INTO supply_state(id,payload) VALUES(1,'{}')", nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try StudioBundleExporter().writeLocalStudioExportBundle(using: SessionRepository(storage: storage), to: folder)) { error in
            XCTAssertTrue(StudioExportFailureMessage.make(error, step: "Export").contains("Reading bottle and supply records failed"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("insights_bundle.json").path))
    }

    func testInterruptedReportAndBackupCleanupOnlyAtLaunchOrReset() throws {
        let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let report = temp.appendingPathComponent("PhysicianReview-" + UUID().uuidString, isDirectory: true)
        let backup = temp.appendingPathComponent("DoseTap-backup-2026-12-22T12-01-09Z.dosetapbackup")
        let unrelated = temp.appendingPathComponent("DoseTap-backup-keep.dosetapbackup")
        let wrongType = temp.appendingPathComponent("PhysicianReview-" + UUID().uuidString)
        let link = temp.appendingPathComponent("DoseTap-backup-2026-12-23T12-01-09Z.dosetapbackup")
        try fm.createDirectory(at: report, withIntermediateDirectories: false)
        for url in [backup, unrelated, wrongType, report.appendingPathComponent("DoseTap-physician-review.pdf")] {
            try Data("fictional".utf8).write(to: url)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: unrelated)
        XCTAssertEqual(SettingsStagedExportStorage.cleanupStaleStagedExports(in: temp), 0)
        XCTAssertEqual(SettingsStagedExportStorage.cleanupStaleStagedExports(
            in: temp, excluding: [backup], includeInterruptedShares: true), 1)
        XCTAssertFalse(fm.fileExists(atPath: report.path))
        XCTAssertTrue(fm.fileExists(atPath: backup.path))
        XCTAssertEqual(SettingsStagedExportStorage.cleanupStaleStagedExports(
            in: temp, includeInterruptedShares: true), 1)
        XCTAssertFalse(fm.fileExists(atPath: backup.path))
        for url in [unrelated, wrongType, link] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
    }

    func testInterruptedSQLiteStagesAreRemovedOnlyWithinTemporaryRoot() throws {
        let fm = FileManager.default
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let temp = root.appendingPathComponent("staging", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let prefix = "dosetap-backup-stage-"
        let name = prefix + UUID().uuidString + ".sqlite"
        let orphans = ["", "-wal", "-shm", "-journal"].map { temp.appendingPathComponent(name + $0) }
            + [temp.appendingPathComponent(prefix + UUID().uuidString.lowercased() + ".sqlite-wal")]
        let folder = temp.appendingPathComponent(prefix + UUID().uuidString + ".sqlite", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let kept = [
            root.appendingPathComponent(name), folder.appendingPathComponent(name),
            temp.appendingPathComponent(prefix + String(repeating: "-", count: 36) + ".sqlite"),
            temp.appendingPathComponent(name + "-journal.bak"), temp.appendingPathComponent(name + "-wal\n"),
            temp.appendingPathComponent("dosetap_events.sqlite-wal"), temp.appendingPathComponent("live.pre-restore.bak")
        ]
        for url in orphans + kept { try Data("synthetic".utf8).write(to: url) }
        let link = temp.appendingPathComponent(prefix + UUID().uuidString + ".sqlite-shm")
        try fm.createSymbolicLink(at: link, withDestinationURL: kept[0])
        let linkedRoot = root.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: temp)
        XCTAssertEqual(SettingsStagedExportStorage.cleanupStaleStagedExports(in: temp), 0)
        let files = RestoreFiles(root.appendingPathComponent("live.sqlite").path)
        XCTAssertThrowsError(try files.withBackupStage(in: linkedRoot) { _ in XCTFail("Followed linked root") })
        XCTAssertEqual(SettingsStagedExportStorage.cleanupStaleStagedExports(
            in: linkedRoot, includeInterruptedShares: true), 0)
        XCTAssertEqual(SettingsStagedExportStorage.cleanupStaleStagedExports(
            in: temp, includeInterruptedShares: true), orphans.count)
        for url in orphans { XCTAssertFalse(fm.fileExists(atPath: url.path)) }
        for url in kept + [link] { XCTAssertEqual(try Data(contentsOf: url), Data("synthetic".utf8)) }
    }

    func testBackupStageSweepsPriorOrphansAndRemovesSidecarsOnSuccessAndFailure() throws {
        let fm = FileManager.default
        let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let share = temp.appendingPathComponent("DoseTap-backup-2026-12-22T12-01-09Z.dosetapbackup")
        let orphan = temp.appendingPathComponent("dosetap-backup-stage-\(UUID().uuidString).sqlite-journal")
        for file in [share, orphan] { try Data("synthetic".utf8).write(to: file) }
        let files = RestoreFiles(temp.appendingPathComponent("live.sqlite").path)
        for fail in [false, true] {
            do {
                try files.withBackupStage(in: temp) { stage in
                    XCTAssertFalse(fm.fileExists(atPath: orphan.path))
                    XCTAssertTrue(try files.exists(stage))
                    for sidecar in files.sidecars(stage) { try Data("synthetic".utf8).write(to: sidecar) }
                    if fail { throw EncryptedBackupError.cryptoFailure }
                }
                XCTAssertFalse(fail)
            } catch EncryptedBackupError.cryptoFailure { XCTAssertTrue(fail) }
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: temp.path), [share.lastPathComponent])
        }
    }

    func testStagedExportProtectionAndScopedCleanupPreserveUserFiles() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("staged-export-test-\(UUID().uuidString)", isDirectory: true)
        let tempDir = sandbox.appendingPathComponent("Temp", isDirectory: true)
        let userDir = sandbox.appendingPathComponent("UserDocuments", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: userDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        #if os(iOS)
        XCTAssertTrue(SettingsStagedExportStorage.completeProtectionWriteOptions.contains(.completeFileProtection))
        XCTAssertEqual(
            SettingsStagedExportStorage.completeProtectionDirectoryAttributes?[.protectionKey] as? FileProtectionType,
            .complete
        )
        #endif

        let timestamp = SettingsStagedExportStorage.timestampString(
            for: Date(timeIntervalSince1970: 1_700_000_000),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertEqual(timestamp, "2023-11-14_221320")

        let repo = SessionRepository(storage: EventStorage.inMemory())
        let stagingDir = SettingsStagedExportStorage.makeStudioStagingDirectoryURL(in: tempDir, timestamp: timestamp)
        try SettingsStagedExportStorage.createProtectedStagingDirectory(at: stagingDir)
        let exporter = StudioBundleExporter()
        try exporter.writeLocalStudioExportBundle(using: repo, to: stagingDir)

        let studioZip = try exporter.archiveExportDirectory(stagingDir)
        let excelURL = SettingsStagedExportStorage.makeExcelArchiveURL(in: tempDir, timestamp: timestamp)
        try ExcelWorkbookFileExporter.write(from: stagingDir, to: excelURL)
        XCTAssertTrue(fm.fileExists(atPath: studioZip.path))
        XCTAssertTrue(fm.fileExists(atPath: excelURL.path))

        #if os(iOS) && !targetEnvironment(simulator)
        for protectedFile in [
            stagingDir.appendingPathComponent("events.csv"),
            stagingDir.appendingPathComponent("inventory.csv"),
            stagingDir.appendingPathComponent("sessions.csv"),
            stagingDir.appendingPathComponent("collected_nights.csv"),
            stagingDir.appendingPathComponent("insights_bundle.json"),
            studioZip,
            excelURL
        ] {
            let attrs = try fm.attributesOfItem(atPath: protectedFile.path)
            let protection = (attrs[.protectionKey] as? FileProtectionType)?.rawValue
                ?? (attrs[.protectionKey] as? String)
            XCTAssertEqual(protection, FileProtectionType.complete.rawValue)
        }
        #endif

        // Removing the dismissed Excel archive deletes only that file
        XCTAssertTrue(SettingsStagedExportStorage.removeStagedExport(at: excelURL, in: tempDir))
        XCTAssertFalse(fm.fileExists(atPath: excelURL.path))
        XCTAssertTrue(fm.fileExists(atPath: studioZip.path))

        // Must NEVER remove user-saved files outside temp dir even with an identical filename
        let userSavedExcel = userDir.appendingPathComponent(excelURL.lastPathComponent)
        try Data("user-copy".utf8).write(to: userSavedExcel)
        XCTAssertFalse(SettingsStagedExportStorage.removeStagedExport(at: userSavedExcel, in: tempDir))
        XCTAssertTrue(fm.fileExists(atPath: userSavedExcel.path))

        // Must NEVER remove symlinks inside temp dir pointing to user data
        let symlinkURL = SettingsStagedExportStorage.makeExcelArchiveURL(in: tempDir, timestamp: timestamp)
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: userSavedExcel)
        XCTAssertFalse(SettingsStagedExportStorage.removeStagedExport(at: symlinkURL, in: tempDir))
        XCTAssertTrue(fm.fileExists(atPath: userSavedExcel.path))

        // Must NEVER remove unrelated or scheduled-export files in temp dir
        let unrelated = tempDir.appendingPathComponent("DoseTapReview_custom.xlsx")
        let autoExport = tempDir.appendingPathComponent("DoseTap_AutoExport_\(timestamp)_\(UUID().uuidString).zip")
        try Data("keep".utf8).write(to: unrelated)
        try Data("scheduled".utf8).write(to: autoExport)

        // Sweep removes stale stagingDir, preserves active studioZip, unrelated, autoExport, and symlink target
        let activeOnly: Set<URL> = [studioZip]
        let removedCount = SettingsStagedExportStorage.cleanupStaleStagedExports(in: tempDir, excluding: activeOnly)
        XCTAssertEqual(removedCount, 1)
        XCTAssertFalse(fm.fileExists(atPath: stagingDir.path))
        XCTAssertTrue(fm.fileExists(atPath: studioZip.path))
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
        XCTAssertTrue(fm.fileExists(atPath: autoExport.path))
        XCTAssertTrue(fm.fileExists(atPath: userSavedExcel.path))

        // Final dismiss cleanup removes studioZip cleanly
        XCTAssertTrue(SettingsStagedExportStorage.removeStagedExport(at: studioZip, in: tempDir))
        XCTAssertFalse(fm.fileExists(atPath: studioZip.path))
    }

    private func attach(_ data: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
