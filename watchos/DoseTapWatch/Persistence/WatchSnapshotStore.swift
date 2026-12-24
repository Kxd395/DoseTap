import Foundation
import DoseCore
import os.log

private let snapshotStoreLog = Logger(subsystem: "com.dosetap.ios.watchkitapp", category: "WatchSnapshotStore")

/// Persists the last received iPhone snapshot under Application Support with
/// after-first-unlock file protection. Never treated as authoritative medication truth.
struct WatchSnapshotStore: Sendable {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent("DoseTapWatch", isDirectory: true)
                .appendingPathComponent("snapshot.json")
        }
    }

    func load() -> WatchSessionSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        if case .success(let snapshot) = WatchWireCodec.decodeSnapshotData(data) {
            return snapshot
        }
        return nil
    }

    func save(_ snapshot: WatchSessionSnapshot) {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try WatchWireCodec.encodeSnapshotData(snapshot)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            snapshotStoreLog.error("Failed persisting watch snapshot")
        }
    }
}
