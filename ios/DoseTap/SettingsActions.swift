import Foundation
import DoseCore
import os.log
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

private let settingsActionsLog = Logger(subsystem: "com.dosetap.app", category: "SettingsView")

extension SettingsView {
    @MainActor
    func validateNotificationAuthorization() async {
        let status = await SystemAlarmNotificationCenterClient().authorizationStatus()
        if let message = await Self.enableDoseNotifications(status: status, settings: settings,
                                                            alarms: .shared, repository: .shared) {
            notificationPermissionMessage = message
            showingNotificationPermissionAlert = true
        }
    }

    @MainActor
    static func enableDoseNotifications(status: UNAuthorizationStatus, settings: UserSettingsManager,
                                        alarms: AlarmService, repository: SessionRepository) async -> String? {
        guard settings.notificationsEnabled else { return nil }
        let granted: Bool
        switch status {
        case .authorized, .provisional, .ephemeral: granted = true
        case .notDetermined: granted = await alarms.requestPermission()
        case .denied: granted = false
        @unknown default: granted = false
        }
        guard settings.notificationsEnabled else { return nil }
        if granted {
            // Recheck the current night after the prompt. Only notification denial resets this switch.
            let report = await alarms.reconcileSession(repository, reason: .manualRetry)
            let errors = [report.wakeResult, report.reminderResult].compactMap { $0.failure?.code }
            guard settings.notificationsEnabled,
                  errors.contains(.authorizationDenied) || errors.contains(.authorizationRequired) else { return nil }
        }
        settings.notificationsEnabled = false
        return "Allow notifications for DoseTap in iOS Settings to receive Dose 2 reminders."
    }

    func openSystemNotificationSettings() {
        #if canImport(UIKit)
        guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(settingsURL)
        #endif
    }

    func clearAllData() {
        #if DEBUG
        settingsActionsLog.debug("Clearing all data")
        #endif

        guard SessionRepository.shared.clearAllData() else {
            resetErrorMessage = SessionRepository.shared.lastDataResetFailure?.localizedDescription
                ?? "The reset could not be completed. Your session and settings were not reset."
            showingResetError = true
            return
        }
        let resetGeneration = SessionRepository.shared.dataResetGeneration
        let daytimeCleanup = DaytimePromptService.shared.beginDataResetCleanup()
        AlarmService.shared.prepareAlarmsForDataReset()

        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
            UserDefaults.standard.synchronize()
        }

        do { try DiaryPreferences.store().clearPrivateFiles() }
        catch {
            resetErrorMessage = "Your diary was cleared. Some saved preferences could not be deleted. Please retry Clear All Data."
            showingResetError = true
        }
        _ = SettingsStagedExportStorage.cleanupStaleStagedExports(includeInterruptedShares: true)
        Task { _ = await DiagnosticLogger.shared.cleanupStaleExportedArchives() }
        settings.resetToDefaults()
        // Default settings are not evidence of a completed legacy setup.
        UserDefaults.standard.set(false, forKey: SetupWizardService.setupCompletedKey)
        SavedPainPatternStore.shared.reloadFromPreferences()
        sleepPlanStore.resetToDefaults()
        SessionRepository.shared.reload()
        Task { @MainActor in
            await DataResetPresentation.finishCleanup(
                repository: SessionRepository.shared,
                generation: resetGeneration,
                daytimeCleanup: daytimeCleanup,
                verifyAlarms: { await AlarmService.shared.verifyDataResetAlarmCancellation() },
                defaults: .standard
            )
        }

        #if DEBUG
        settingsActionsLog.debug("All data cleared successfully")
        #endif
    }
}
