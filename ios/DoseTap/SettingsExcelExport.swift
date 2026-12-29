import Foundation
import DoseCore
import os.log

enum SettingsExportFormat {
    case studioBundle
    case excelWorkbook
}

/// Protection and scoped cleanup helpers for temporary Settings export staging artifacts.
/// Only removes app-generated scoped export items directly inside the app temp directory;
/// never follows symlinks or touches user-saved data.
enum SettingsStagedExportStorage {
    static let studioExportPrefix = "DoseTapStudioExport_"
    static let excelReviewPrefix = "DoseTapReview_"

    static var completeProtectionWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtection]
        #else
        return [.atomic]
        #endif
    }

    static var completeProtectionDirectoryAttributes: [FileAttributeKey: Any]? {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.complete]
        #else
        return nil
        #endif
    }

    static func timestampString(for date: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.string(from: date)
    }

    static func makeStudioStagingDirectoryURL(
        in tempDirectory: URL = FileManager.default.temporaryDirectory,
        timestamp: String,
        id: UUID = UUID()
    ) -> URL {
        tempDirectory.appendingPathComponent("\(studioExportPrefix)\(timestamp)_\(id.uuidString)", isDirectory: true)
    }

    static func makeExcelArchiveURL(
        in tempDirectory: URL = FileManager.default.temporaryDirectory,
        timestamp: String,
        id: UUID = UUID()
    ) -> URL {
        tempDirectory.appendingPathComponent("\(excelReviewPrefix)\(timestamp)_\(id.uuidString).xlsx")
    }

    static func createProtectedStagingDirectory(at directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: completeProtectionDirectoryAttributes
        )
    }

    static func applyCompleteProtectionIfNeeded(to url: URL) throws {
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path
        )
        #endif
    }

    // Called only at cold launch or after an explicit reset. Normal Settings
    // refreshes must never remove a backup or report from an open share sheet.
    private static func interruptedShareType(_ name: String) -> FileAttributeType? {
        if RestoreFiles.isBackupStageName(name) { return .typeRegular }
        let prefix = "PhysicianReview-"
        if name.hasPrefix(prefix) {
            let suffix = String(name.dropFirst(prefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { return nil }
            return .typeDirectory
        }
        guard name.range(of: #"^DoseTap-backup-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}Z\.dosetapbackup\z"#,
                         options: .regularExpression) != nil else { return nil }
        return .typeRegular
    }

    static func isScopedStagedExportName(_ name: String) -> Bool {
        let stem: String
        if name.hasPrefix(studioExportPrefix) {
            let suffix = String(name.dropFirst(studioExportPrefix.count))
            stem = suffix.hasSuffix(".zip") ? String(suffix.dropLast(".zip".count)) : suffix
        } else if name.hasPrefix(excelReviewPrefix), name.hasSuffix(".xlsx") {
            stem = String(name.dropFirst(excelReviewPrefix.count).dropLast(".xlsx".count))
        } else {
            return false
        }
        return isTimestampAndUUID(stem)
    }

    static func isRemovableStagedExport(
        _ url: URL,
        in tempDirectory: URL = FileManager.default.temporaryDirectory,
        includeInterruptedShares: Bool = false
    ) -> Bool {
        guard url.isFileURL else { return false }
        let standardized = url.standardizedFileURL
        guard let itemType = nonFollowingFileType(at: standardized) else { return false }

        let name = standardized.lastPathComponent
        if isScopedStagedExportName(name) {
            let expectsFile = name.hasSuffix(".zip") || name.hasSuffix(".xlsx")
            guard itemType == (expectsFile ? .typeRegular : .typeDirectory) else { return false }
        } else {
            guard includeInterruptedShares, itemType == interruptedShareType(name) else { return false }
        }

        let rawRoot = tempDirectory.standardizedFileURL
        guard let rootType = nonFollowingFileType(at: rawRoot), rootType == .typeDirectory else {
            return false
        }
        let canonicalRoot = rawRoot.resolvingSymlinksInPath()

        let rawParent = standardized.deletingLastPathComponent()
        guard let parentType = nonFollowingFileType(at: rawParent), parentType == .typeDirectory else {
            return false
        }
        let canonicalParent = rawParent.resolvingSymlinksInPath()
        return canonicalParent == canonicalRoot
    }

    @discardableResult
    static func removeStagedExport(
        at url: URL,
        in tempDirectory: URL = FileManager.default.temporaryDirectory,
        includeInterruptedShares: Bool = false
    ) -> Bool {
        guard isRemovableStagedExport(url, in: tempDirectory, includeInterruptedShares: includeInterruptedShares)
        else { return false }
        if RestoreFiles.isBackupStageName(url.lastPathComponent) {
            return RestoreFiles.removeBackupStage(url.lastPathComponent, in: tempDirectory)
        }
        do {
            try FileManager.default.removeItem(at: url.standardizedFileURL)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func cleanupStaleStagedExports(
        in tempDirectory: URL = FileManager.default.temporaryDirectory,
        excluding activeURLs: Set<URL> = [],
        includeInterruptedShares: Bool = false
    ) -> Int {
        let rawRoot = tempDirectory.standardizedFileURL
        guard let rootType = nonFollowingFileType(at: rawRoot), rootType == .typeDirectory else {
            return 0
        }
        let canonicalRoot = rawRoot.resolvingSymlinksInPath()

        var excludedNames = Set<String>()
        for activeURL in activeURLs where activeURL.isFileURL {
            let standardized = activeURL.standardizedFileURL
            if standardized.deletingLastPathComponent().resolvingSymlinksInPath() == canonicalRoot {
                excludedNames.insert(standardized.lastPathComponent)
            }
        }

        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: canonicalRoot,
            includingPropertiesForKeys: nil
        ) else {
            return 0
        }

        var removed = 0
        for entry in entries {
            guard !excludedNames.contains(entry.lastPathComponent) else { continue }
            if removeStagedExport(at: entry, in: canonicalRoot, includeInterruptedShares: includeInterruptedShares) {
                removed += 1
            }
        }
        return removed
    }

    private static func isTimestampAndUUID(_ value: String) -> Bool {
        // Exact app-generated suffix: YYYY-MM-DD_HHmmss_<36-char-UUID>
        let bytes = Array(value.utf8)
        guard bytes.count == 54 else { return false }
        let dash = UInt8(ascii: "-")
        let underscore = UInt8(ascii: "_")
        let zero = UInt8(ascii: "0")
        let nine = UInt8(ascii: "9")
        guard bytes[4] == dash, bytes[7] == dash, bytes[10] == underscore, bytes[17] == underscore else {
            return false
        }
        for index in [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 13, 14, 15, 16] {
            guard bytes[index] >= zero && bytes[index] <= nine else { return false }
        }
        let uuidString = String(value.dropFirst(18))
        return uuidString.utf8.count == 36 && UUID(uuidString: uuidString) != nil
    }

    private static func nonFollowingFileType(at url: URL) -> FileAttributeType? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return attributes[.type] as? FileAttributeType
    }
}

/// Consumes one finalized reporting snapshot. Never reads or mutates the database.
enum ExcelWorkbookFileExporter {
    static func write(from sourceDirectory: URL, to destination: URL) throws {
        try Task.checkCancellation()
        let bundle = try Data(contentsOf: sourceDirectory.appendingPathComponent("insights_bundle.json"))
        let inventory = try String(contentsOf: sourceDirectory.appendingPathComponent("inventory.csv"), encoding: .utf8)
        let sheets = try StudioWorkbookProjection.sheets(bundleData: bundle, inventoryCSV: inventory)
        let data = try ExcelWorkbookWriter.encode(sheets: sheets)
        try Task.checkCancellation()
        try data.write(to: destination, options: SettingsStagedExportStorage.completeProtectionWriteOptions)
    }
}

private let workbookExportLog = Logger(subsystem: "com.dosetap.app", category: "SettingsExport")

extension SettingsView {
    func cleanupStagedExportArchive(_ archive: StudioExportArchive) {
        _ = SettingsStagedExportStorage.removeStagedExport(at: archive.url)
    }

    @MainActor
    func cleanupStaleStagedExportsIfIdle() {
        guard !isExporting else { return }
        let active: Set<URL> = exportArchive.map { [$0.url] } ?? []
        _ = SettingsStagedExportStorage.cleanupStaleStagedExports(excluding: active)
    }

    @MainActor
    func exportData(format: SettingsExportFormat) {
        guard !isExporting else { return }
        isExporting = true
        requestedExportFormat = format
        exportStatus = "Preparing your records…"
        Task { @MainActor in
            await exportDataAsync(format: format)
        }
    }

    @MainActor
    private func exportDataAsync(format: SettingsExportFormat) async {
        let repo = SessionRepository.shared
        let tempDirectory = FileManager.default.temporaryDirectory
        if let priorArchive = exportArchive {
            exportArchive = nil
            cleanupStagedExportArchive(priorArchive)
        }
        _ = SettingsStagedExportStorage.cleanupStaleStagedExports(in: tempDirectory)

        let timestamp = SettingsStagedExportStorage.timestampString()
        let exportDirectory = SettingsStagedExportStorage.makeStudioStagingDirectoryURL(
            in: tempDirectory,
            timestamp: timestamp
        )
        let exporter = StudioBundleExporter()
        var unpublishedArchive: URL?
        var exportStep = "Preparing the export folder"
        defer {
            isExporting = false
            exportStatus = ""
            _ = SettingsStagedExportStorage.removeStagedExport(at: exportDirectory, in: tempDirectory)
            if let unpublishedArchive {
                _ = SettingsStagedExportStorage.removeStagedExport(at: unpublishedArchive, in: tempDirectory)
            }
        }

        do {
            try SettingsStagedExportStorage.createProtectedStagingDirectory(at: exportDirectory)
            exportStep = "Reading records and preparing the bundle"
            exportStatus = "Reading records and available sleep data…"
            try await exporter.writeStudioExportBundle(using: repo, to: exportDirectory)
            let archiveURL: URL
            switch format {
            case .studioBundle:
                exportStep = "Creating the ZIP archive"
                exportStatus = "Preparing the Studio bundle…"
                archiveURL = try exporter.archiveExportDirectory(exportDirectory)
                unpublishedArchive = archiveURL
            case .excelWorkbook:
                exportStep = "Creating the Excel workbook"
                exportStatus = "Styling your sortable Excel sheets…"
                archiveURL = SettingsStagedExportStorage.makeExcelArchiveURL(
                    in: tempDirectory,
                    timestamp: timestamp
                )
                unpublishedArchive = archiveURL
                try await Task.detached(priority: .userInitiated) {
                    try ExcelWorkbookFileExporter.write(from: exportDirectory, to: archiveURL)
                }.value
            }
            try Task.checkCancellation()

            exportArchive = StudioExportArchive(url: archiveURL)
            unpublishedArchive = nil
            workbookExportLog.info("Export created: \(archiveURL.lastPathComponent, privacy: .private)")
        } catch is CancellationError {
            return
        } catch {
            workbookExportLog.error("Failed to create export file: \(error.localizedDescription, privacy: .private)")
            exportErrorMessage = StudioExportFailureMessage.make(error, step: exportStep)
            showingExportError = true
        }
    }

}
