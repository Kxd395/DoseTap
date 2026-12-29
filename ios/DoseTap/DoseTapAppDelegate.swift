import UIKit
import SwiftUI

/// Owns the application composition root so WatchConnectivity background wakes
/// always have an initialized `AppContainer` and active bridge before SwiftUI mounts.
@MainActor
final class DoseTapAppDelegate: NSObject, UIApplicationDelegate, ObservableObject {
    let container = AppContainer()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        #if !DOSETAP_IPHONE_ONLY
        WatchConnectivityBridge.shared.activate(container: container)
        #endif
        return true
    }
}
