import SwiftUI
import DoseCore

extension SettingsView {
    private var settingsList: some View {
        List {
            Section {
                targetIntervalPicker

                #if !DOSETAP_IPHONE_ONLY
                NavigationLink {
                    WeeklyPlannerView()
                } label: {
                    HStack {
                        Label("Weekly Planner", systemImage: "calendar.badge.clock")
                        Spacer()
                        if let target = WeeklyPlanner.shared.todayTarget() {
                            Text("\(target) min today")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                #endif

                undoSpeedPicker

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "info.circle.fill")
                            .foregroundColor(.blue)
                        Text("Dose 2 window")
                            .font(.subheadline.bold())
                    }
                    Text("• Window opens at 150 min after Dose 1")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("• Window closes at 240 min (hard limit)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("• Snooze disabled when <15 min remain")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Text("• Max snoozes: \(settings.maxSnoozes) per night")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Label("Dose & Timing", systemImage: "timer")
                    .font(.headline)
            } footer: {
                Text("Set your Dose 2 reminder and how long Undo stays available.")
            }

            Section {
                DatePicker("Sleep Start", selection: sleepStartBinding, displayedComponents: .hourAndMinute)
                DatePicker("Wake Time", selection: wakeTimeBinding, displayedComponents: .hourAndMinute)

                CurrentTimeZoneSummaryView()

                DisclosureGroup("Evening Prep & Auto-Close") {
                    DatePicker("Prep Time", selection: prepTimeBinding, displayedComponents: .hourAndMinute)
                    Stepper("Missed check-in cutoff +\(settings.missedCheckInCutoffHours)h", value: $settings.missedCheckInCutoffHours, in: 1...12)
                    Text("Auto-close at \(cutoffTimeText)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } header: {
                Label("Night Schedule", systemImage: "moon.stars.fill")
                    .font(.headline)
            } footer: {
                Text("Night identity rolls over at 6:00 PM in the shown timezone. Midnight is not a boundary; the morning check-in (or cutoff) closes the active session.")
            }

            Section {
                NavigationLink("Daytime reminder") { DaytimeReminderView() }
                NavigationLink("Locked-phone alarm setup & test") { SystemAlarmSettingsView() }
                Toggle(isOn: $settings.notificationsEnabled) {
                    Label("Enable Dose Notifications", systemImage: "bell.fill")
                }

                if settings.notificationsEnabled {
                    if Bundle.main.object(forInfoDictionaryKey: "CriticalAlertsCapabilityEnabled") as? Bool == true {
                        Toggle(isOn: $settings.criticalAlertsEnabled) {
                            Label("Critical Alerts", systemImage: "exclamationmark.triangle.fill")
                        }
                        .tint(.red)
                    }

                    Toggle(isOn: $settings.windowOpenAlert) {
                        Label("Window Open (150 min)", systemImage: "door.left.hand.open")
                    }

                    Toggle(isOn: $settings.fifteenMinWarning) {
                        Label("15 Min Warning", systemImage: "clock.badge.exclamationmark")
                    }

                    Toggle(isOn: $settings.fiveMinWarning) {
                        Label("5 Min Warning", systemImage: "exclamationmark.circle")
                    }

                    Divider()

                    Toggle(isOn: $settings.soundEnabled) {
                        Label("In-App & Notification Sound", systemImage: "speaker.wave.2.fill")
                    }

                    Toggle(isOn: $settings.hapticsEnabled) {
                        Label("Haptics", systemImage: "waveform")
                    }
                }
            } header: {
                Label("Dose Notifications & Alerts", systemImage: "bell.badge.fill")
                    .font(.headline)
            } footer: {
                Text("On iOS 26+, the Dose 2 system alarm has its own permission and system-controlled sound. Use Locked-phone alarm setup & test to check it. Order reminders have separate controls under Supply & order reminder.")
            }

            Section {
                NavigationLink {
                    SleepPlanDetailView()
                } label: {
                    HStack {
                        Label("Weekly Schedule", systemImage: "calendar.badge.clock")
                        Spacer()
                        Text("Configure")
                            .foregroundColor(.secondary)
                    }
                }

                SleepPlanSettingsRow(
                    title: "Target Sleep",
                    minutes: sleepPlanStore.settings.targetSleepMinutes,
                    step: 30,
                    range: 300...600
                ) { newValue in
                    sleepPlanStore.updateSettings(targetSleepMinutes: newValue)
                }

                SleepPlanSettingsRow(
                    title: "Sleep Latency",
                    minutes: sleepPlanStore.settings.sleepLatencyMinutes,
                    step: 5,
                    range: 0...120
                ) { newValue in
                    sleepPlanStore.updateSettings(sleepLatencyMinutes: newValue)
                }

                SleepPlanSettingsRow(
                    title: "Wind Down",
                    minutes: sleepPlanStore.settings.windDownMinutes,
                    step: 5,
                    range: 0...120
                ) { newValue in
                    sleepPlanStore.updateSettings(windDownMinutes: newValue)
                }
            } header: {
                Label("Sleep Planning", systemImage: "bed.double.fill")
                    .font(.headline)
            } footer: {
                Text("Set your typical wake times and sleep goals. These feed the Tonight planner and do not change the dose window.")
            }

            Section {
                NavigationLink {
                    ThemeSettingsView()
                } label: {
                    HStack {
                        Label("Theme", systemImage: "paintpalette.fill")
                        Spacer()
                        Text(ThemeManager.shared.currentTheme.rawValue)
                            .foregroundColor(.secondary)
                    }
                }
                .accessibilityIdentifier("settings-theme")

                appearancePicker

                Toggle(isOn: $settings.highContrastMode) {
                    Label("High Contrast", systemImage: "circle.lefthalf.striped.horizontal")
                }

                Toggle(isOn: $settings.reducedMotion) {
                    Label("Reduce Motion", systemImage: "figure.walk")
                }
            } header: {
                Label("Appearance", systemImage: "paintbrush.fill")
            } footer: {
                Text("Night Mode uses red/amber tones to reduce blue light exposure and protect your sleep cycle.")
            }

            Section {
                NavigationLink {
                    MedicationPresetSettingsView()
                } label: {
                    Label("Saved medication presets", systemImage: "list.bullet.clipboard")
                }
                .accessibilityIdentifier("settings-medication-presets")
                NavigationLink {
                    MedicationSettingsView()
                } label: {
                    HStack {
                        Label("My Medications", systemImage: "pills.fill")
                        Spacer()
                        Text(medicationSummary)
                            .foregroundColor(.secondary)
                    }
                }
                NavigationLink {
                    SupplySettingsView()
                } label: {
                    Label("Supply & order reminder", systemImage: "bell.badge")
                }
            } header: {
                Label("Medications", systemImage: "cross.case.fill")
            } footer: {
                Text("Save prescription-label presets or configure the existing medication picker. Setup does not record medication as taken.")
            }

            Section {
                NavigationLink {
                    QuickLogCustomizationView()
                } label: {
                    HStack {
                        Label("QuickLog Buttons", systemImage: "square.grid.2x2")
                        Spacer()
                        Text("\(settings.quickLogButtons.count)/\(UserSettingsManager.maxQuickLogButtons)")
                            .foregroundColor(.secondary)
                    }
                }

                NavigationLink {
                    EventCooldownSettingsView()
                } label: {
                    HStack {
                        Label("Event Cooldowns", systemImage: "timer")
                        Spacer()
                        Text("Customize")
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                Label("Event Logging", systemImage: "list.bullet.clipboard")
            } footer: {
                Text("Customize which events appear in your quick log grid and how often you can log them.")
            }

            Section {
                AppleHealthStatusRow()
                #if DEBUG
                // WHOOP confidential client_secret flow is gated out of Release builds (DOSETAP-12 / DOSETAP-121).
                WHOOPStatusRow()
                #endif
            } header: {
                Label("Integrations", systemImage: "link")
            } footer: {
                Text("Connect with Apple Health to sync sleep data and view integrated insights.")
            }

            dataManagementSection

            privacyAndDiagnosticsSection

            Section {
                HStack {
                    Label("Version", systemImage: "info.circle")
                    Spacer()
                    Text(AppBuildInfo.version)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Label("Build", systemImage: "hammer")
                    Spacer()
                    Text(AppBuildInfo.build)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Label("Build Date", systemImage: "calendar")
                    Spacer()
                    Text(AppBuildInfo.buildDate)
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("settings-build-date")
                }

                NavigationLink {
                    AboutView()
                } label: {
                    Label("About DoseTap", systemImage: "questionmark.circle")
                }
            } header: {
                Label("About", systemImage: "info.circle.fill")
            }
        }
    }

    var settingsContent: some View {
        settingsList
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(isInSplitView ? .large : .inline)
            .toolbar(.visible, for: .navigationBar)
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: tabBarInsetHeight)
            }
            .toolbar {
                PageToolbar { EmptyView() }
            }
            .alert("Clear All Data", isPresented: $showingResetConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Clear All", role: .destructive) {
                    clearAllData()
                }
            } message: {
                Text(SettingsPrivacyCopy.clearAllDataMessage())
            }
            .alert("Reset Status", isPresented: $showingResetError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(resetErrorMessage)
            }
            .alert("Create full export?", isPresented: $showingFullExportReview) {
                Button("Cancel", role: .cancel) {}
                Button("Create full export") { exportData(format: requestedExportFormat) }
                    .accessibilityIdentifier("settings.confirmFullExport")
            } message: {
                Text("This file includes original health and diary records, private notes, exact timestamps, and available diagnostic timing data. Review it before sharing. For a focused report, use the dashboard or physician review export. Creating a file does not send it to anyone.")
            }
            .alert("Export Complete", isPresented: $showingExportSuccess) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Your export was created. Use the share sheet to save or send a copy.")
            }
            .alert("Export Failed", isPresented: $showingExportError) {
                Button("Try Again") { exportData(format: requestedExportFormat) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(exportErrorMessage)
            }
            .sheet(item: Binding(
                get: { exportArchive },
                set: { next in
                    let dismissed = exportArchive
                    exportArchive = next
                    if let dismissed, dismissed.url != next?.url {
                        cleanupStagedExportArchive(dismissed)
                    }
                }
            )) { archive in
                ActivityViewController(activityItems: [archive.url])
                    .nightModePresentation()
            }
            .task {
                cleanupStaleStagedExportsIfIdle()
            }
            .onChange(of: settings.notificationsEnabled) { enabled in
                Task {
                    if enabled {
                        await validateNotificationAuthorization()
                    } else if await AlarmService.shared.disableDoseNotifications() == .unverified {
                        notificationPermissionMessage = "Dose notifications are off, but a reminder may still sound. Check notification permissions in iOS Settings."
                        showingNotificationPermissionAlert = true
                    }
                }
            }
            .alert("Dose Notifications", isPresented: $showingNotificationPermissionAlert) {
                Button("Open Settings") {
                    openSystemNotificationSettings()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(notificationPermissionMessage)
            }
    }

    private var dataManagementSection: some View {
        Section {
            #if !DOSETAP_IPHONE_ONLY
            NavigationLink(destination: DashboardTransferView()) {
                Label("Connect iPad Dashboard", systemImage: "ipad.and.iphone")
            }.accessibilityIdentifier("settings.dashboardConnection")
            #endif
            Button {
                requestedExportFormat = .excelWorkbook
                showingFullExportReview = true
            } label: {
                Label("Export Full Excel Workbook", systemImage: "tablecells")
            }
            .disabled(isExporting)
            .accessibilityIdentifier("settings.exportExcel")

            Button {
                requestedExportFormat = .studioBundle
                showingFullExportReview = true
            } label: {
                Label("Export Full Studio Bundle", systemImage: "square.and.arrow.up")
            }
            .disabled(isExporting)
            .accessibilityIdentifier("settings.exportStudio")

            if isExporting {
                ProgressView(exportStatus)
                    .accessibilityIdentifier("settings.exportProgress")
            }

            #if !DOSETAP_IPHONE_ONLY
            Toggle(isOn: Binding(
                get: { AutoExportService.shared.isEnabled },
                set: { AutoExportService.shared.isEnabled = $0 }
            )) {
                Label("Scheduled Export", systemImage: "clock.arrow.2.circlepath")
            }

            if AutoExportService.shared.isEnabled {
                Picker(selection: Binding(
                    get: { AutoExportService.shared.frequency },
                    set: { AutoExportService.shared.frequency = $0 }
                )) {
                    ForEach(AutoExportService.Frequency.allCases) { frequency in
                        Text(frequency.rawValue).tag(frequency)
                    }
                } label: {
                    Label("Frequency", systemImage: "calendar")
                }

                if let lastExportDate = AutoExportService.shared.lastExportDate {
                    HStack {
                        Label("Last Export", systemImage: "checkmark.circle")
                        Spacer()
                        Text(lastExportDate, style: .relative)
                            .foregroundColor(.secondary)
                    }
                }
            }
            #endif

            NavigationLink {
                DiagnosticExportView()
            } label: {
                Label("Export Session Diagnostics", systemImage: "doc.text.magnifyingglass")
            }

            NavigationLink {
                DataManagementView()
            } label: {
                Label("Manage History", systemImage: "clock.arrow.circlepath")
            }

            Button(role: .destructive) {
                showingResetConfirmation = true
            } label: {
                Label("Clear All Data", systemImage: "trash.fill")
            }
        } header: {
            Label("Data Management", systemImage: "externaldrive.fill")
        } footer: {
            Text("Excel workbooks include styled sheets with sortable columns and filters for reviewing your nights and recorded details. Studio bundles retain the original CSV and JSON records for software import. Use a full manual export for independent daytime, nap, prompt, physician-review, work-context and dashboard review records, plus available provider measurements. Exports are not a tested full-app restore.")
        }
    }

    private var privacyAndDiagnosticsSection: some View {
        Section {
            Toggle(isOn: $settings.analyticsEnabled) {
                Label("On-Device Usage Diagnostics", systemImage: "chart.bar.fill")
            }

            NavigationLink {
                DiagnosticLoggingSettingsView()
            } label: {
                HStack {
                    Label("Diagnostic Logging", systemImage: "stethoscope")
                    Spacer()
                    if settings.diagnosticLoggingEnabled {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                    }
                }
            }
        } header: {
            Label("Privacy & Diagnostics", systemImage: "hand.raised.fill")
        } footer: {
            Text(SettingsPrivacyCopy.privacyAndDiagnosticsFooter())
        }
    }

    var sleepStartBinding: Binding<Date> {
        Binding(
            get: { settings.dateFromMinutes(settings.sleepStartMinutes) },
            set: { settings.sleepStartMinutes = settings.minutesFromDate($0) }
        )
    }

    var wakeTimeBinding: Binding<Date> {
        Binding(
            get: { settings.dateFromMinutes(settings.wakeTimeMinutes) },
            set: { settings.wakeTimeMinutes = settings.minutesFromDate($0) }
        )
    }

    var prepTimeBinding: Binding<Date> {
        Binding(
            get: { settings.dateFromMinutes(settings.prepTimeMinutes) },
            set: { settings.prepTimeMinutes = settings.minutesFromDate($0) }
        )
    }

    var cutoffTimeText: String {
        let wake = settings.dateFromMinutes(settings.wakeTimeMinutes)
        let cutoff = Calendar.current.date(byAdding: .hour, value: settings.missedCheckInCutoffHours, to: wake) ?? wake
        return AppFormatters.shortTime.string(from: cutoff)
    }

    var appearancePicker: some View {
        HStack {
            Label("Theme", systemImage: settings.appearanceMode.icon)
            Spacer()
            Menu {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Button {
                        settings.appearanceMode = mode
                    } label: {
                        HStack {
                            Image(systemName: mode.icon)
                            Text(mode.rawValue)
                            if settings.appearanceMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(settings.appearanceMode.rawValue)
                        .foregroundColor(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    var targetIntervalPicker: some View {
        HStack {
            Label("Target Interval", systemImage: "target")
            Spacer()
            Menu {
                ForEach(settings.validTargetOptions, id: \.self) { minutes in
                    Button {
                        settings.targetIntervalMinutes = minutes
                    } label: {
                        HStack {
                            Text(formatInterval(minutes))
                            if settings.targetIntervalMinutes == minutes {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(formatInterval(settings.targetIntervalMinutes))
                        .foregroundColor(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    var undoSpeedPicker: some View {
        HStack {
            Label("Undo Window", systemImage: "timer")
            Spacer()
            Menu {
                ForEach(settings.validUndoWindowOptions, id: \.self) { seconds in
                    Button {
                        settings.undoWindowSeconds = seconds
                    } label: {
                        HStack {
                            Text(formatUndoWindow(seconds))
                            if settings.undoWindowSeconds == seconds {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(formatUndoWindow(settings.undoWindowSeconds))
                        .foregroundColor(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    var medicationSummary: String {
        let medications = settings.userMedications.filter(QuickLogMedications.contains)
        if medications.isEmpty {
            return "None"
        }
        if medications.count == 1 {
            return medicationDisplayName(medications[0])
        }
        return "\(medications.count) medications"
    }

    func medicationDisplayName(_ id: String) -> String {
        switch id {
        case "adderall_ir":
            return "Adderall IR"
        case "adderall_xr":
            return "Adderall XR"
        default:
            return MedicationConfig.type(for: id)?.displayName ?? "Previous medication"
        }
    }

    func formatInterval(_ minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        return "\(hours)h \(remainder)m (\(minutes) min)"
    }

    func formatUndoWindow(_ seconds: Double) -> String {
        switch Int(seconds) {
        case 3:
            return "Fast (3s)"
        case 5:
            return "Normal (5s)"
        case 7:
            return "Slow (7s)"
        default:
            return "Very Slow (10s)"
        }
    }
}

enum SettingsPrivacyCopy {
    static func clearAllDataMessage(whoopAvailable: Bool = WHOOPService.isAvailableInBuild) -> String {
        if whoopAvailable {
            return "This permanently deletes local dose history, sleep events, and settings. Diagnostic session files, local usage diagnostic files, exported files, connected-service credentials, and Apple Health/WHOOP records are retained. This action cannot be undone."
        }
        return "This permanently deletes local dose history, sleep events, and settings. Diagnostic session files, local usage diagnostic files, exported files, and Apple Health records are retained. This action cannot be undone."
    }

    static func privacyAndDiagnosticsFooter() -> String {
        #if DOSETAP_IPHONE_ONLY
        let watchNotice = ""
        let shares = "Exports, physician reports and encrypted backups"
        #else
        let shares = "Exports, physician reports, encrypted backups, and Nearby iPad snapshots"
        let watchNotice = " Paired Apple Watch snapshots transfer directly between your paired devices while the Watch app is installed (remove the Watch app to stop)."
        #endif
        return "On-Device Usage Diagnostics (off by default) stores up to 1,000 local app, dose, and sleep timing events in analytics_events.json on this device. Turning it off stops new entries immediately. Diagnostic Logging is controlled and deleted separately above. DoseTap does not upload health data to DoseTap servers.\(watchNotice) \(shares) are shared only when you initiate them, and Clear All Data retains existing diagnostic files and exports."
    }
}

struct CurrentTimeZoneSummaryView: View {
    var compact = false
    @State private var refreshedAt = Date()

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(AppFormatters.timeZoneLabel(at: refreshedAt))
                        .font(.caption2)
                    Text("Nights roll over at 6:00 PM")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Label("Time Zone", systemImage: "globe.americas.fill")
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(AppFormatters.timeZoneLabel(at: refreshedAt))
                            .font(.subheadline)
                        Text("Dose nights use a 6:00 PM local rollover")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .multilineTextAlignment(.trailing)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSSystemTimeZoneDidChange)) { _ in
            refreshedAt = Date()
        }
    }
}
