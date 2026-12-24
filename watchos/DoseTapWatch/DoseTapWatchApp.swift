import SwiftUI

@main
struct DoseTapWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = WatchNightModel()

    var body: some Scene {
        WindowGroup {
            NightRootView(model: model)
                .task {
                    model.activate()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        model.handleForegroundActivated()
                    case .background, .inactive:
                        model.handleBackgrounded()
                    @unknown default:
                        break
                    }
                }
        }
    }
}
