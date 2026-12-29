import SwiftUI

import Foundation
import Combine
import DoseCore
import os.log

private let settingsManagerLog = Logger(subsystem: "com.dosetap.app", category: "UserSettingsManager")

/// Reusable preferences only. These are never symptom observations until reviewed and saved.
final class SavedPainPatternStore: ObservableObject {
    static let shared = SavedPainPatternStore()
    static let key = "saved_pain_patterns_v1"
    @Published private(set) var entries: [PreSleepLogAnswers.PainEntry] = []
    private(set) var loadError: String?
    private let defaults: UserDefaults
    enum Failure: Error { case unreadablePreferences, writeFailed }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reloadFromPreferences()
    }

    func reloadFromPreferences() {
        loadError = nil
        entries = []
        if let data = defaults.data(forKey: Self.key) {
            do { entries = try JSONDecoder().decode([PreSleepLogAnswers.PainEntry].self, from: data) }
            catch { loadError = "Saved pain patterns could not be read. Your nightly records are unchanged." }
        }
    }

    func remember(_ entry: PreSleepLogAnswers.PainEntry) throws {
        var updated = entries.filter { $0.entryKey != entry.entryKey }
        updated.append(entry)
        try persist(updated.sorted { $0.entryKey < $1.entryKey })
    }

    func forget(_ key: String) throws {
        try persist(entries.filter { $0.entryKey != key })
    }

    private func persist(_ updated: [PreSleepLogAnswers.PainEntry]) throws {
        guard loadError == nil else { throw Failure.unreadablePreferences }
        let data = try JSONEncoder().encode(updated)
        defaults.set(data, forKey: Self.key)
        guard defaults.data(forKey: Self.key) == data else { throw Failure.writeFailed }
        entries = updated
    }
}

// MARK: - Color Hex Extension
extension Color {
    init?(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")
        
        var rgb: UInt64 = 0
        guard Scanner(string: hexSanitized).scanHexInt64(&rgb) else { return nil }
        
        let r, g, b: Double
        switch hexSanitized.count {
        case 6:
            r = Double((rgb & 0xFF0000) >> 16) / 255.0
            g = Double((rgb & 0x00FF00) >> 8) / 255.0
            b = Double(rgb & 0x0000FF) / 255.0
        case 8:
            r = Double((rgb & 0xFF000000) >> 24) / 255.0
            g = Double((rgb & 0x00FF0000) >> 16) / 255.0
            b = Double((rgb & 0x0000FF00) >> 8) / 255.0
        default:
            return nil
        }
        
        self.init(red: r, green: g, blue: b)
    }
    
    /// Convert Color to hex string
    func toHex() -> String? {
        guard let components = UIColor(self).cgColor.components else { return nil }
        
        let r, g, b: CGFloat
        if components.count >= 3 {
            r = components[0]
            g = components[1]
            b = components[2]
        } else {
            // Grayscale
            r = components[0]
            g = components[0]
            b = components[0]
        }
        
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

// MARK: - User Settings Manager
// Shared singleton for persisting user preferences across the app
class UserSettingsManager: ObservableObject {
    static let shared = UserSettingsManager()
    private var settingsCancellables = Set<AnyCancellable>()
    
    // MARK: - Appearance
    @AppStorage("appearance_mode") var appearanceMode: AppearanceMode = .system
    @AppStorage("high_contrast_mode") var highContrastMode: Bool = false
    @AppStorage("reduced_motion") var reducedMotion: Bool = false
    
    /// Returns true if motion should be reduced (either system or user preference)
    /// Use this to conditionally disable animations throughout the app
    var shouldReduceMotion: Bool {
        reducedMotion || UIAccessibility.isReduceMotionEnabled
    }
    
    // MARK: - Dose Timing (XYWAV Specific)
    // Per SSOT: Window 150-240 min, valid targets: 165, 180, 195, 210, 225
    @AppStorage("dose2_reminder_enabled") var dose2ReminderEnabled: Bool = true
    @AppStorage("target_interval_minutes") var targetIntervalMinutes: Int = 165
    @AppStorage("snooze_duration_minutes") var snoozeDurationMinutes: Int = 10
    @AppStorage("max_snoozes") var maxSnoozes: Int = 3

    // MARK: - Session Schedule
    // Minutes since midnight (local time)
    @AppStorage("sleep_start_minutes") var sleepStartMinutes: Int = 21 * 60  // 9:00 PM
    @AppStorage("wake_time_minutes") var wakeTimeMinutes: Int = 7 * 60       // 7:00 AM
    @AppStorage("prep_time_minutes") var prepTimeMinutes: Int = 18 * 60      // 6:00 PM
    @AppStorage("missed_checkin_cutoff_hours") var missedCheckInCutoffHours: Int = 4
    /// UI-only behavior toggle:
    /// when true, after check-in completion and no active session, Tonight/planner points to upcoming night.
    /// when false, Tonight follows storage boundary key (6 PM rollover).
    @AppStorage("planner_use_upcoming_night_after_checkin") var plannerUsesUpcomingNightAfterCheckIn: Bool = true
    
    // MARK: - Undo Settings
    // How long the undo snackbar appears after dose actions (seconds)
    @AppStorage("undo_window_seconds") var undoWindowSeconds: Double = 5.0
    
    // Valid undo window options (seconds)
    let validUndoWindowOptions: [Double] = [3.0, 5.0, 7.0, 10.0]
    
    // MARK: - Medication Settings
    // Which medications the user takes (stored as JSON array of medication IDs)
    @AppStorage("user_medications_json") private var userMedicationsJSON: String = ""
    @AppStorage("default_adderall_dose") var defaultAdderallDose: Int = 10
    @AppStorage("default_adderall_formulation") var defaultAdderallFormulation: String = "ir"
    
    // MARK: - Event Log Cooldowns (in seconds)
    // Shorter = can log same event more frequently
    @AppStorage("cooldown_bathroom") var cooldownBathroom: Int = 30
    @AppStorage("cooldown_water") var cooldownWater: Int = 30
    @AppStorage("cooldown_brief_wake") var cooldownBriefWake: Int = 60
    @AppStorage("cooldown_anxiety") var cooldownAnxiety: Int = 60
    @AppStorage("cooldown_dream") var cooldownDream: Int = 30
    @AppStorage("cooldown_noise") var cooldownNoise: Int = 30
    @AppStorage("cooldown_lights_out") var cooldownLightsOut: Int = 1800  // 30 min
    @AppStorage("cooldown_wake_up") var cooldownWakeUp: Int = 1800       // 30 min
    @AppStorage("cooldown_snack") var cooldownSnack: Int = 300           // 5 min
    @AppStorage("cooldown_heart_racing") var cooldownHeartRacing: Int = 60
    @AppStorage("cooldown_temperature") var cooldownTemperature: Int = 60
    @AppStorage("cooldown_pain") var cooldownPain: Int = 60
    
    // MARK: - Notifications
    @AppStorage("notifications_enabled") var notificationsEnabled: Bool = true
    @AppStorage("critical_alerts_enabled") var criticalAlertsEnabled: Bool = true
    @AppStorage("window_open_alert") var windowOpenAlert: Bool = true
    @AppStorage("fifteen_min_warning") var fifteenMinWarning: Bool = true
    @AppStorage("five_min_warning") var fiveMinWarning: Bool = true
    @AppStorage("haptics_enabled") var hapticsEnabled: Bool = true
    @AppStorage("sound_enabled") var soundEnabled: Bool = true
    
    // MARK: - Integrations
    @AppStorage("healthkit_enabled") var healthKitEnabled: Bool = false {
        didSet { if oldValue != healthKitEnabled { DashboardProviderAccess.shared.invalidate(.health) } }
    }
    @AppStorage("whoop_enabled") var whoopEnabled: Bool = false {
        didSet { if oldValue != whoopEnabled { DashboardProviderAccess.shared.invalidate(.whoop) } }
    }
    
    // MARK: - Privacy
    @AppStorage("analytics_enabled") var analyticsEnabled: Bool = false
    @AppStorage("crash_reports_enabled") var crashReportsEnabled: Bool = true
    
    // MARK: - Diagnostic Logging
    /// Master toggle for diagnostic logging (Tier 1 + Tier 2).
    /// Opt-in by default so saved consent matches onboarding privacy defaults (DOSETAP-127).
    @AppStorage("diagnostic_logging_enabled") var diagnosticLoggingEnabled: Bool = false
    
    /// Enable Tier 2 session context events (pre-sleep, check-in, sleep events)
    /// Tier 1 (safety-critical) is always on when diagnosticLoggingEnabled=true
    @AppStorage("diagnostic_tier2_enabled") var diagnosticTier2Enabled: Bool = true
    
    /// Enable Tier 3 forensic deep inspection (state snapshots, deltas) - future use
    @AppStorage("diagnostic_tier3_enabled") var diagnosticTier3Enabled: Bool = false
    
    // MARK: - QuickLog Panel Customization
    /// One limit shared by Settings and the Tonight grid.
    static let maxQuickLogButtons = 16

    // Stores the list of event types to show in the QuickLog grid (up to 16)
    @AppStorage("quicklog_buttons_json") private var quickLogButtonsJSON: String = ""
    
    // Default QuickLog buttons (8 most common)
    private let defaultQuickLogButtons: [QuickLogButtonConfig] = [
        QuickLogButtonConfig(id: "bathroom", name: "Bathroom", icon: "toilet.fill", colorHex: "#007AFF"),
        QuickLogButtonConfig(id: "water", name: "Water", icon: "drop.fill", colorHex: "#00CED1"),
        QuickLogButtonConfig(id: "lightsOut", name: "Lights Out", icon: "light.max", colorHex: "#5856D6"),
        QuickLogButtonConfig(id: "wakeTemp", name: "Brief Wake", icon: "moon.zzz.fill", colorHex: "#5856D6"),
        QuickLogButtonConfig(id: "anxiety", name: "Anxiety", icon: "brain.head.profile", colorHex: "#AF52DE"),
        QuickLogButtonConfig(id: "noise", name: "Noise", icon: "speaker.wave.3.fill", colorHex: "#FF9500"),
        QuickLogButtonConfig(id: "pain", name: "Pain", icon: "bandage.fill", colorHex: "#FF3B30"),
        QuickLogButtonConfig(id: "dream", name: "Dream", icon: "cloud.moon.fill", colorHex: "#FF2D55")
    ]
    
    // All available event types
    static let allAvailableEvents: [QuickLogButtonConfig] = [
        // Physical
        QuickLogButtonConfig(id: "bathroom", name: "Bathroom", icon: "toilet.fill", colorHex: "#007AFF"),
        QuickLogButtonConfig(id: "water", name: "Water", icon: "drop.fill", colorHex: "#00CED1"),
        QuickLogButtonConfig(id: "snack", name: "Snack", icon: "fork.knife", colorHex: "#34C759"),
        // Nap Tracking
        QuickLogButtonConfig(id: "napStart", name: "Nap Start", icon: "bed.double.fill", colorHex: "#34C759"),
        QuickLogButtonConfig(id: "napEnd", name: "Nap End", icon: "sun.max.fill", colorHex: "#FF9F0A"),
        // Sleep Cycle
        QuickLogButtonConfig(id: "lightsOut", name: "Lights Out", icon: "light.max", colorHex: "#5856D6"),
        QuickLogButtonConfig(id: "wakeTemp", name: "Brief Wake", icon: "moon.zzz.fill", colorHex: "#5856D6"),
        QuickLogButtonConfig(id: "inBed", name: "In Bed", icon: "bed.double.fill", colorHex: "#5856D6"),
        // Mental
        QuickLogButtonConfig(id: "anxiety", name: "Anxiety", icon: "brain.head.profile", colorHex: "#AF52DE"),
        QuickLogButtonConfig(id: "dream", name: "Dream", icon: "cloud.moon.fill", colorHex: "#FF2D55"),
        QuickLogButtonConfig(id: "heartRacing", name: "Heart Racing", icon: "heart.fill", colorHex: "#FF3B30"),
        // Environment
        QuickLogButtonConfig(id: "noise", name: "Noise", icon: "speaker.wave.3.fill", colorHex: "#FF9500"),
        QuickLogButtonConfig(id: "temperature", name: "Temperature", icon: "thermometer.medium", colorHex: "#30B0C7"),
        QuickLogButtonConfig(id: "pain", name: "Pain", icon: "bandage.fill", colorHex: "#FF3B30")
    ]

    private init() {
        normalizePersistedValues()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &settingsCancellables)
    }

    private func normalizePersistedValues() {
        if !validTargetOptions.contains(targetIntervalMinutes) {
            targetIntervalMinutes = 165
        }

        if !validUndoWindowOptions.contains(undoWindowSeconds) {
            undoWindowSeconds = 5.0
        }

        if !adderallDoseOptions.contains(defaultAdderallDose) {
            defaultAdderallDose = 10
        }

        snoozeDurationMinutes = max(1, min(30, snoozeDurationMinutes))
        maxSnoozes = max(0, min(10, maxSnoozes))
        missedCheckInCutoffHours = max(1, min(12, missedCheckInCutoffHours))

        sleepStartMinutes = Self.clampMinutesSinceMidnight(sleepStartMinutes)
        wakeTimeMinutes = Self.clampMinutesSinceMidnight(wakeTimeMinutes)
        prepTimeMinutes = Self.clampMinutesSinceMidnight(prepTimeMinutes)

        cooldownBathroom = Self.clampCooldown(cooldownBathroom)
        cooldownWater = Self.clampCooldown(cooldownWater)
        cooldownBriefWake = Self.clampCooldown(cooldownBriefWake)
        cooldownAnxiety = Self.clampCooldown(cooldownAnxiety)
        cooldownDream = Self.clampCooldown(cooldownDream)
        cooldownNoise = Self.clampCooldown(cooldownNoise)
        cooldownLightsOut = Self.clampCooldown(cooldownLightsOut)
        cooldownWakeUp = Self.clampCooldown(cooldownWakeUp)
        cooldownSnack = Self.clampCooldown(cooldownSnack)
        cooldownHeartRacing = Self.clampCooldown(cooldownHeartRacing)
        cooldownTemperature = Self.clampCooldown(cooldownTemperature)
        cooldownPain = Self.clampCooldown(cooldownPain)
    }

    private static func clampMinutesSinceMidnight(_ minutes: Int) -> Int {
        max(0, min((24 * 60) - 1, minutes))
    }

    private static func clampCooldown(_ seconds: Int) -> Int {
        max(10, min(24 * 60 * 60, seconds))
    }
    
    var quickLogButtons: [QuickLogButtonConfig] {
        get {
            if quickLogButtonsJSON.isEmpty {
                return defaultQuickLogButtons
            }
            guard let data = quickLogButtonsJSON.data(using: .utf8),
                  let buttons = try? JSONDecoder().decode([QuickLogButtonConfig].self, from: data) else {
                return defaultQuickLogButtons
            }
            return buttons
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let json = String(data: data, encoding: .utf8) {
                quickLogButtonsJSON = json
                objectWillChange.send()
            }
        }
    }
    
    func addQuickLogButton(_ button: QuickLogButtonConfig) {
        guard quickLogButtons.count < Self.maxQuickLogButtons else { return }
        guard !quickLogButtons.contains(where: { $0.id == button.id }) else { return }
        var buttons = quickLogButtons
        buttons.append(button)
        quickLogButtons = buttons
    }
    
    func removeQuickLogButton(id: String) {
        var buttons = quickLogButtons
        buttons.removeAll { $0.id == id }
        quickLogButtons = buttons
    }
    
    func moveQuickLogButton(from source: IndexSet, to destination: Int) {
        var buttons = quickLogButtons
        buttons.move(fromOffsets: source, toOffset: destination)
        quickLogButtons = buttons
    }
    
    func resetQuickLogButtons() {
        quickLogButtons = defaultQuickLogButtons
    }

    // Computed: Valid target options per SSOT
    let validTargetOptions: [Int] = [165, 180, 195, 210, 225]
    
    // Computed: Valid cooldown options (in seconds)
    let cooldownOptions: [Int] = [10, 30, 60, 120, 300, 600, 1800, 3600]
    
    // Helper: Format seconds to human readable
    func formatCooldown(_ seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds)s"
        } else if seconds < 3600 {
            return "\(seconds / 60)m"
        } else {
            return "\(seconds / 3600)h"
        }
    }

    // MARK: - Schedule Helpers

    func dateFromMinutes(_ minutes: Int, on date: Date = Date(), timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.startOfDay(for: date)
        let hour = minutes / 60
        let minute = minutes % 60
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    func minutesFromDate(_ date: Date, timeZone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        return max(0, min(23 * 60 + 59, hour * 60 + minute))
    }
    
    // Get cooldown for event name
    func cooldown(for eventName: String) -> TimeInterval {
        let normalized = eventName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "bathroom": return TimeInterval(cooldownBathroom)
        case "water": return TimeInterval(cooldownWater)
        case "brief wake", "brief_wake": return TimeInterval(cooldownBriefWake)
        case "anxiety": return TimeInterval(cooldownAnxiety)
        case "dream": return TimeInterval(cooldownDream)
        case "noise": return TimeInterval(cooldownNoise)
        case "lights out", "lights_out": return TimeInterval(cooldownLightsOut)
        case "wake up", "wake_final", "wake": return TimeInterval(cooldownWakeUp)
        case "snack": return TimeInterval(cooldownSnack)
        case "heart racing", "heart_racing": return TimeInterval(cooldownHeartRacing)
        case "temperature", "temp": return TimeInterval(cooldownTemperature)
        case "pain": return TimeInterval(cooldownPain)
        case "nap start", "nap_start": return 30
        case "nap end", "nap_end": return 30
        default: return 30
        }
    }
    
    // Computed: Color scheme
    var colorScheme: ColorScheme? {
        switch appearanceMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
    
    // MARK: - Medication Management
    
    // Available doses for Adderall (mg)
    let adderallDoseOptions: [Int] = [5, 10, 15, 20, 25, 30]
    
    // Get user's configured medications
    var userMedications: [String] {
        get {
            if userMedicationsJSON.isEmpty {
                return ["adderall_ir"] // Default to Adderall IR
            }
            guard let data = userMedicationsJSON.data(using: .utf8),
                  let meds = try? JSONDecoder().decode([String].self, from: data) else {
                return ["adderall_ir"]
            }
            return meds
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let json = String(data: data, encoding: .utf8) {
                userMedicationsJSON = json
                objectWillChange.send()
            }
        }
    }
    
    func toggleMedication(_ medicationId: String) {
        var meds = userMedications
        if meds.contains(medicationId) {
            meds.removeAll { $0 == medicationId }
        } else {
            meds.append(medicationId)
        }
        userMedications = meds
    }
    
    func hasMedication(_ medicationId: String) -> Bool {
        userMedications.contains(medicationId)
    }
}

// MARK: - Appearance Mode
enum AppearanceMode: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"
    
    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }
}

// MARK: - QuickLog Button Configuration
struct QuickLogButtonConfig: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let icon: String
    let colorHex: String
    
    var color: Color {
        Color(hex: colorHex) ?? .gray
    }
}

// MARK: - Sleep Plan Store (Typical Week)
@MainActor
final class SleepPlanStore: ObservableObject {
    static let shared = SleepPlanStore(repository: .shared)
    
    @Published private(set) var schedule: TypicalWeekSchedule
    @Published private(set) var settings: SleepPlanSettings
    @Published private var tonightOverrides: [String: Date] = [:] {
        didSet { persistOverrides() }
    }
    
    private let defaults: UserDefaults
    private let repository: SessionRepository?
    private var repositoryObserver: AnyCancellable?
    @Published private(set) var scheduleTimeZone: TimeZone?
    @Published private(set) var scheduleLoadFailed = false
    private let scheduleKey = "sleepPlan.schedule.v1"
    private let settingsKey = "sleepPlan.settings.v1"
    private let overridesKey = "sleepPlan.tonightOverrides.v1"
    private var defaultsObserver: AnyCancellable?
    
    init(userDefaults: UserDefaults = .standard, repository: SessionRepository? = nil) {
        self.defaults = userDefaults
        self.repository = repository
        self.schedule = Self.loadSchedule(defaults: userDefaults)
        self.settings = Self.loadSettings(defaults: userDefaults)
        if let data = userDefaults.data(forKey: overridesKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            self.tonightOverrides = saved
        }
        reloadFromDefaultsIfNeeded()
        observeDefaultsChanges()
        repositoryObserver = repository?.sessionDidChange.sink { [weak self] in
            self?.reloadFromDefaultsIfNeeded()
        }
    }

    private func persistOverrides() {
        if let data = try? JSONEncoder().encode(tonightOverrides) {
            defaults.set(data, forKey: overridesKey)
        }
    }
    
    private static func loadSchedule(defaults: UserDefaults) -> TypicalWeekSchedule {
        if let data = defaults.data(forKey: "sleepPlan.schedule.v1"),
           let decoded = try? JSONDecoder().decode(TypicalWeekSchedule.self, from: data) {
            return decoded
        }
        return TypicalWeekSchedule()
    }
    
    private static func loadSettings(defaults: UserDefaults) -> SleepPlanSettings {
        if let data = defaults.data(forKey: "sleepPlan.settings.v1"),
           let decoded = try? JSONDecoder().decode(SleepPlanSettings.self, from: data) {
            return decoded
        }
        return .default
    }
    
    private func persistSchedule() {
        if let repository {
            do {
                var plan = try repository.workWakeSchedule()
                if plan.weeklySchedule == nil && plan.workingWeekdays == nil { plan.timeZoneIdentifier = TimeZone.current.identifier }
                plan.weeklySchedule = schedule
                if !repository.saveWorkWakeSchedule(plan).isCommitted { reloadFromDefaultsIfNeeded() }
            } catch { reloadFromDefaultsIfNeeded() }
            return
        }
        if let data = try? JSONEncoder().encode(schedule) {
            defaults.set(data, forKey: scheduleKey)
        }
    }
    
    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: settingsKey)
        }
    }

    private func observeDefaultsChanges() {
        defaultsObserver = NotificationCenter.default.publisher(
            for: UserDefaults.didChangeNotification,
            object: defaults
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            self?.reloadFromDefaultsIfNeeded()
        }
    }

    private func reloadFromDefaultsIfNeeded() {
        let latestSchedule: TypicalWeekSchedule
        if let repository {
            do {
                let plan = try repository.workWakeSchedule()
                latestSchedule = plan.weeklySchedule ?? Self.loadSchedule(defaults: defaults)
                let newZone = plan.weeklySchedule == nil ? nil : TimeZone(identifier: plan.timeZoneIdentifier)
                if scheduleTimeZone != newZone { scheduleTimeZone = newZone }
                if scheduleLoadFailed { scheduleLoadFailed = false }
            } catch {
                if !scheduleLoadFailed { scheduleLoadFailed = true }
                // A failed canonical read must not revive obsolete preference deadlines.
                latestSchedule = TypicalWeekSchedule(entries: (1...7).map {
                    TypicalWeekEntry(weekdayIndex: $0, wakeByHour: 0, wakeByMinute: 0, enabled: false)
                })
            }
        } else { latestSchedule = Self.loadSchedule(defaults: defaults) }
        let latestSettings = Self.loadSettings(defaults: defaults)

        if latestSchedule != schedule {
            schedule = latestSchedule
        }
        if latestSettings != settings {
            settings = latestSettings
        }
    }
    
    func updateEntry(weekday: Int, wakeTime: Date, enabled: Bool) {
        var entries = schedule.entries
        let calendar = Calendar.current
        let comps = calendar.dateComponents([.hour, .minute], from: wakeTime)
        let hour = comps.hour ?? 7
        let minute = comps.minute ?? 30
        
        if let idx = entries.firstIndex(where: { $0.weekdayIndex == weekday }) {
            entries[idx].wakeByHour = hour
            entries[idx].wakeByMinute = minute
            entries[idx].enabled = enabled
        } else {
            entries.append(TypicalWeekEntry(weekdayIndex: weekday, wakeByHour: hour, wakeByMinute: minute, enabled: enabled))
        }
        schedule = TypicalWeekSchedule(entries: entries.sorted { $0.weekdayIndex < $1.weekdayIndex })
        persistSchedule()
    }

    /// Apply a two-profile weekly template (workdays vs off days).
    /// - Parameters:
    ///   - workdays: Calendar weekday indexes (1 = Sunday ... 7 = Saturday) treated as workdays.
    ///   - workdayWake: Wake time to apply to selected workdays.
    ///   - offdayWake: Wake time to apply to non-workdays.
    ///   - offdaysEnabled: Whether non-workdays are enabled in the planner schedule.
    func applyWorkWeekTemplate(
        workdays: Set<Int>,
        workdayWake: Date,
        offdayWake: Date,
        offdaysEnabled: Bool = true
    ) {
        let calendar = Calendar.current
        let normalizedWorkdays = Set(workdays.filter { (1...7).contains($0) })

        let workComps = calendar.dateComponents([.hour, .minute], from: workdayWake)
        let offComps = calendar.dateComponents([.hour, .minute], from: offdayWake)
        let workHour = workComps.hour ?? 7
        let workMinute = workComps.minute ?? 30
        let offHour = offComps.hour ?? 8
        let offMinute = offComps.minute ?? 30

        let entries: [TypicalWeekEntry] = (1...7).map { weekday in
            if normalizedWorkdays.contains(weekday) {
                return TypicalWeekEntry(
                    weekdayIndex: weekday,
                    wakeByHour: workHour,
                    wakeByMinute: workMinute,
                    enabled: true
                )
            }
            return TypicalWeekEntry(
                weekdayIndex: weekday,
                wakeByHour: offHour,
                wakeByMinute: offMinute,
                enabled: offdaysEnabled
            )
        }

        schedule = TypicalWeekSchedule(entries: entries)
        persistSchedule()
    }
    
    func updateSettings(targetSleepMinutes: Int? = nil, sleepLatencyMinutes: Int? = nil, windDownMinutes: Int? = nil) {
        var updated = settings
        if let targetSleepMinutes { updated.targetSleepMinutes = targetSleepMinutes }
        if let sleepLatencyMinutes { updated.sleepLatencyMinutes = sleepLatencyMinutes }
        if let windDownMinutes { updated.windDownMinutes = windDownMinutes }
        settings = updated
        persistSettings()
    }
    
    func setTonightOverride(sessionKey: String, wakeBy: Date?) {
        tonightOverrides[sessionKey] = wakeBy
    }
    
    func overrideForSession(_ sessionKey: String) -> Date? {
        tonightOverrides[sessionKey]
    }
    
    func clearObsoleteOverrides(currentSessionKey: String) {
        tonightOverrides = tonightOverrides.filter { $0.key == currentSessionKey }
    }
    
    func wakeByDate(for sessionKey: String, tz: TimeZone = .current) -> Date? {
        if let override = tonightOverrides[sessionKey] {
            return override
        }
        return scheduledWakeByDate(for: sessionKey, tz: tz)
    }
    
    func scheduledWakeByDate(for sessionKey: String, tz: TimeZone = .current) -> Date? {
        SleepPlanCalculator.wakeByDateTime(forActiveSessionKey: sessionKey, schedule: schedule, tz: scheduleTimeZone ?? tz)
    }

    /// An editable suggestion only; never a deadline until explicitly enabled.
    func wakeEditorDate(for sessionKey: String, tz: TimeZone = .current) -> Date? {
        var editable = schedule
        editable.entries = editable.entries.map { var entry = $0; entry.enabled = true; return entry }
        return SleepPlanCalculator.wakeByDateTime(forActiveSessionKey: sessionKey, schedule: editable, tz: scheduleTimeZone ?? tz)
    }

    func wakeExportContext(for sessionKey: String, tz: TimeZone = .current) -> (wakeDate: Date, minutesAfterMidnight: Int, dayType: String)? {
        guard let wake = wakeByDate(for: sessionKey, tz: tz) else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = scheduleTimeZone ?? tz
        let minutes = calendar.component(.hour, from: wake) * 60 + calendar.component(.minute, from: wake)
        if overrideForSession(sessionKey) != nil { return (wake, minutes, "one_night_override") }
        let times = Set(schedule.entries.filter(\.enabled).map { $0.wakeByHour * 60 + $0.wakeByMinute }).sorted()
        let type: String
        if times.count >= 2, let first = times.first, let last = times.last {
            type = minutes <= Int((Double(first + last) / 2).rounded()) ? "worklike" : "offlike"
        } else { type = "uniform" }
        return (wake, minutes, type)
    }

    func plan(for sessionKey: String, now: Date = Date(), tz: TimeZone = .current) -> (wakeBy: Date, recommendedInBed: Date, windDown: Date, expectedSleepMinutes: Double)? {
        guard let wake = wakeByDate(for: sessionKey, tz: tz) else { return nil }
        let inBed = SleepPlanCalculator.recommendedInBedTime(wakeBy: wake, settings: settings)
        let wind = SleepPlanCalculator.windDownStart(recommendedInBed: inBed, settings: settings)
        let expected = SleepPlanCalculator.expectedSleepIfInBedNow(now: now, wakeBy: wake, settings: settings)
        return (wake, inBed, wind, expected)
    }
    
    /// Reset SleepPlanStore to defaults
    func resetToDefaults() {
        settings = SleepPlanSettings()
        tonightOverrides.removeAll()
        schedule = TypicalWeekSchedule()
        persistSettings()
        persistSchedule()
        #if DEBUG
        settingsManagerLog.debug("SleepPlanStore reset to defaults")
        #endif
    }
}

// MARK: - UserSettingsManager Reset Extension
extension UserSettingsManager {
    /// Reset all user settings to defaults
    func resetToDefaults() {
        // Appearance
        appearanceMode = .system
        highContrastMode = false
        reducedMotion = false
        
        // Dose timing
        targetIntervalMinutes = 165
        dose2ReminderEnabled = true
        snoozeDurationMinutes = 10
        maxSnoozes = 3

        // Session schedule
        sleepStartMinutes = 21 * 60
        wakeTimeMinutes = 7 * 60
        prepTimeMinutes = 18 * 60
        missedCheckInCutoffHours = 4
        plannerUsesUpcomingNightAfterCheckIn = true
        
        // Undo
        undoWindowSeconds = 5.0
        
        // Medications
        userMedicationsJSON = ""
        defaultAdderallDose = 10
        defaultAdderallFormulation = "ir"
        
        // Cooldowns
        cooldownBathroom = 30
        cooldownWater = 30
        cooldownBriefWake = 60
        cooldownAnxiety = 60
        cooldownDream = 30
        cooldownNoise = 30
        cooldownLightsOut = 1800
        cooldownWakeUp = 1800
        cooldownSnack = 300
        cooldownHeartRacing = 60
        cooldownTemperature = 60
        cooldownPain = 60
        
        // QuickLog buttons - reset to defaults
        quickLogButtonsJSON = ""
        
        // Integrations
        healthKitEnabled = false
        whoopEnabled = false
        
        // Privacy
        analyticsEnabled = false
        crashReportsEnabled = true
        
        #if DEBUG
        settingsManagerLog.debug("UserSettingsManager reset to defaults")
        #endif
    }
}
