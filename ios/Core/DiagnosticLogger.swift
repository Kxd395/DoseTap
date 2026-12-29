// Session diagnostics belong to the phone. Do not link the diary file scanner on Watch.
#if !os(watchOS)
import Foundation
import System
#if canImport(OSLog)
import OSLog
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Diagnostic Logger

/// Session-scoped diagnostic logger that writes JSONL to per-session folders.
///
/// Per SSOT v2.14.0 contract:
/// - Every log MUST have a session_id
/// - Views MAY NOT call this directly (only SessionRepository, DoseWindowCalculator, AlarmService, CheckIn)
/// - Logs are stored in Documents/diagnostics/sessions/{session_id}/
/// - Format: events.jsonl (append-only), errors.jsonl (errors only), meta.json (static context)
///
/// Thread Safety: Uses actor isolation for all file operations.
///
public actor DiagnosticLogger {
    // MARK: - Singleton

    public static let shared = DiagnosticLogger()
    
    // MARK: - Configuration
    
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let dateFormatter: ISO8601DateFormatter
    
    /// Monotonically increasing sequence number per session (for forensic reconstruction)
    /// Key: sessionId, Value: last sequence number written
    private var sessionSequence: [String: Int] = [:]
    
    /// Session directories observed during the current process lifetime.
    /// Used as a fallback if directory enumeration fails under restricted environments.
    private var trackedSessionIds: Set<String> = []
    
    /// Base diagnostics directory (`Documents/diagnostics/`)
    private var diagnosticsBaseDirectory: URL {
        let docs = documentsDirectoryOverride
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("diagnostics", isDirectory: true)
    }

    /// Root directory for diagnostic sessions (`Documents/diagnostics/sessions/`)
    private var diagnosticsRoot: URL {
        return diagnosticsBaseDirectory.appendingPathComponent("sessions", isDirectory: true)
    }

    /// Root directory for staged diagnostic ZIP exports (`<tmp>/DoseTapExports/`)
    private var exportStagingRoot: URL {
        let baseTemp = temporaryDirectoryOverride ?? fileManager.temporaryDirectory
        return baseTemp.appendingPathComponent(Self.exportStagingDirectoryName, isDirectory: true)
    }

    private let documentsDirectoryOverride: URL?
    private let temporaryDirectoryOverride: URL?

    static let exportStagingDirectoryName = "DoseTapExports"
    static let exportScopePrefix = "DoseTapDiagnosticExport_"
    static let diagnosticZipPrefix = "diagnostics-"
    static let diagnosticZipExtension = ".zip"

    static var completeFileProtectionWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtection]
        #else
        return [.atomic]
        #endif
    }

    static var afterFirstUnlockWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    static var completeFileProtectionDirectoryAttributes: [FileAttributeKey: Any]? {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.complete]
        #else
        return nil
        #endif
    }

    static var afterFirstUnlockDirectoryAttributes: [FileAttributeKey: Any]? {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        return nil
        #endif
    }
    
    /// Whether logging is enabled (opt-in by default until user preferences load; P1-05)
    public var isEnabled: Bool = false
    
    /// Whether Tier 2 events (session context: sleep, pre-sleep, check-in) are enabled
    public var tier2Enabled: Bool = true
    
    /// Whether Tier 3 events (forensic: state snapshots - not yet implemented) are enabled
    public var tier3Enabled: Bool = false
    
    /// Maximum age of sessions to keep (in days)
    public var retentionDays: Int = 14

    /// Tier 2 context events enforced centrally in `log(...)` so direct callers cannot bypass consent (P1-05).
    private static let tier2Events: Set<DiagnosticEvent> = [
        .sleepEventLogged,
        .sleepEventDeleted,
        .sleepEventEdited,
        .preSleepLogStarted,
        .preSleepLogSaved,
        .preSleepLogAbandoned,
        .checkinStarted,
        .checkinCompleted,
        .checkinSkipped
    ]
    
    // MARK: - Settings
    
    /// Update diagnostic logging settings (called from app settings)
    public func updateSettings(isEnabled: Bool, tier2Enabled: Bool, tier3Enabled: Bool) {
        self.isEnabled = isEnabled
        self.tier2Enabled = tier2Enabled
        self.tier3Enabled = tier3Enabled
    }
    
    // MARK: - Initialization
    
    init(documentsDirectory: URL? = nil, temporaryDirectory: URL? = nil) {
        self.documentsDirectoryOverride = documentsDirectory
        self.temporaryDirectoryOverride = temporaryDirectory
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        // Use built-in ISO8601 encoding (thread-safe, no custom closure)
        dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        encoder.dateEncodingStrategy = .iso8601
    }
    
    // MARK: - Public API
    
    /// Log a diagnostic event.
    /// - Parameters:
    ///   - event: The event type
    ///   - level: Log level (default: .info)
    ///   - sessionId: Session identifier (UUID string; legacy may be session_date) - REQUIRED
    ///   - context: Builder closure to add context fields
    public func log(
        _ event: DiagnosticEvent,
        level: DiagnosticLevel = .info,
        sessionId: String,
        context: ((inout DiagnosticLogEntry) -> Void)? = nil
    ) {
        guard isEnabled else { return }
        if Self.tier2Events.contains(event), !tier2Enabled { return }
        guard Self.isSafeSessionIdentifier(sessionId) else {
            #if canImport(OSLog)
            Self.logWarning("Rejected event \(event.rawValue) - invalid or missing session_id")
            #endif
            return
        }

        var entry = DiagnosticLogEntry(
            ts: Date(),
            level: level,
            event: event,
            sessionId: sessionId,
            appVersion: Self.appVersion,
            build: Self.buildType
        )
        
        // Assign monotonically increasing sequence number for this session
        let seq = (sessionSequence[sessionId] ?? 0) + 1
        sessionSequence[sessionId] = seq
        entry.seq = seq
        
        // Allow caller to add context
        context?(&entry)
        
        // Write to events.jsonl
        appendEntry(entry, to: "events.jsonl", sessionId: sessionId)
        
        // Also write errors to errors.jsonl for quick triage
        if level == .error || level == .warning {
            appendEntry(entry, to: "errors.jsonl", sessionId: sessionId)
        }
        
        #if DEBUG
        #if canImport(OSLog)
        Self.logDebug("\(event.rawValue) [\(sessionId)]")
        #endif
        #endif
    }

    /// Ensure session metadata is written (call once when session starts)
    public func ensureSessionMetadata(sessionId: String) {
        guard isEnabled else { return }
        guard Self.isSafeSessionIdentifier(sessionId) else { return }
        guard ensureDiagnosticsRootExists() else { return }
        
        trackedSessionIds.insert(sessionId)
        
        let sessionDir = sessionDirectory(for: sessionId)
        let metaFile = sessionDir.appendingPathComponent("meta.json")
        
        // Only write if doesn't exist
        guard !fileManager.fileExists(atPath: metaFile.path) else { return }
        
        // Create session directory if needed
        ensureSessionDirectoryExists(sessionDir)
        
        let metadata = SessionMetadata(
            sessionId: sessionId,
            createdAt: Date(),
            appVersion: Self.appVersion,
            buildNumber: Self.buildNumber,
            buildType: Self.buildType,
            deviceModel: Self.deviceModel,
            osVersion: Self.osVersion,
            timezone: TimeZone.current.identifier,
            timezoneOffsetMinutes: TimeZone.current.secondsFromGMT() / 60,
            constantsHash: Self.constantsHash
        )
        
        do {
            let data = try encoder.encode(metadata)
            try data.write(to: metaFile, options: Self.afterFirstUnlockWriteOptions)
        } catch {
            #if canImport(OSLog)
            Self.logWarning("Failed to write meta.json: \(error)")
            #endif
        }
    }
    
    /// Export a session's diagnostics as a zip file.
    /// Returns a temporary zip file URL inside an app-scoped staging folder that the caller should share and clean up.
    public func exportSession(_ sessionId: String) -> URL? {
        guard Self.isSafeSessionIdentifier(sessionId) else { return nil }
        let sessionDir = sessionDirectory(for: sessionId)
        guard fileManager.fileExists(atPath: sessionDir.path) else { return nil }
        
        // Create app-scoped staging container with complete file protection at creation on iOS.
        let exportsRoot = exportStagingRoot
        let stagingDir = exportsRoot.appendingPathComponent(
            "\(Self.exportScopePrefix)\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: exportsRoot,
                withIntermediateDirectories: true,
                attributes: Self.completeFileProtectionDirectoryAttributes
            )
            try fileManager.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true,
                attributes: Self.completeFileProtectionDirectoryAttributes
            )
            #if os(iOS)
            var mutableRoot = exportsRoot
            try? excludeFromBackupIfNeeded(&mutableRoot)
            var mutableStaging = stagingDir
            try? excludeFromBackupIfNeeded(&mutableStaging)
            #endif
        } catch {
            #if canImport(OSLog)
            Self.logWarning("Failed to prepare diagnostic export staging directory: \(error)")
            #endif
            return nil
        }

        let zipURL = stagingDir.appendingPathComponent("\(Self.diagnosticZipPrefix)\(sessionId)\(Self.diagnosticZipExtension)")
        var keepStaging = false
        defer {
            if !keepStaging {
                try? fileManager.removeItem(at: stagingDir)
            }
        }
        
        // Create zip archive using NSFileCoordinator
        // The .forUploading option automatically creates a zip
        var coordinatorError: NSError?
        var success = false
        
        NSFileCoordinator().coordinate(readingItemAt: sessionDir, options: .forUploading, error: &coordinatorError) { zipReadURL in
            // Write bytes directly with complete file protection at creation on iOS (atomic on macOS).
            do {
                let zipData = try Data(contentsOf: zipReadURL)
                try zipData.write(to: zipURL, options: Self.completeFileProtectionWriteOptions)
                success = true
            } catch {
                #if canImport(OSLog)
                Self.logWarning("Failed to write protected diagnostic zip: \(error)")
                #endif
            }
        }
        
        if coordinatorError != nil {
            #if canImport(OSLog)
            Self.logWarning("Coordinator error: \(String(describing: coordinatorError!))")
            #endif
        }
        
        if coordinatorError != nil || !success || !fileManager.fileExists(atPath: zipURL.path) {
            #if canImport(OSLog)
            Self.logWarning("Failed to create diagnostic zip archive")
            #endif
            return nil
        }
        
        // Mark file as excluded from backup
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = zipURL
        try? mutableURL.setResourceValues(resourceValues)
        
        keepStaging = true
        #if canImport(OSLog)
        Self.logNotice("Exported zip to: \(zipURL.path)")
        #endif
        return zipURL
    }

    /// Validate that a session identifier is a single safe path component.
    public static func isSafeSessionIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != "..", !value.contains("..") else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
                || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_")
                || byte == UInt8(ascii: ".")
        }
    }

    static func isScopedExportContainerName(_ name: String) -> Bool {
        guard name.hasPrefix(exportScopePrefix) else { return false }
        let suffix = String(name.dropFirst(exportScopePrefix.count))
        return suffix.utf8.count == 36 && UUID(uuidString: suffix) != nil
    }

    static func isScopedDiagnosticZipName(_ name: String) -> Bool {
        guard name.hasPrefix(diagnosticZipPrefix), name.hasSuffix(diagnosticZipExtension) else { return false }
        let middle = String(name.dropFirst(diagnosticZipPrefix.count).dropLast(diagnosticZipExtension.count))
        return isSafeSessionIdentifier(middle)
    }

    /// Remove a single staged diagnostic export archive if and only if it matches an
    /// app-generated scoped identifier inside the app's temporary diagnostic export directory.
    /// Never follows symlinks or touches user-saved files outside temp staging.
    @discardableResult
    public func cleanupExportedArchive(at url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let standardized = url.standardizedFileURL
        guard let itemType = nonFollowingFileType(at: standardized), itemType == .typeRegular else {
            return false
        }

        let rawRoot = exportStagingRoot.standardizedFileURL
        guard let rootType = nonFollowingFileType(at: rawRoot), rootType == .typeDirectory else {
            return false
        }
        let canonicalRoot = canonicalDirectoryURL(rawRoot)

        let rawParent = standardized.deletingLastPathComponent()
        guard let parentType = nonFollowingFileType(at: rawParent), parentType == .typeDirectory else {
            return false
        }
        let canonicalParent = canonicalDirectoryURL(rawParent)

        // Current layout: <tmp>/DoseTapExports/DoseTapDiagnosticExport_<UUID>/diagnostics-<sessionId>.zip
        if canonicalDirectoryURL(canonicalParent.deletingLastPathComponent()) == canonicalRoot,
           Self.isScopedExportContainerName(canonicalParent.lastPathComponent),
           Self.isScopedDiagnosticZipName(standardized.lastPathComponent) {
            do {
                try fileManager.removeItem(at: canonicalParent)
                return true
            } catch {
                #if canImport(OSLog)
                Self.logWarning("Failed to remove staged diagnostic export container: \(error.localizedDescription)")
                #endif
                return false
            }
        }

        // Legacy layout: <tmp>/DoseTapExports/diagnostics-<sessionId>.zip
        if canonicalParent == canonicalRoot,
           Self.isScopedDiagnosticZipName(standardized.lastPathComponent) {
            do {
                try fileManager.removeItem(at: standardized)
                return true
            } catch {
                #if canImport(OSLog)
                Self.logWarning("Failed to remove legacy staged diagnostic export: \(error.localizedDescription)")
                #endif
                return false
            }
        }

        return false
    }

    /// Remove stale app-generated diagnostic export archives inside `<tmp>/DoseTapExports/`,
    /// excluding any currently active share URLs and leaving unrelated files untouched.
    @discardableResult
    public func cleanupStaleExportedArchives(excluding activeURLs: Set<URL> = []) -> Int {
        let rawRoot = exportStagingRoot.standardizedFileURL
        guard let rootType = nonFollowingFileType(at: rawRoot), rootType == .typeDirectory else {
            return 0
        }
        let canonicalRoot = canonicalDirectoryURL(rawRoot)

        var activeEntryNames = Set<String>()
        for activeURL in activeURLs where activeURL.isFileURL {
            let standardized = activeURL.standardizedFileURL
            let parent = canonicalDirectoryURL(standardized.deletingLastPathComponent())
            if parent == canonicalRoot {
                activeEntryNames.insert(standardized.lastPathComponent)
            } else if canonicalDirectoryURL(parent.deletingLastPathComponent()) == canonicalRoot {
                activeEntryNames.insert(parent.lastPathComponent)
            }
        }

        guard let entries = try? fileManager.contentsOfDirectory(
            at: canonicalRoot,
            includingPropertiesForKeys: nil
        ) else {
            return 0
        }

        var removedCount = 0
        for entry in entries {
            let name = entry.lastPathComponent
            guard !activeEntryNames.contains(name),
                  let entryType = nonFollowingFileType(at: entry) else {
                continue
            }
            let isRemovableContainer = entryType == .typeDirectory && Self.isScopedExportContainerName(name)
            let isRemovableLegacyZip = entryType == .typeRegular && Self.isScopedDiagnosticZipName(name)
            guard isRemovableContainer || isRemovableLegacyZip else { continue }
            do {
                try fileManager.removeItem(at: entry)
                removedCount += 1
            } catch {
                #if canImport(OSLog)
                Self.logWarning("Failed to remove stale diagnostic export item: \(error.localizedDescription)")
                #endif
            }
        }
        return removedCount
    }
    
    /// List all available session IDs with diagnostics
    public func availableSessions() -> [String] {
        guard ensureDiagnosticsRootExists() else {
            return trackedSessionIds.sorted(by: >)
        }
        
        do {
            let contents = try fileManager.contentsOfDirectory(
                at: diagnosticsRoot,
                includingPropertiesForKeys: [.isDirectoryKey]
            )
            let onDisk = contents
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .map { $0.lastPathComponent }
            trackedSessionIds.formUnion(onDisk)
            return trackedSessionIds.sorted(by: >)  // Most recent first
        } catch {
            #if canImport(OSLog)
            Self.logWarning("Failed to enumerate diagnostic sessions: \(error)")
            #endif
            return trackedSessionIds.sorted(by: >)
        }
    }
    
    /// Prune old sessions beyond retention period using actual session timestamps
    /// (`meta.json` `createdAt`, ISO `YYYY-MM-DD` legacy session keys, or file modification date)
    /// rather than lexicographical UUID comparison (DOSETAP-127).
    @discardableResult
    public func pruneOldSessions(referenceDate: Date = Date()) -> Int {
        guard ensureDiagnosticsRootExists() else { return 0 }
        let cutoff = Calendar.current.date(byAdding: .day, value: -max(1, retentionDays), to: referenceDate) ?? referenceDate
        var prunedCount = 0

        for sessionId in availableSessions() {
            let sessionDir = sessionDirectory(for: sessionId)
            guard fileManager.fileExists(atPath: sessionDir.path) else {
                trackedSessionIds.remove(sessionId)
                sessionSequence.removeValue(forKey: sessionId)
                continue
            }
            guard let sessionDate = resolvedSessionTimestamp(for: sessionId, directory: sessionDir) else {
                continue
            }
            if sessionDate < cutoff {
                do {
                    try fileManager.removeItem(at: sessionDir)
                    trackedSessionIds.remove(sessionId)
                    sessionSequence.removeValue(forKey: sessionId)
                    prunedCount += 1
                    #if DEBUG
                    #if canImport(OSLog)
                    Self.logDebug("Pruned old diagnostic session")
                    #endif
                    #endif
                } catch {
                    #if canImport(OSLog)
                    Self.logWarning("Failed to prune diagnostic session: \(error.localizedDescription)")
                    #endif
                }
            }
        }
        return prunedCount
    }

    /// Delete every stored diagnostic session directory on disk (DOSETAP-127).
    @discardableResult
    public func deleteAllSessions() -> Bool {
        sessionSequence.removeAll()
        trackedSessionIds.removeAll()
        _ = cleanupStaleExportedArchives()
        guard fileManager.fileExists(atPath: diagnosticsRoot.path) else { return true }
        do {
            try fileManager.removeItem(at: diagnosticsRoot)
            return true
        } catch {
            #if canImport(OSLog)
            Self.logWarning("Failed to delete diagnostic sessions: \(error.localizedDescription)")
            #endif
            return false
        }
    }

    private func resolvedSessionTimestamp(for sessionId: String, directory: URL) -> Date? {
        let metaFile = directory.appendingPathComponent("meta.json")
        if let data = try? Data(contentsOf: metaFile) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let metadata = try? decoder.decode(SessionMetadata.self, from: data) {
                return metadata.createdAt
            }
        }

        if sessionId.count == 10 {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone.current
            formatter.dateFormat = "yyyy-MM-dd"
            if let legacyDate = formatter.date(from: sessionId) {
                return legacyDate
            }
        }

        let candidates = [
            directory.appendingPathComponent("events.jsonl"),
            directory.appendingPathComponent("errors.jsonl"),
            metaFile,
            directory
        ]
        var latestDate: Date?
        for url in candidates {
            if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
               let date = values.contentModificationDate ?? values.creationDate {
                if let current = latestDate {
                    if date > current { latestDate = date }
                } else {
                    latestDate = date
                }
            }
        }
        return latestDate
    }
    
    /// Get the file path for a session's events log (for testing/debugging)
    public func eventsFilePath(for sessionId: String) -> URL {
        return sessionDirectory(for: sessionId).appendingPathComponent("events.jsonl")
    }
    
    // MARK: - Private Helpers
    
    private func sessionDirectory(for sessionId: String) -> URL {
        return diagnosticsRoot.appendingPathComponent(sessionId, isDirectory: true)
    }
    
    private func appendEntry(_ entry: DiagnosticLogEntry, to filename: String, sessionId: String) {
        guard Self.isSafeSessionIdentifier(sessionId) else { return }
        guard ensureDiagnosticsRootExists() else { return }
        trackedSessionIds.insert(sessionId)
        
        let sessionDir = sessionDirectory(for: sessionId)
        let file = sessionDir.appendingPathComponent(filename)
        
        // Create directory if needed
        if !fileManager.fileExists(atPath: sessionDir.path) {
            ensureSessionDirectoryExists(sessionDir)
            ensureSessionMetadata(sessionId: sessionId)
        }
        
        // Encode entry as single line JSON
        guard let jsonData = try? encoder.encode(entry),
              var jsonString = String(data: jsonData, encoding: .utf8) else {
            return
        }
        jsonString += "\n"
        
        // Append to file
        if fileManager.fileExists(atPath: file.path) {
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                if let data = jsonString.data(using: .utf8) {
                    handle.write(data)
                }
                // closeFile() deprecated but works on all platforms; close() requires iOS 13+
                handle.closeFile()
            }
        } else {
            try? Data(jsonString.utf8).write(to: file, options: Self.afterFirstUnlockWriteOptions)
        }
    }

    private func ensureSessionDirectoryExists(_ sessionDir: URL) {
        try? fileManager.createDirectory(
            at: sessionDir,
            withIntermediateDirectories: true,
            attributes: Self.afterFirstUnlockDirectoryAttributes
        )
        #if os(iOS)
        var mutableDir = sessionDir
        try? excludeFromBackupIfNeeded(&mutableDir)
        #endif
    }

    private func ensureDiagnosticsRootExists() -> Bool {
        do {
            var baseDirectory = diagnosticsBaseDirectory
            var sessionsDirectory = diagnosticsRoot
            try fileManager.createDirectory(
                at: sessionsDirectory,
                withIntermediateDirectories: true,
                attributes: Self.afterFirstUnlockDirectoryAttributes
            )
            #if os(iOS)
            try excludeFromBackupIfNeeded(&baseDirectory)
            try excludeFromBackupIfNeeded(&sessionsDirectory)
            if let attributes = Self.afterFirstUnlockDirectoryAttributes {
                try? fileManager.setAttributes(attributes, ofItemAtPath: baseDirectory.path)
                try? fileManager.setAttributes(attributes, ofItemAtPath: sessionsDirectory.path)
            }
            #endif
            return true
        } catch {
            #if canImport(OSLog)
            Self.logWarning("Failed to create diagnostics root: \(error)")
            #endif
            return false
        }
    }

    #if os(iOS)
    private func excludeFromBackupIfNeeded(_ url: inout URL) throws {
        if try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
    }
    #endif

    private func canonicalDirectoryURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func nonFollowingFileType(at url: URL) -> FileAttributeType? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return attributes[.type] as? FileAttributeType
    }
    
    // MARK: - Static Device/App Info
    
    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }
    
    private static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }
    
    private static var buildType: String {
        #if DEBUG
        return "debug"
        #else
        return "release"
        #endif
    }
    
    private static var deviceModel: String {
        #if canImport(UIKit) && !os(watchOS)
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        return identifier
        #else
        return "unknown"
        #endif
    }
    
    private static var osVersion: String {
        #if canImport(UIKit)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let components = [version.majorVersion, version.minorVersion]
            + (version.patchVersion == 0 ? [] : [version.patchVersion])
        return components.map(String.init).joined(separator: ".")
        #else
        return ProcessInfo.processInfo.operatingSystemVersionString
        #endif
    }
    
    private static var constantsHash: String? {
        // Load constants.json and compute simple hash for drift detection
        guard let url = Bundle.main.url(forResource: "constants", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        // Simple hash: first 8 chars of SHA-256 would be ideal, but we'll use count + checksum for simplicity
        let checksum = data.reduce(0) { ($0 &+ UInt32($1)) & 0xFFFFFFFF }
        return String(format: "%08x", checksum)
    }

    private static func logDebug(_ message: String) {
        #if canImport(OSLog)
        if #available(iOS 14.0, watchOS 7.0, macOS 11.0, tvOS 14.0, *) {
            Logger(subsystem: "com.dosetap.core", category: "DiagnosticLogger")
                .debug("\(message, privacy: .private)")
        }
        #endif
    }

    private static func logNotice(_ message: String) {
        #if canImport(OSLog)
        if #available(iOS 14.0, watchOS 7.0, macOS 11.0, tvOS 14.0, *) {
            Logger(subsystem: "com.dosetap.core", category: "DiagnosticLogger")
                .notice("\(message, privacy: .private)")
        }
        #endif
    }

    private static func logWarning(_ message: String) {
        #if canImport(OSLog)
        if #available(iOS 14.0, watchOS 7.0, macOS 11.0, tvOS 14.0, *) {
            Logger(subsystem: "com.dosetap.core", category: "DiagnosticLogger")
                .warning("\(message, privacy: .private)")
        }
        #endif
    }
}

// MARK: - Convenience Extensions

public extension DiagnosticLogger {
    
    /// Log session started event
    func logSessionStarted(sessionId: String) {
        log(.sessionStarted, sessionId: sessionId)
    }
    
    /// Log phase transition
    func logPhaseEntered(
        sessionId: String,
        phase: String,
        previousPhase: String? = nil,
        elapsedMinutes: Int? = nil,
        remainingMinutes: Int? = nil
    ) {
        log(.sessionPhaseEntered, sessionId: sessionId) { entry in
            entry.phase = phase
            entry.previousPhase = previousPhase
            entry.elapsedMinutes = elapsedMinutes
            entry.remainingMinutes = remainingMinutes
        }
    }
    
    /// Log dose taken
    func logDoseTaken(
        sessionId: String,
        doseIndex: Int,
        at timestamp: Date,
        elapsedMinutes: Int? = nil,
        elapsedSincePrevDoseMinutes: Int? = nil,
        isLate: Bool? = nil
    ) {
        let event: DiagnosticEvent
        switch doseIndex {
        case 1:
            event = .dose1Taken
        case 2:
            event = .dose2Taken
        default:
            event = .doseExtraTaken
        }
        log(event, sessionId: sessionId) { entry in
            if doseIndex == 1 {
                entry.dose1Time = timestamp
            } else if doseIndex == 2 {
                entry.dose2Time = timestamp
            }
            entry.doseIndex = doseIndex
            entry.elapsedMinutes = elapsedMinutes
            entry.elapsedSincePrevDoseMinutes = elapsedSincePrevDoseMinutes
            entry.isLate = isLate
        }
    }

    /// Log the durable medication-mutation boundary without recording notes,
    /// amounts, or other free text. `actionId` correlates the pre-write attempt
    /// with its committed or failed result even when Dose 1 creates a new UUID.
    func logDoseAction(
        _ event: DiagnosticEvent,
        sessionId: String,
        actionId: String,
        action: String,
        surface: String,
        failureCode: String? = nil
    ) {
        let level: DiagnosticLevel = event == .doseActionFailed ? .warning : .info
        log(event, level: level, sessionId: sessionId) { entry in
            entry.actionId = actionId
            entry.doseAction = action
            entry.registrationSurface = surface
            entry.mutationFailureCode = failureCode
        }
    }
    
    /// Log session completion
    func logSessionCompleted(
        sessionId: String,
        terminalState: String,
        dose1Time: Date? = nil,
        dose2Time: Date? = nil
    ) {
        let event = Self.lifecycleEvent(for: terminalState)
        
        log(event, sessionId: sessionId) { entry in
            entry.terminalState = terminalState
            entry.dose1Time = dose1Time
            entry.dose2Time = dose2Time
            // Include constants_hash on terminal events for config drift detection
            entry.constantsHash = Self.constantsHash
        }
    }

    static func lifecycleEvent(for terminalState: String) -> DiagnosticEvent {
        switch terminalState {
        case "completed", "checkin_completed":
            return .sessionCompleted
        case "skipped":
            return .sessionSkipped
        case "expired", "incomplete_slept_through", "incomplete_missed_checkin", "incomplete_prep_rollover", "invalid_dose_state":
            return .sessionExpired
        default:
            // Unknown terminal states must never inflate successful completion.
            return .sessionExpired
        }
    }
    
    /// Log alarm event
    func logAlarm(
        _ event: DiagnosticEvent,
        sessionId: String,
        alarmId: String,
        reason: String? = nil,
        scheduledFor: Date? = nil
    ) {
        log(event, sessionId: sessionId) { entry in
            entry.alarmId = alarmId
            entry.reason = reason
            entry.scheduledForTime = scheduledFor
        }
    }
    
    /// Log window boundary event
    func logWindowBoundary(
        _ event: DiagnosticEvent,
        sessionId: String,
        phase: String,
        elapsedMinutes: Int,
        remainingMinutes: Int? = nil
    ) {
        log(event, sessionId: sessionId) { entry in
            entry.phase = phase
            entry.elapsedMinutes = elapsedMinutes
            entry.remainingMinutes = remainingMinutes
        }
    }
    
    /// Log error
    func logError(
        _ event: DiagnosticEvent,
        sessionId: String,
        reason: String
    ) {
        log(event, level: .error, sessionId: sessionId) { entry in
            entry.reason = reason
        }
    }
    
    // MARK: - Tier 1: App Lifecycle
    
    /// Log app foregrounded
    func logAppForegrounded(sessionId: String, backgroundDurationSeconds: Int? = nil) {
        log(.appForegrounded, sessionId: sessionId) { entry in
            entry.backgroundDurationSeconds = backgroundDurationSeconds
        }
    }
    
    /// Log app backgrounded
    func logAppBackgrounded(sessionId: String) {
        log(.appBackgrounded, sessionId: sessionId)
    }
    
    /// Log app launched
    func logAppLaunched(sessionId: String) {
        log(.appLaunched, sessionId: sessionId)
    }
    
    // MARK: - Tier 1: Timezone & Time
    
    /// Log timezone change
    func logTimezoneChanged(
        sessionId: String,
        previousTimezone: String,
        newTimezone: String,
        previousOffset: Int,
        newOffset: Int
    ) {
        log(.timezoneChanged, level: .warning, sessionId: sessionId) { entry in
            entry.previousTimezone = previousTimezone
            entry.newTimezone = newTimezone
            entry.previousTimezoneOffset = previousOffset
            entry.newTimezoneOffset = newOffset
            // Include constants_hash to distinguish "did time move or did rules change?"
            entry.constantsHash = Self.constantsHash
        }
    }
    
    /// Log significant time change
    func logTimeSignificantChange(sessionId: String, timeDeltaSeconds: Int) {
        log(.timeSignificantChange, level: .warning, sessionId: sessionId) { entry in
            entry.timeDeltaSeconds = timeDeltaSeconds
            entry.constantsHash = Self.constantsHash
        }
    }
    
    // MARK: - Tier 1: Notification Delivery
    
    /// Log notification delivered
    func logNotificationDelivered(sessionId: String, notificationId: String, category: String? = nil) {
        log(.notificationDelivered, sessionId: sessionId) { entry in
            entry.notificationId = notificationId
            entry.notificationCategory = category
        }
    }
    
    /// Log notification tapped
    func logNotificationTapped(sessionId: String, notificationId: String, category: String? = nil, actionId: String? = nil) {
        log(.notificationTapped, sessionId: sessionId) { entry in
            entry.notificationId = notificationId
            entry.notificationCategory = category
            entry.notificationActionId = actionId
        }
    }
    
    /// Log notification dismissed
    func logNotificationDismissed(sessionId: String, notificationId: String, category: String? = nil, actionId: String? = nil) {
        log(.notificationDismissed, sessionId: sessionId) { entry in
            entry.notificationId = notificationId
            entry.notificationCategory = category
            entry.notificationActionId = actionId
        }
    }
    
    // MARK: - Tier 1: Undo Flow
    
    /// Log undo window opened
    func logUndoWindowOpened(sessionId: String, targetType: String) {
        log(.undoWindowOpened, sessionId: sessionId) { entry in
            entry.undoTargetType = targetType
        }
    }
    
    /// Log undo executed
    func logUndoExecuted(sessionId: String, targetType: String) {
        log(.undoExecuted, sessionId: sessionId) { entry in
            entry.undoTargetType = targetType
        }
    }
    
    /// Log undo expired
    func logUndoExpired(sessionId: String, targetType: String) {
        log(.undoExpired, sessionId: sessionId) { entry in
            entry.undoTargetType = targetType
        }
    }
    
    // MARK: - Tier 2: Sleep Events
    
    /// Log sleep event logged
    func logSleepEventLogged(sessionId: String, eventType: String, eventId: String) {
        guard tier2Enabled else { return }
        log(.sleepEventLogged, sessionId: sessionId) { entry in
            entry.sleepEventType = eventType
            entry.sleepEventId = eventId
        }
    }
    
    /// Log sleep event deleted
    func logSleepEventDeleted(sessionId: String, eventType: String, eventId: String) {
        guard tier2Enabled else { return }
        log(.sleepEventDeleted, sessionId: sessionId) { entry in
            entry.sleepEventType = eventType
            entry.sleepEventId = eventId
        }
    }
    
    // MARK: - Tier 2: Pre-Sleep Log
    
    /// Log pre-sleep started
    func logPreSleepStarted(sessionId: String) {
        guard tier2Enabled else { return }
        log(.preSleepLogStarted, sessionId: sessionId)
    }
    
    /// Log pre-sleep saved
    func logPreSleepSaved(sessionId: String) {
        guard tier2Enabled else { return }
        log(.preSleepLogSaved, sessionId: sessionId)
    }
    
    /// Log pre-sleep abandoned
    func logPreSleepAbandoned(sessionId: String) {
        guard tier2Enabled else { return }
        log(.preSleepLogAbandoned, sessionId: sessionId)
    }
    
    // MARK: - Invariant Violations
    
    /// Log something that "should never happen"
    /// Always logged at error level; always warrants investigation.
    ///
    /// - Parameters:
    ///   - name: Short identifier for the invariant (e.g., "negative_elapsed", "dose2_before_window")
    ///   - sessionId: Session ID (required even for invariant violations)
    ///   - reason: Human-readable explanation of what went wrong
    func logInvariantViolation(
        name: String,
        sessionId: String,
        reason: String
    ) {
        log(.invariantViolation, level: .error, sessionId: sessionId) { entry in
            entry.invariantName = name
            entry.reason = reason
            entry.constantsHash = Self.constantsHash
        }
    }
}
#endif
