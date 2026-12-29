import SwiftUI
import DoseCore

/// Shared OLED Night Mode design tokens derived from iPhone `AppTheme.night`.
/// Zero blue and zero green wavelengths; true black OLED canvas.
enum WatchNightTheme {
    // MARK: - Core Colors
    static let bg = Color(red: 0.0, green: 0.0, blue: 0.0)                      // #000000
    static let surface = Color(red: 0.122, green: 0.020, blue: 0.0)           // #1F0500
    static let surfaceRaised = Color(red: 0.149, green: 0.031, blue: 0.0)     // #260800
    static let textPrimary = Color(red: 1.0, green: 0.600, blue: 0.400)       // #FF9966
    static let textSecondary = Color(red: 0.902, green: 0.502, blue: 0.302)   // #E6804D
    static let textTertiary = Color(red: 0.651, green: 0.353, blue: 0.200)    // #A65A33
    static let doseFill = Color(red: 0.600, green: 0.149, blue: 0.0)          // #992600
    static let doseText = Color(red: 1.0, green: 0.702, blue: 0.502)          // #FFB380

    // MARK: - Phase Colors (warm-spectrum only)
    static let phaseReady = Color(red: 1.0, green: 0.702, blue: 0.502)        // #FFB380
    static let phaseWaiting = Color(red: 0.902, green: 0.502, blue: 0.302)    // #E6804D
    static let phaseOpen = Color(red: 0.902, green: 0.600, blue: 0.0)         // #E69900
    static let phaseClosing = Color(red: 1.0, green: 0.400, blue: 0.0)        // #FF6600
    static let phaseUnresolved = Color(red: 0.800, green: 0.200, blue: 0.0)   // #CC3300
    static let phaseDone = Color(red: 0.651, green: 0.353, blue: 0.200)       // #A65A33

    // MARK: - Sync & Strokes
    static let syncWarn = Color(red: 1.0, green: 0.400, blue: 0.0)            // #FF6600
    static let syncFail = Color(red: 0.800, green: 0.200, blue: 0.0)          // #CC3300
    static let outline = Color(red: 0.302, green: 0.102, blue: 0.0)           // #4D1A00

    // MARK: - Spacing & Sizing Tokens
    static let sectionGap: CGFloat = 16
    static let tileMinHeight: CGFloat = 64
    static let doseButtonMinHeight: CGFloat = 52
    static let secondaryMinHeight: CGFloat = 44
    static let cornerRadius: CGFloat = 14
    static let confirmArmingDelayNanoseconds: UInt64 = 750_000_000

    // MARK: - Adaptive Deep Night Helpers
    static func primaryText(deepNight: Bool) -> Color {
        deepNight ? textSecondary : textPrimary
    }

    static func secondaryText(deepNight: Bool) -> Color {
        deepNight ? textTertiary : textSecondary
    }

    static func phaseColor(for phase: DoseWindowPhase?, syncState: WatchSyncFreshness) -> Color {
        if case .stale = syncState { return syncWarn }
        if case .timezoneChanged = syncState { return syncWarn }
        guard let phase else { return phaseDone }
        switch phase {
        case .noDose1: return phaseReady
        case .dose1TimeUnknown: return phaseUnresolved
        case .beforeWindow: return phaseWaiting
        case .active: return phaseOpen
        case .nearClose: return phaseClosing
        case .closed: return phaseUnresolved
        case .completed, .finalizing: return phaseDone
        }
    }

    static func phaseSymbol(for phase: DoseWindowPhase?, syncState: WatchSyncFreshness) -> String {
        switch syncState {
        case .stale, .companionNotInstalled:
            return "iphone.slash"
        case .timezoneChanged:
            return "clock.badge.exclamationmark"
        default:
            break
        }
        guard let phase else { return "iphone.slash" }
        switch phase {
        case .noDose1: return "1.circle"
        case .dose1TimeUnknown: return "clock.badge.exclamationmark"
        case .beforeWindow: return "hourglass"
        case .active: return "pills"
        case .nearClose: return "exclamationmark.triangle"
        case .closed: return "questionmark.circle"
        case .completed: return "checkmark.circle"
        case .finalizing: return "sun.horizon"
        }
    }

    static func handoffCopy(for reason: WatchHandoffReason, closesAt: Date? = nil, opensAt: Date? = nil) -> String {
        switch reason {
        case .earlyDose:
            if let opensAt {
                return "Window opens at \(opensAt.formatted(date: .omitted, time: .shortened)). Early Dose 2 needs review on iPhone. Nothing was recorded."
            }
            return "Early Dose 2 needs review on iPhone. Nothing was recorded."
        case .workWakeWarning:
            return "Work wake warning. Review it on iPhone before recording Dose 2. Nothing was recorded."
        case .extraDose:
            return "Dose 2 is already recorded. An extra dose can only be recorded on iPhone. Nothing was recorded."
        case .expiredWindowResolution:
            if let closesAt {
                return "The Dose 2 window ended at \(closesAt.formatted(date: .omitted, time: .shortened)). Record the actual time or mark it missed on iPhone. Nothing was recorded."
            }
            return "The Dose 2 window ended. Record the actual time or mark it missed on iPhone. Nothing was recorded."
        case .outsideWindowOccurrence:
            return "Outside-window dose times require review on iPhone. Nothing was recorded."
        case .afterSkip:
            return "Dose 2 was marked skipped. Correct it on iPhone. Nothing was recorded."
        case .dose1TimeUnknown:
            return "Dose 1 time needs review on iPhone. Nothing was recorded."
        case .morningCheckIn:
            return "Finish morning check-in on iPhone. Nothing was recorded."
        case .sessionBoundary:
            return "Dose 1 isn't available for this night here. Review on iPhone. Nothing was recorded."
        case .phoneReviewInProgress:
            return "Dose 1 review is open on iPhone. Finish it there. Nothing was recorded."
        }
    }
}
