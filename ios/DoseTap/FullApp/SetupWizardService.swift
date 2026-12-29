import SwiftUI
import Combine
import DoseCore
import UserNotifications
import os.log

private let setupLogger = Logger(subsystem: "com.dosetap.app", category: "SetupWizard")

// MARK: - Setup Wizard Models

struct UserConfig: Codable {
    var schemaVersion: Int = 1
    var setupCompleted: Bool = false
    var setupCompletedAt: Date?
    
    var sleepSchedule: SleepScheduleConfig = SleepScheduleConfig()
    var medicationProfile: WizardMedicationConfig = WizardMedicationConfig()
    var doseWindow: DoseWindowConfig = DoseWindowConfig()
    var notifications: NotificationConfig = NotificationConfig()
    var privacy: PrivacyConfig = PrivacyConfig()
}

struct SleepScheduleConfig: Codable {
    var usualBedtime: Date = Calendar.current.date(from: DateComponents(hour: 1, minute: 0)) ?? Date()
    var usualWakeTime: Date = Calendar.current.date(from: DateComponents(hour: 6, minute: 30)) ?? Date()
    var timezone: String = TimeZone.current.identifier
    var varyBedtime: Bool = true
}

struct WizardMedicationConfig: Codable {
    var medicationName: String = "XYWAV"
    // Retain legacy values on decode. New setup stores supply separately, only after confirmation.
    var doseMgDose1: Int?
    var doseMgDose2: Int?
    var dosesPerBottle: Int?
    var bottleMgTotal: Int?
}

struct DoseWindowConfig: Codable {
    var minMinutes: Int = 150  // Core invariant - not user configurable
    var maxMinutes: Int = 240  // Core invariant - not user configurable
    var nearWindowThreshold: Int = 15  // Snooze disabled threshold
    
    var defaultTargetMinutes: Int = 165
    var snoozeStepMinutes: Int = 10
    var maxSnoozes: Int = 3
    var undoWindowSeconds: Int = 5  // Per SSOT: 5s default, range 3-10s
}

struct NotificationConfig: Codable {
    var autoSnoozeEnabled: Bool = true
    var notificationSound: String = "default"
    var focusModeOverride: Bool = false
    var notificationsAuthorized: Bool = false
    var criticalAlertsAuthorized: Bool = false
    var acknowledgedNotificationRisk: Bool = false
}

struct PrivacyConfig: Codable {
    var dataRetentionDays: Int = 365
    var analyticsEnabled: Bool = false
}

// MARK: - Setup Wizard Service

@MainActor
class SetupWizardService: ObservableObject {
    static let setupCompletedKey = "setup_completed_v2"
    @Published var userConfig = UserConfig() {
        didSet {
            // Keep validation state in sync with user edits so button disabled/enabled
            // state updates immediately while typing/toggling controls.
            validateCurrentStep()
        }
    }
    @Published var currentStep: Int = 1 {
        didSet {
            validateCurrentStep()
        }
    }
    @Published var isLoading = false
    @Published var validationErrors: [String] = []
    @Published var validationWarnings: [String] = []
    
    private let maxSteps = 5
    
    var canProceed: Bool {
        validationErrors.isEmpty && !isLoading
    }
    
    var canGoBack: Bool {
        currentStep > 1
    }
    
    func validateCurrentStep() {
        validationErrors.removeAll()
        validationWarnings.removeAll()
        
        switch currentStep {
        case 1: validateSleepSchedule()
        case 2: validateMedicationProfile()
        case 3: validateDoseWindow()
        case 4: validateNotifications()
        case 5: validatePrivacy()
        default: break
        }
    }
    
    private func validateSleepSchedule() {
        let bedtime = userConfig.sleepSchedule.usualBedtime
        let wakeTime = userConfig.sleepSchedule.usualWakeTime
        
        // Calculate time difference accounting for overnight sleep
        let calendar = Calendar.current
        let bedHour = calendar.component(.hour, from: bedtime)
        let wakeHour = calendar.component(.hour, from: wakeTime)
        
        let sleepDuration: Int
        if wakeHour >= bedHour {
            sleepDuration = wakeHour - bedHour
        } else {
            sleepDuration = (24 - bedHour) + wakeHour
        }
        
        if sleepDuration < 4 {
            validationErrors.append("Sleep duration must be at least 4 hours")
        }
        
        if sleepDuration > 12 {
            validationWarnings.append("Sleep duration seems unusually long (>12 hours)")
        }
    }
    
    private func validateMedicationProfile() {
        if userConfig.medicationProfile.medicationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            validationErrors.append("Medication name is required")
        }
    }
    
    private func validateDoseWindow() {
        let validTargets = UserSettingsManager.shared.validTargetOptions
        let target = userConfig.doseWindow.defaultTargetMinutes
        
        if !validTargets.contains(target) {
            validationErrors.append("Target interval must be one of \(validTargets.map(String.init).joined(separator: ", ")) minutes")
        }
        
        if userConfig.doseWindow.maxSnoozes < 1 || userConfig.doseWindow.maxSnoozes > 3 {
            validationErrors.append("Max snoozes must be between 1 and 3")
        }
    }
    
    private func validateNotifications() {
        if !userConfig.notifications.notificationsAuthorized && !userConfig.notifications.acknowledgedNotificationRisk {
            validationErrors.append("Grant notifications or acknowledge the no-reminder risk to continue")
        }
    }
    
    private func validatePrivacy() {
        // No validation required for privacy settings
        // All options are valid choices
    }
    
    func nextStep() {
        validateCurrentStep()
        guard canProceed else { return }
        
        if currentStep < maxSteps {
            currentStep += 1
            validateCurrentStep()
        } else {
            completeSetup()
        }
    }
    
    func previousStep() {
        guard canGoBack else { return }
        currentStep -= 1
        validateCurrentStep()
    }
    
    private func saveLegacyConfiguration() throws {
        #if !DOSETAP_IPHONE_ONLY
        let data = try JSONEncoder().encode(userConfig)
        UserDefaults.standard.set(data, forKey: "DoseTapUserConfig")
        #endif
    }

    func completeSetup() {
        isLoading = true
        
        Task {
            do {
                // Save configuration
                userConfig.setupCompleted = true
                userConfig.setupCompletedAt = Date()
                
                // Apply the live settings below. Only the developer edition retains the legacy wizard blob.
                try saveLegacyConfiguration()
                UserDefaults.standard.set(true, forKey: Self.setupCompletedKey)
                UserDefaults.standard.set(userConfig.setupCompletedAt, forKey: "setup_completed_at")

                // Apply setup values to active app settings so install flow has immediate effect.
                await MainActor.run {
                    applyConfigToAppSettings()
                }
                
                // Schedule initial notifications if authorized
                if userConfig.notifications.notificationsAuthorized {
                    await scheduleInitialNotifications()
                }
                
                await MainActor.run {
                    isLoading = false
                    // Setup complete - will trigger navigation to main app
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    validationErrors.append("Failed to save configuration: \(error.localizedDescription)")
                }
            }
        }
    }

    private func applyConfigToAppSettings() {
        let settings = UserSettingsManager.shared
        let calendar = Calendar.current

        settings.sleepStartMinutes = minutesSinceMidnight(userConfig.sleepSchedule.usualBedtime, calendar: calendar)
        settings.wakeTimeMinutes = minutesSinceMidnight(userConfig.sleepSchedule.usualWakeTime, calendar: calendar)
        let validTargets = settings.validTargetOptions
        settings.targetIntervalMinutes = validTargets.contains(userConfig.doseWindow.defaultTargetMinutes)
            ? userConfig.doseWindow.defaultTargetMinutes
            : 165
        settings.snoozeDurationMinutes = userConfig.doseWindow.snoozeStepMinutes
        settings.maxSnoozes = max(1, min(3, userConfig.doseWindow.maxSnoozes))
        settings.undoWindowSeconds = Double(userConfig.doseWindow.undoWindowSeconds)

        settings.notificationsEnabled = userConfig.notifications.notificationsAuthorized
        settings.analyticsEnabled = userConfig.privacy.analyticsEnabled
        settings.diagnosticLoggingEnabled = userConfig.privacy.analyticsEnabled
        let diagnosticsEnabled = userConfig.privacy.analyticsEnabled
        let tier2Enabled = settings.diagnosticTier2Enabled
        let tier3Enabled = settings.diagnosticTier3Enabled
        Task {
            await DiagnosticLogger.shared.updateSettings(
                isEnabled: diagnosticsEnabled,
                tier2Enabled: tier2Enabled,
                tier3Enabled: tier3Enabled
            )
        }
    }

    private func minutesSinceMidnight(_ date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        return max(0, min(23 * 60 + 59, hour * 60 + minute))
    }
    
    private func scheduleInitialNotifications() async {
        // Dose 2 reminders are scheduled per treatment night after Dose 1 is recorded.
        setupLogger.info("Notification permissions saved; reminders schedule after Dose 1")
    }
    
    func requestNotificationPermissions() async {
        isLoading = true
        
        do {
            let center = UNUserNotificationCenter.current()
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            
            await MainActor.run {
                userConfig.notifications.notificationsAuthorized = granted
                userConfig.notifications.focusModeOverride = false
                userConfig.notifications.criticalAlertsAuthorized = false
                isLoading = false
                validateCurrentStep()
            }
        } catch {
            await MainActor.run {
                validationErrors.append("Failed to request notification permissions: \(error.localizedDescription)")
                isLoading = false
            }
        }
    }
}
