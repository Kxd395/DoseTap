// DoseTapApp_Simple.swift
import SwiftUI
import DoseCore
import os.log

private let appLifecycleLog = Logger(subsystem: "com.dosetap.app", category: "DoseTapApp")

#if targetEnvironment(simulator)
private enum ReleaseArtifactSmokeMarker {
    static let launchArgument = "--release-artifact-smoke"
    static let fileName = "release-artifact-first-ui-v1.txt"

    static func recordIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains(launchArgument),
              let documentsURL = FileManager.default.urls(
                for: .documentDirectory,
                in: .userDomainMask
              ).first else {
            return
        }

        do {
            try Data("first-ui-v1\n".utf8).write(
                to: documentsURL.appendingPathComponent(fileName),
                options: .atomic
            )
        } catch {
            appLifecycleLog.error(
                "Release artifact smoke marker failed: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}
#endif

@main
struct DoseTapApp: App {
    @UIApplicationDelegateAdaptor(DoseTapAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var urlRouter = URLRouter.shared
    @StateObject private var settings = UserSettingsManager.shared
    @StateObject private var themeManager = ThemeManager.shared
    @AppStorage(SetupWizardService.setupCompletedKey) private var isSetupComplete: Bool = false
    @AppStorage(DataResetPresentation.warningKey) private var resetCleanupWarning = ""
    @AppStorage(DiaryRecoveryNotice.key) private var missingPreviousDiary = false
    @State private var reviewingRecovery = false

    private var container: AppContainer { appDelegate.container }
    
    /// Track when app went to background for duration logging
    @State private var backgroundedAt: Date?
    
    /// Track previous timezone for change detection
    @State private var lastKnownTimezone: TimeZone = TimeZone.current
    @State private var didRunPostSetupBootstrap = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var alarmFixtureReady = false
    #endif
    
    init() {
        #if DEBUG
        appLifecycleLog.debug("App initialized (simplified)")
        #endif
        Self.migrateSetupStateIfNeeded()
        DiaryPreferences.store().protectLegacyData()
        _ = SettingsStagedExportStorage.cleanupStaleStagedExports(includeInterruptedShares: true)
        Task { _ = await DiagnosticLogger.shared.cleanupStaleExportedArchives() }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--uitesting-reset-cleanup-warning") {
            UserDefaults.standard.set(true, forKey: SetupWizardService.setupCompletedKey)
            UserDefaults.standard.removeObject(forKey: DataResetPresentation.warningKey)
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-bottle-tracking-reset") {
            try? SessionRepository.shared.saveSupply(SupplyBackup())
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-dose1-review-reset") {
            UserSettingsManager.shared.targetIntervalMinutes = 165
            UserSettingsManager.shared.dose2ReminderEnabled = true
            UserSettingsManager.shared.notificationsEnabled = false
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-dose1-review-failure") {
            SessionRepository.shared.prepareDose1ReviewWriteFailureUITest()
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-auto-night-reset") {
            let repository = SessionRepository.shared
            repository.clearTonight()
            let now = Date()
            let calendar = Calendar.current
            let minutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
            UserSettingsManager.shared.prepTimeMinutes = (minutes + 1439) % 1440
            UserSettingsManager.shared.wakeTimeMinutes = (minutes + 60) % 1440
            UserSettingsManager.shared.soundEnabled = false
            // A previous wake-boundary UI test may have persisted an expired override.
            SleepPlanStore.shared.setTonightOverride(sessionKey: repository.currentSessionKey, wakeBy: nil)
            // Use the recurring schedule: Tonight prunes dated overrides for
            // non-active nights before the UI records its first dose.
            for weekday in 1...7 {
                SleepPlanStore.shared.updateEntry(weekday: weekday, wakeTime: now.addingTimeInterval(3600), enabled: true)
            }
            ThemeManager.shared.automaticNightModeEnabled = true
            ThemeManager.shared.applyTheme(.dark)
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-auto-night-wake"),
           let key = SessionRepository.shared.activeSessionDate {
            SleepPlanStore.shared.setTonightOverride(sessionKey: key, wakeBy: Date().addingTimeInterval(15))
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-layout") {
            SessionRepository.shared.clearTonight()
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-expired-session") {
            UserDefaults.standard.set(true, forKey: SetupWizardService.setupCompletedKey)
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-history-reset") {
            SessionRepository.shared.deleteSession(sessionDate: "2020-01-14")
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-work-warning")
            || ProcessInfo.processInfo.arguments.contains("--uitesting-dose2-confirmation") {
            UserDefaults.standard.set(true, forKey: SetupWizardService.setupCompletedKey)
            UserSettingsManager.shared.targetIntervalMinutes = 165
            UserSettingsManager.shared.soundEnabled = false
            let repository = SessionRepository.shared
            let args = ProcessInfo.processInfo.arguments
            repository.prepareWorkWarningUITestSession(
                working: args.contains("--uitesting-work-warning"),
                elapsedMinutes: args.contains("--uitesting-just-open-dose2") ? 155 :
                    (args.contains("--uitesting-late-dose2") ? 255 : (args.contains("--uitesting-early-dose2") ? 105 : 180))
            )
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-alarm-ringing") {
            UserSettingsManager.shared.soundEnabled = false
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-durable-log") {
            SessionRepository.shared.prepareDurableLogUITest(medication: ProcessInfo.processInfo.arguments.contains("--uitesting-medication-save"))
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-quick-log-waiting") {
            SessionRepository.shared.prepareQuickLogWaitingUITestSession()
        }
        #endif


        #if !DOSETAP_IPHONE_ONLY
        AutoExportService.shared.registerBackgroundTask()
        #endif
        
        // Apply saved diagnostic consent BEFORE pruning or emitting launch logs (DOSETAP-127)
        Task { @MainActor in
            let settings = UserSettingsManager.shared
            await DiagnosticLogger.shared.updateSettings(
                isEnabled: settings.diagnosticLoggingEnabled,
                tier2Enabled: settings.diagnosticTier2Enabled,
                tier3Enabled: settings.diagnosticTier3Enabled
            )
            _ = await DiagnosticLogger.shared.pruneOldSessions()
            let sessionId = SessionRepository.shared.currentSessionIdString()
            await DiagnosticLogger.shared.logAppLaunched(sessionId: sessionId)
        }
        
        // Register for significant time change notifications
        NotificationCenter.default.addObserver(
            forName: UIApplication.significantTimeChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Self.handleSignificantTimeChangeStatic()
        }
    }
    
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                if !resetCleanupWarning.isEmpty {
                    DataResetWarningView(message: resetCleanupWarning) {
                        resetCleanupWarning = ""
                    }
                }
                if isSetupComplete {
                    if missingPreviousDiary {
                        Button { reviewingRecovery = true } label: {
                            Label("Previous diary missing. Review recovery options", systemImage: "externaldrive.badge.questionmark")
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.horizontal)
                        }
                        .accessibilityIdentifier("review-missing-diary")
                        .sheet(isPresented: $reviewingRecovery) {
                            NavigationStack {
                                DataManagementView()
                                    .environment(\.appContainer, container)
                                    .toolbar {
                                        ToolbarItem(placement: .cancellationAction) {
                                            Button("Close") { reviewingRecovery = false }
                                        }
                                    }
                            }
                            .nightModePresentation()
                        }
                    }
                    ContentView()
                        .environmentObject(urlRouter)
                        .environmentObject(container)
                        .environmentObject(container.settings)
                        .environmentObject(container.sessionRepository)
                        .environmentObject(container.alarmService)
                        .environment(\.appContainer, container)
                        .onOpenURL { url in
                            // Handle deep links
                            let handled = urlRouter.handle(url)
                            #if DEBUG
                            appLifecycleLog.debug("URL handled: \(handled, privacy: .public)")
                            #endif
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                            let currentTz = TimeZone.current
                            if currentTz.identifier != lastKnownTimezone.identifier {
                                logTimezoneChange(from: lastKnownTimezone, to: currentTz)
                                lastKnownTimezone = currentTz
                                Task {
                                    await container.alarmService.reconcileSession(
                                        container.sessionRepository, reason: .timeZoneChange,
                                        forceReschedule: true
                                    )
                                }
                            }
                        }
                        .onChange(of: scenePhase) { newPhase in
                            handleScenePhaseChange(newPhase)
                        }
                        .task {
                            await runPostSetupBootstrapTasksIfNeeded()
                        }
                        #if DEBUG && targetEnvironment(simulator)
                        .overlay(alignment: .bottom) {
                            if alarmFixtureReady && scenePhase == .active {
                                Button("Simulate Dose 2 alarm") {
                                    alarmFixtureReady = false
                                    container.alarmService.startRinging()
                                }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("uitest-start-dose2-alarm")
                            }
                        }
                        #endif
                } else {
                    SetupWizardView(isSetupComplete: $isSetupComplete)
                        .environment(\.colorScheme, themeManager.currentTheme.resolvedColorScheme)
                        .preferredColorScheme(themeManager.currentTheme.resolvedColorScheme)
                        .accentColor(themeManager.currentTheme.accentColor)
                        .background(themeManager.currentTheme.backgroundColor.ignoresSafeArea())
                        .applyNightModeFilter(themeManager.currentTheme)
                        .onAppear { themeManager.syncWindowInterfaceStyle() }
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--uitesting-medication-save"))) {
                MedicationPickerView()
            }
            .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--uitesting-sleep-naps"))) {
                SleepNapsFixtureView()
            }
            .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--uitesting-dose-sleep"))) {
                ReviewedDoseSleepFixtureView()
            }
            .sheet(isPresented: .constant(ProcessInfo.processInfo.arguments.contains("--uitesting")
                && ProcessInfo.processInfo.arguments.contains("--uitesting-daytime-sleep-reasons"))) {
                NavigationStack {
                    Form {
                        DaytimeSleepEvidenceSection(reasons: [
                            .init(kind: .activeDoseSession, startedAt: Date(timeIntervalSince1970: 1_700_000_000)),
                            .init(kind: .nap, startedAt: Date(timeIntervalSince1970: 1_700_003_600)),
                            .init(kind: .mainSleep, startedAt: Date(timeIntervalSince1970: 1_700_007_200))
                        ], checkedAt: Date(timeIntervalSince1970: 1_700_086_400))
                    }
                    .navigationTitle("Saved sleep evidence")
                }
            }
            #endif
            .modifier(DaytimePromptPresentation())
            .onReceive(container.sessionRepository.sessionDidChange) { _ in
                Task { await DaytimePromptService.shared.reconcile() }
            }
            .onAppear {
                #if targetEnvironment(simulator)
                ReleaseArtifactSmokeMarker.recordIfRequested()
                #endif
                Task { await SupplyReminderService.shared.reconcile(); await DaytimePromptService.shared.reconcile() }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { Task { await SupplyReminderService.shared.reconcile(); await DaytimePromptService.shared.reconcile() } }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                Task { await SupplyReminderService.shared.reconcile(); await DaytimePromptService.shared.reconcile() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                Task { await SupplyReminderService.shared.reconcile(); await DaytimePromptService.shared.reconcile() }
            }
            .onChange(of: isSetupComplete) { completed in
                if completed {
                    Task {
                        await runPostSetupBootstrapTasksIfNeeded()
                    }
                }
            }
        }
    }
    
    // MARK: - App Lifecycle Logging
    
    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        let sessionId = SessionRepository.shared.currentSessionIdString()
        
        switch newPhase {
        case .active:
            // Calculate background duration
            let backgroundDuration: Int?
            if let bg = backgroundedAt {
                backgroundDuration = Int(Date().timeIntervalSince(bg))
            } else {
                backgroundDuration = nil
            }
            backgroundedAt = nil
            
            // Log foregrounded
            Task {
                await DiagnosticLogger.shared.logAppForegrounded(
                    sessionId: sessionId,
                    backgroundDurationSeconds: backgroundDuration
                )
            }
            
            // If the wake alarm time passed while backgrounded, ring now
            AlarmService.shared.checkForDueAlarm()

            Task {
                await container.alarmService.reconcileSession(
                    container.sessionRepository, reason: .appActive
                )
            }
            
            // Check for timezone changes while backgrounded
            let currentTz = TimeZone.current
            if currentTz.identifier != lastKnownTimezone.identifier {
                logTimezoneChange(from: lastKnownTimezone, to: currentTz)
                lastKnownTimezone = currentTz
            }
            
        case .background:
            if container.sessionRepository.dose1Time == nil { urlRouter.dose1Review = nil }
            container.doseCoordinator.cancelDose1Review()
            container.doseCoordinator.cancelDose2Confirmation()
            backgroundedAt = Date()
            Task {
                await DiagnosticLogger.shared.logAppBackgrounded(sessionId: sessionId)
            }
            AlarmService.shared.stopRinging(acknowledge: false)

        case .inactive:
            if container.sessionRepository.dose1Time == nil { urlRouter.dose1Review = nil }
            container.doseCoordinator.cancelDose1Review()
            container.doseCoordinator.cancelDose2Confirmation()
            // Transitional state, don't log
            break
            
        @unknown default:
            break
        }
    }
    
    private func handleTimezoneChange() {
        let currentTz = TimeZone.current
        if currentTz.identifier != lastKnownTimezone.identifier {
            logTimezoneChange(from: lastKnownTimezone, to: currentTz)
            lastKnownTimezone = currentTz
        }
    }

    private func logTimezoneChange(from oldTz: TimeZone, to newTz: TimeZone) {
        Self.logTimezoneChangeStatic(from: oldTz, to: newTz)
    }
    
    private static func logTimezoneChangeStatic(from oldTz: TimeZone, to newTz: TimeZone) {
        let sessionId = SessionRepository.shared.currentSessionIdString()
        Task {
            await DiagnosticLogger.shared.logTimezoneChanged(
                sessionId: sessionId,
                previousTimezone: oldTz.identifier,
                newTimezone: newTz.identifier,
                previousOffset: oldTz.secondsFromGMT() / 60,
                newOffset: newTz.secondsFromGMT() / 60
            )
        }
        #if DEBUG
        appLifecycleLog.debug("Timezone changed: \(oldTz.identifier, privacy: .private) -> \(newTz.identifier, privacy: .private)")
        #endif
    }
    
    private func handleSignificantTimeChange() {
        Self.handleSignificantTimeChangeStatic()
    }
    
    private static func handleSignificantTimeChangeStatic() {
        // This fires for midnight rollover, DST changes, and manual clock changes
        let sessionId = SessionRepository.shared.currentSessionIdString()
        Task {
            // We don't have the actual delta, but we log that it happened
            await DiagnosticLogger.shared.logTimeSignificantChange(sessionId: sessionId, timeDeltaSeconds: 0)
        }
        #if DEBUG
        appLifecycleLog.debug("Significant time change detected")
        #endif
        
        // Trigger session refresh
        SessionRepository.shared.refreshForTimeChange()
        Task { @MainActor in
            await AlarmService.shared.reconcileSession(
                SessionRepository.shared, reason: .significantTimeChange,
                forceReschedule: true
            )
        }
    }

    // MARK: - Setup / Install Quality

    private static func migrateSetupStateIfNeeded() {
        let defaults = UserDefaults.standard
        let setupKey = SetupWizardService.setupCompletedKey
        guard defaults.object(forKey: setupKey) == nil else { return }

        let hasLegacySetupData =
            defaults.data(forKey: "DoseTapUserConfig") != nil ||
            defaults.object(forKey: "target_interval_minutes") != nil ||
            defaults.object(forKey: "notifications_enabled") != nil ||
            defaults.object(forKey: "user_medications_json") != nil

        if hasLegacySetupData {
            defaults.set(true, forKey: setupKey)
        }
    }

    private func runPostSetupBootstrapTasksIfNeeded() async {
        guard isSetupComplete, !didRunPostSetupBootstrap else { return }
        didRunPostSetupBootstrap = true
        await requestNotificationPermissionIfNeeded()
        await container.alarmService.reconcileSession(
            container.sessionRepository, reason: .appActive
        )
        #if DEBUG && targetEnvironment(simulator)
        // Start the real in-app presenter on demand after setup, outside the
        // launch race between alarm cleanup and the first visible frame.
        let arguments = ProcessInfo.processInfo.arguments
        alarmFixtureReady = arguments.contains("--uitesting") && arguments.contains("--uitesting-alarm-ringing")
        #endif
    }

    private func requestNotificationPermissionIfNeeded() async {
        let defaults = UserDefaults.standard
        let requestedKey = "notification_permission_requested_once"
        guard !defaults.bool(forKey: requestedKey) else { return }
        guard UserSettingsManager.shared.notificationsEnabled else { return }

        let granted = await AlarmService.shared.requestPermission()
        defaults.set(true, forKey: requestedKey)

        if !granted {
            UserSettingsManager.shared.notificationsEnabled = false
        }

        #if DEBUG
        appLifecycleLog.debug("Post-setup notification permission: \(granted ? "granted" : "denied", privacy: .public)")
        #endif
    }
}
