// Theme/AppTheme.swift
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// App-wide theme system: Light, Dark, Night (red light for sleep protection)
enum AppTheme: String, CaseIterable, Identifiable {
    case light = "Light"
    case dark = "Dark"
    case night = "Night Mode" // Red light mode - no blue wavelengths
    
    var id: String { rawValue }
    
    // MARK: - Background Colors
    var backgroundColor: Color {
        switch self {
        case .light: return Color(.systemBackground)
        case .dark: return Color(.systemBackground)
        case .night: return Color(red: 0.08, green: 0.0, blue: 0.0) // Very deep red-black
        }
    }
    
    var secondaryBackground: Color {
        switch self {
        case .light: return Color(.secondarySystemBackground)
        case .dark: return Color(.secondarySystemBackground)
        case .night: return Color(red: 0.12, green: 0.02, blue: 0.0) // Slightly lighter red-black
        }
    }
    
    var cardBackground: Color {
        switch self {
        case .light: return Color(.secondarySystemBackground)
        case .dark: return Color(.secondarySystemBackground)
        case .night: return Color(red: 0.15, green: 0.03, blue: 0.0) // Red-tinted card
        }
    }
    
    // MARK: - Text Colors
    var primaryText: Color {
        switch self {
        case .light: return .primary
        case .dark: return .primary
        case .night: return Color(red: 1.0, green: 0.6, blue: 0.4) // Warm amber
        }
    }
    
    var secondaryText: Color {
        switch self {
        case .light: return .secondary
        case .dark: return .secondary
        case .night: return Color(red: 0.9, green: 0.5, blue: 0.3) // Dimmer amber
        }
    }
    
    // MARK: - Accent Colors
    var accentColor: Color {
        switch self {
        case .light: return Color(red: 0.204, green: 0.827, blue: 0.780) // Teal #34D3C7
        case .dark: return Color(red: 0.204, green: 0.827, blue: 0.780) // Teal #34D3C7
        case .night: return Color(red: 0.8, green: 0.2, blue: 0.1) // Deep red
        }
    }
    
    // Black text stays readable after the red Night Mode filter.
    var reviewActionColor: Color { self == .night ? .orange : accentColor }

    // Bordered controls and warnings sit on the surface, unlike the filled hold.
    var reviewControlColor: Color {
        switch self {
        case .light: return Color(red: 0, green: 0.34, blue: 0.34)
        case .dark: return accentColor
        case .night: return .white
        }
    }

    var reviewWarningColor: Color {
        switch self {
        case .light: return Color(red: 0.57, green: 0.23, blue: 0)
        case .dark: return .orange
        case .night: return warningBannerTitleColor
        }
    }

    var buttonBackground: Color {
        switch self {
        case .light: return accentColor
        case .dark: return accentColor
        case .night: return Color(red: 0.6, green: 0.15, blue: 0.0) // Dark red
        }
    }
    
    var buttonText: Color {
        switch self {
        case .light: return .white
        case .dark: return .white
        case .night: return Color(red: 1.0, green: 0.7, blue: 0.5) // Light amber
        }
    }
    
    // MARK: - Status Colors
    var successColor: Color {
        switch self {
        case .light: return .green
        case .dark: return .green
        case .night: return Color(red: 0.9, green: 0.6, blue: 0.0) // Amber (no green)
        }
    }
    
    var warningColor: Color {
        switch self {
        case .light: return .orange
        case .dark: return .orange
        case .night: return Color(red: 1.0, green: 0.4, blue: 0.0) // Deep orange
        }
    }
    
    var errorColor: Color {
        switch self {
        case .light: return .red
        case .dark: return .red
        case .night: return Color(red: 0.8, green: 0.2, blue: 0.0) // Pure red
        }
    }

    // MARK: - Warning Banner Semantic Tokens (high contrast under Night Mode .colorMultiply)
    var warningBannerBackground: Color {
        switch self {
        case .light, .dark: return Color(.secondarySystemBackground)
        case .night: return Color(red: 0.28, green: 0.06, blue: 0.03)
        }
    }

    var warningBannerBorder: Color {
        switch self {
        case .light, .dark: return Color.red.opacity(0.5)
        case .night: return Color(red: 1.0, green: 0.55, blue: 0.25)
        }
    }

    var warningBannerTitleColor: Color {
        switch self {
        case .light, .dark: return .red
        case .night: return Color(red: 1.0, green: 0.78, blue: 0.52)
        }
    }

    var warningBannerBodyColor: Color {
        switch self {
        case .light, .dark: return .primary
        case .night: return Color(red: 1.0, green: 0.85, blue: 0.68)
        }
    }
    
    // MARK: - System Color Scheme (for light/dark compatibility)
    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .night: return nil // Custom rendering
        }
    }

    /// Concrete SwiftUI ColorScheme for environment + toolbar synchronization (DOSETAP-116).
    var resolvedColorScheme: ColorScheme {
        switch self {
        case .light: return .light
        case .dark, .night: return .dark
        }
    }

    #if canImport(UIKit)
    /// Concrete UIKit interface style so UINavigationController / UIPageViewController containers
    /// never retain a stale dark canvas when switching mid-session to Light Mode (DOSETAP-116).
    var uiInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .light: return .light
        case .dark, .night: return .dark
        }
    }
    #endif
    
    // MARK: - Description
    var description: String {
        switch self {
        case .light: return "Standard light appearance"
        case .dark: return "Standard dark appearance"
        case .night: return "Red light mode - reduces blue light exposure for better sleep"
        }
    }
    
    var icon: String {
        switch self {
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .night: return "bed.double.fill"
        }
    }
}

// MARK: - Theme Manager
@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    
    @Published private(set) var currentTheme: AppTheme
    @Published private(set) var isAutomaticNightActive = false
    @Published private(set) var temporaryOverrideUntil: Date?
    @Published var automaticNightModeEnabled: Bool {
        didSet {
            defaults.set(automaticNightModeEnabled, forKey: "automaticNightModeEnabled")
            if automaticNightModeEnabled {
                suppressedSessionID = nil
                defaults.removeObject(forKey: "nightModeSuppressedSession")
                clearTemporaryOverride()
            }
            resolveAppearance()
        }
    }

    private let defaults: UserDefaults
    private var preferredTheme: AppTheme
    private var suppressedSessionID: String?
    private var eligibleSessionID: String?
    private var temporaryOverrideTheme: AppTheme?

    /// True when an active session is eligible for Automatic Night Mode, the user
    /// paused or overrode it, and they can re-engage Night Mode with one tap (DOSETAP-116).
    var canResumeAutomaticNight: Bool {
        automaticNightModeEnabled
            && eligibleSessionID != nil
            && !isAutomaticNightActive
            && (suppressedSessionID == eligibleSessionID || temporaryOverrideUntil != nil)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = AppTheme(rawValue: defaults.string(forKey: "selectedTheme") ?? "") ?? .dark
        self.preferredTheme = saved
        self.currentTheme = saved
        self.automaticNightModeEnabled = defaults.object(forKey: "automaticNightModeEnabled") as? Bool ?? true
        self.suppressedSessionID = defaults.string(forKey: "nightModeSuppressedSession")
        if let untilTimestamp = defaults.object(forKey: "nightModeTemporaryOverrideUntil") as? Double,
           let rawTheme = defaults.string(forKey: "nightModeTemporaryOverrideTheme"),
           let overrideTheme = AppTheme(rawValue: rawTheme) {
            self.temporaryOverrideUntil = Date(timeIntervalSince1970: untilTimestamp)
            self.temporaryOverrideTheme = overrideTheme
        }
    }

    func applyTheme(_ theme: AppTheme) {
        clearTemporaryOverride()
        preferredTheme = theme
        defaults.set(theme.rawValue, forKey: "selectedTheme")
        if let eligibleSessionID {
            suppressedSessionID = eligibleSessionID
            defaults.set(eligibleSessionID, forKey: "nightModeSuppressedSession")
        }
        resolveAppearance()
    }

    /// Temporarily switch appearance during an eligible night session without
    /// permanently suppressing Automatic Night Mode or altering saved daytime preference (DOSETAP-116).
    func temporarilyOverrideTheme(_ theme: AppTheme, duration: TimeInterval, now: Date = Date()) {
        guard duration > 0 else {
            clearTemporaryOverride()
            resolveAppearance(now: now)
            return
        }
        let until = now.addingTimeInterval(duration)
        temporaryOverrideTheme = theme
        temporaryOverrideUntil = until
        defaults.set(theme.rawValue, forKey: "nightModeTemporaryOverrideTheme")
        defaults.set(until.timeIntervalSince1970, forKey: "nightModeTemporaryOverrideUntil")
        resolveAppearance(now: now)
    }

    /// Re-engage Automatic Night Mode during the current active session without
    /// changing the user's saved daytime preferredTheme (DOSETAP-116).
    func resumeAutomaticNight(now: Date = Date()) {
        suppressedSessionID = nil
        defaults.removeObject(forKey: "nightModeSuppressedSession")
        clearTemporaryOverride()
        resolveAppearance(now: now)
    }

    /// Appearance-only projection of committed active-session state. Never writes medication or alarms.
    func refreshAutomaticNight(sessionID: String?, dose1: Date?, wakeBy: Date?, wokeUp: Bool, now: Date) {
        // Keep an explicit final wake effective after relaunch, even while
        // the repository is still awaiting the morning questionnaire.
        if wokeUp, let sessionID, suppressedSessionID != sessionID {
            suppressedSessionID = sessionID
            defaults.set(sessionID, forKey: "nightModeSuppressedSession")
            clearTemporaryOverride()
        }
        if let sessionID, let dose1, let wakeBy, !wokeUp, dose1 <= now, now < wakeBy {
            eligibleSessionID = sessionID
        } else {
            eligibleSessionID = nil
            clearTemporaryOverride()
        }
        if let until = temporaryOverrideUntil, now >= until {
            clearTemporaryOverride()
        }
        resolveAppearance(now: now)
    }

    func syncWindowInterfaceStyle() {
        #if canImport(UIKit)
        let style = currentTheme.uiInterfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
        #endif
    }

    private func clearTemporaryOverride() {
        temporaryOverrideTheme = nil
        temporaryOverrideUntil = nil
        defaults.removeObject(forKey: "nightModeTemporaryOverrideTheme")
        defaults.removeObject(forKey: "nightModeTemporaryOverrideUntil")
    }

    private func resolveAppearance(now: Date = Date()) {
        let hasActiveTempOverride: Bool
        if let until = temporaryOverrideUntil, let _ = temporaryOverrideTheme, now < until {
            hasActiveTempOverride = true
        } else {
            hasActiveTempOverride = false
        }
        let automatic = automaticNightModeEnabled
            && eligibleSessionID != nil
            && eligibleSessionID != suppressedSessionID
            && !hasActiveTempOverride
        let theme: AppTheme
        if hasActiveTempOverride, let overrideTheme = temporaryOverrideTheme {
            theme = overrideTheme
        } else {
            theme = automatic ? .night : preferredTheme
        }
        if isAutomaticNightActive != automatic { isAutomaticNightActive = automatic }
        if currentTheme != theme {
            currentTheme = theme
            syncWindowInterfaceStyle()
        }
    }
}

// MARK: - Night Mode for presented content

/// Sheets and full-screen covers are separate presentations, so the Night Mode
/// filter and color scheme on the root view do not reach them. Apply this to the
/// root of each presented view so night use is not interrupted by a full-brightness
/// sheet and Light/Dark toggles stay consistent (DOSETAP-93, DOSETAP-116).
struct NightModePresentation: ViewModifier {
    @ObservedObject private var themeManager = ThemeManager.shared

    func body(content: Content) -> some View {
        content
            .environmentObject(themeManager)
            .environment(\.colorScheme, themeManager.currentTheme.resolvedColorScheme)
            .preferredColorScheme(themeManager.currentTheme.resolvedColorScheme)
            .accentColor(themeManager.currentTheme.accentColor)
            .applyNightModeFilter(themeManager.currentTheme)
    }
}

struct DoseReviewPrimaryAction: ViewModifier {
    @EnvironmentObject private var theme: ThemeManager

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(theme.currentTheme.reviewActionColor)
    }
}

extension View {
    func nightModePresentation() -> some View {
        modifier(NightModePresentation())
    }
}

// MARK: - View Extension for Theme Application
extension View {
    func themedBackground(_ theme: AppTheme) -> some View {
        self.background(theme.backgroundColor.ignoresSafeArea())
    }
    
    func themedForeground(_ theme: AppTheme) -> some View {
        self.foregroundColor(theme.primaryText)
    }
    
    /// Apply Night Mode red filter overlay
    func applyNightModeFilter(_ theme: AppTheme) -> some View {
        // Keep view identity stable when automation changes appearance. A
        // conditional subtree would discard navigation and presented editors.
        self
            .colorMultiply(theme == .night ? Color(red: 1.0, green: 0.4, blue: 0.3) : .white)
            .background((theme == .night ? theme.backgroundColor : .clear).ignoresSafeArea())
    }
}
