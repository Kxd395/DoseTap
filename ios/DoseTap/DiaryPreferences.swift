import Foundation
import os

/// System restore can bring back ordinary preferences without the excluded
/// diary. Keep this notice until the owner decides how to proceed.
enum DiaryRecoveryNotice {
    static let key = "missingDiaryAfterDeviceSetup"

    static func recordOpening(defaults: UserDefaults, completedSetup: Bool, existed: Bool, opened: Bool) {
        if completedSetup && !existed && opened {
            defaults.set(true, forKey: key)
        }
    }
}

/// Reusable health preferences are separate from observations in the diary.
/// The iPhone Store build keeps these payloads in its protected, excluded container.
/// Other editions and injected UserDefaults suites retain their current representation.
struct DiaryPreferences {
    private static let log = Logger(subsystem: "com.dosetap.app", category: "DiaryPreferences")
    private static let fileLock = NSLock()
    private let defaults: UserDefaults
    let directory: URL?

    static func store(_ defaults: UserDefaults = .standard) -> Self {
        #if DOSETAP_IPHONE_ONLY
        if defaults === UserDefaults.standard {
            let root = URL.applicationSupportDirectory.appending(path: "DoseTapDiaryPreferences", directoryHint: .isDirectory)
            return Self(defaults: defaults, directory: root)
        }
        #endif
        return Self(defaults: defaults, directory: nil)
    }

    init(defaults: UserDefaults, directory: URL?) {
        self.defaults = defaults
        self.directory = directory
    }

    // Fixed identifiers only. Never accept file names from records or imported data.
    private static let keys: Set<String> = [
        "saved_pain_patterns_v1", "user_medications_json", "morningCheckIn.savedSettings",
        "preSleepLog.usualSleepingSetup.v1", "preSleepLog.usualRoomSetup.v1",
        "DoseTapUserConfig", "weeklyPlanner_currentPlan", "default_adderall_formulation",
        "default_adderall_dose", "alarmService_schedule_v1", "alarmService_targetWakeTime",
        "sleepPlan.schedule.v1", "sleepPlan.settings.v1", "sleepPlan.tonightOverrides.v1"
    ]

    private func legacy(_ key: String) -> Data? {
        if let data = defaults.data(forKey: key) { return data }
        if key == "alarmService_targetWakeTime", let value = defaults.object(forKey: key) as? TimeInterval {
            return Data(String(value).utf8)
        }
        return defaults.string(forKey: key).map { Data($0.utf8) }
    }

    func legacyWakeTime(forKey key: String) -> TimeInterval? {
        guard key == "alarmService_targetWakeTime" else { return nil }
        guard directory != nil else { return defaults.object(forKey: key) as? TimeInterval }
        guard let bytes = data(forKey: key), let value = TimeInterval(String(decoding: bytes, as: UTF8.self)),
              value.isFinite else { return nil }
        return value
    }

    func data(forKey key: String) -> Data? {
        guard Self.keys.contains(key) else { return nil }
        guard let directory else { return legacy(key) }
        return Self.fileLock.withLock {
            let file = directory.appendingPathComponent(key)
            if FileManager.default.fileExists(atPath: file.path) {
                do { return try Data(contentsOf: file) }
                catch { Self.log.error("Failed to read a local preference") }
                return nil
            }
            guard let data = legacy(key) else { return nil }
            // Keep the previous value until a protected copy has been verified.
            _ = write(data, to: file)
            return data
        }
    }

    @discardableResult
    func set(_ data: Data, forKey key: String) -> Bool {
        guard Self.keys.contains(key) else { return false }
        guard let directory else {
            if key == "user_medications_json" {
                guard let json = String(data: data, encoding: .utf8) else { return false }
                defaults.set(json, forKey: key)
            } else {
                defaults.set(data, forKey: key)
            }
            return legacy(key) == data
        }
        return Self.fileLock.withLock { write(data, to: directory.appendingPathComponent(key)) }
    }

    private func write(_ data: Data, to file: URL) -> Bool {
        let parent = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            try Self.exclude(parent)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try Self.exclude(file)
            guard try Data(contentsOf: file) == data else { return false }
            defaults.removeObject(forKey: file.lastPathComponent)
            return true
        } catch {
            Self.log.error("Could not persist a protected preference")
            return false
        }
    }

    private static func exclude(_ url: URL) throws {
        var target = url
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try target.setResourceValues(policy)
        target.removeAllCachedResourceValues()
        guard try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
        else { throw CocoaError(.fileWriteUnknown) }
    }

    func removeObject(forKey key: String) {
        guard Self.keys.contains(key) else { return }
        Self.fileLock.withLock {
            defaults.removeObject(forKey: key)
            guard let url = directory?.appendingPathComponent(key) else { return }
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile { }
            catch { Self.log.error("Could not clear a local preference") }
        }
    }

    func clearPrivateFiles() throws {
        guard let directory else { return }
        try Self.fileLock.withLock {
            do { try FileManager.default.removeItem(at: directory) }
            catch CocoaError.fileNoSuchFile { }
        }
    }

    func protectLegacyData() {
        guard directory != nil else { return }
        for key in Self.keys where defaults.object(forKey: key) != nil {
            _ = data(forKey: key)
        }
        for name in ["analytics_events.json", "DoseTap Exports"] {
            let path = URL.documentsDirectory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: path.path) else { continue }
            do { try Self.exclude(path) }
            catch { Self.log.error("Could not exclude previous diagnostics or export files from backup") }
        }
    }
}
