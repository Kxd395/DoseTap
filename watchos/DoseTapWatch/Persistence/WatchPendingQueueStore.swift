import Foundation
import DoseCore
import os.log

private let queueStoreLog = Logger(subsystem: "com.dosetap.ios.watchkitapp", category: "WatchPendingQueueStore")

/// Persists queued bathroom / nighttime sleep events across watch app restarts.
struct WatchPendingQueueStore: Sendable {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent("DoseTapWatch", isDirectory: true)
                .appendingPathComponent("pending-queue.json")
        }
    }

    func load() -> WatchPendingQueue {
        guard let data = try? Data(contentsOf: fileURL),
              let queue = try? WatchWireCodec.makeDecoder().decode(WatchPendingQueue.self, from: data) else {
            return WatchPendingQueue()
        }
        return queue
    }

    func save(_ queue: WatchPendingQueue) {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try WatchWireCodec.makeEncoder().encode(queue)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            queueStoreLog.error("Failed persisting watch pending queue")
        }
    }
}
