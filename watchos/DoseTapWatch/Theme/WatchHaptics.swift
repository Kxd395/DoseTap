import Foundation
#if os(watchOS)
import WatchKit
#endif

@MainActor
enum WatchHaptics {
    enum Event {
        case bathroomCaptured
        case cooldownIgnored
        case undo
        case doseRecorded
        case attentionRequired
        case snoozeRecorded
        case skipRecorded
        case deniedOrFailed
        case statusUnknown
    }

    static func play(_ event: Event, enabled: Bool, isForeground: Bool) {
        guard enabled, isForeground else { return }
        #if os(watchOS)
        let haptic: WKHapticType
        switch event {
        case .bathroomCaptured: haptic = .click
        case .cooldownIgnored: haptic = .directionDown
        case .undo: haptic = .directionDown
        case .doseRecorded: haptic = .success
        case .attentionRequired: haptic = .notification
        case .snoozeRecorded: haptic = .directionUp
        case .skipRecorded: haptic = .stop
        case .deniedOrFailed: haptic = .failure
        case .statusUnknown: haptic = .retry
        }
        WKInterfaceDevice.current().play(haptic)
        #endif
    }
}
