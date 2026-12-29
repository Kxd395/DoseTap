import Foundation
import WatchKit

@MainActor
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    private var pendingConnectivityTasks: [WKWatchConnectivityRefreshBackgroundTask] = []

    func applicationDidFinishLaunching() {
        WatchSessionClient.shared.onContentPendingResolved = { [weak self] in
            self?.completePendingConnectivityTasksIfReady()
        }
        WatchSessionClient.shared.activate()
    }

    nonisolated func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        nonisolated(unsafe) let tasks = backgroundTasks
        Task { @MainActor in
            for task in tasks {
                if let wcTask = task as? WKWatchConnectivityRefreshBackgroundTask {
                    self.pendingConnectivityTasks.append(wcTask)
                    WatchSessionClient.shared.activate()
                    self.completePendingConnectivityTasksIfReady()
                } else {
                    task.setTaskCompletedWithSnapshot(false)
                }
            }
        }
    }

    private func completePendingConnectivityTasksIfReady() {
        guard !WatchSessionClient.shared.hasContentPending else { return }
        let tasks = pendingConnectivityTasks
        pendingConnectivityTasks.removeAll()
        for task in tasks {
            task.setTaskCompletedWithSnapshot(false)
        }
    }
}
