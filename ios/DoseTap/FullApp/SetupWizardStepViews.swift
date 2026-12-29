import SwiftUI

struct SleepScheduleStepView: View {
    @Binding var config: SleepScheduleConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            StepHeaderView(
                title: "Sleep Schedule",
                subtitle: "Set your usual sleep and wake times for reminders."
            )

            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    TimePickerSheetRow(
                        title: "Usual Bedtime",
                        selection: $config.usualBedtime,
                        accessibilityLabel: "Usual bedtime"
                    )
                    TimePickerSheetRow(
                        title: "Usual Wake Time",
                        selection: $config.usualWakeTime,
                        accessibilityLabel: "Usual wake time"
                    )
                }
                .padding(16)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(12)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("My bedtime varies significantly", isOn: $config.varyBedtime)
                        .font(.subheadline)

                    if config.varyBedtime {
                        Text("You can change your reminder times later.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(16)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(12)

                NavigationLink {
                    SleepPlanDetailView()
                } label: {
                    HStack {
                        Label("Set Weekly Schedule", systemImage: "calendar.badge.clock")
                        Spacer()
                        Text("Optional")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(16)
                    .background(Color(UIColor.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }
                .buttonStyle(.plain)
            }

            InfoBoxView(
                message: "DoseTap records your routine. It cannot tell you whether it is safe to take a dose. Follow your prescriber's instructions and Medication Guide.",
                type: .info
            )
        }
    }
}

struct MedicationStepView: View {
    @State private var showingSupplyCheck = false
    @State private var supplyConfigured = false
    @State private var deferredSupply = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            StepHeaderView(
                title: "Medication & Supply",
                subtitle: "You can skip this step and record your supply later."
            )

            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Bottle Supply & Dose Plan")
                        .font(.subheadline)
                        .fontWeight(.medium)

                    Text("Supply estimates are for XYWAV 0.5 g/mL in 180 mL bottles only. Check the label before entering the amounts your prescriber gave you. Skip this step if the label differs.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    if supplyConfigured {
                        Label("Supply check saved", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.green)
                            .accessibilityIdentifier("wizard-supply-saved")
                    } else if deferredSupply {
                        Text("Skipped for now. You can run Check my supply anytime from Tonight or Settings.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .accessibilityIdentifier("wizard-supply-deferred")
                    }

                    HStack(spacing: 12) {
                        Button(supplyConfigured ? "Update supply check" : "Set up supply") {
                            showingSupplyCheck = true
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("wizard-setup-supply")

                        if !supplyConfigured {
                            Button("Do this later") {
                                deferredSupply = true
                            }
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .accessibilityIdentifier("wizard-supply-later")
                        }
                    }
                }
            }
            .padding(16)
            .background(Color(UIColor.secondarySystemGroupedBackground))
            .cornerRadius(12)

            InfoBoxView(
                message: "Supply tracking is optional and local to this device. Always follow your prescriber's instructions. DoseTap does not place orders or replace medical advice.",
                type: .info
            )
        }
        .sheet(isPresented: $showingSupplyCheck) {
            SupplyCheckSheet(onSaved: {
                supplyConfigured = true
                deferredSupply = false
            })
            .nightModePresentation()
        }
    }
}

struct DoseWindowStepView: View {
    @Binding var config: DoseWindowConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            StepHeaderView(
                title: "Dose Timing",
                subtitle: "Choose when you want a reminder for Dose 2."
            )

            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Dose 2 Target Interval")
                        .font(.subheadline)
                        .fontWeight(.medium)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Window: \(config.minMinutes)–\(config.maxMinutes) min")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text("\(config.defaultTargetMinutes) min")
                                .font(.headline)
                                .fontWeight(.semibold)
                        }

                        Picker("Dose 2 Target Interval", selection: $config.defaultTargetMinutes) {
                            ForEach(UserSettingsManager.shared.validTargetOptions, id: \.self) { minutes in
                                Text("\(minutes)m").tag(minutes)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("Dose 2 target interval")

                        Text("Reminder target inside the 150–240 minute window")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(16)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(12)

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Snooze Step")
                            .font(.subheadline)
                            .fontWeight(.medium)

                        Picker("", selection: $config.snoozeStepMinutes) {
                            Text("5 min").tag(5)
                            Text("10 min").tag(10)
                            Text("15 min").tag(15)
                        }
                        .pickerStyle(SegmentedPickerStyle())
                        .accessibilityLabel("Snooze step")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Max Snoozes")
                            .font(.subheadline)
                            .fontWeight(.medium)

                        Picker("", selection: $config.maxSnoozes) {
                            Text("1").tag(1)
                            Text("2").tag(2)
                            Text("3").tag(3)
                        }
                        .pickerStyle(SegmentedPickerStyle())
                        .accessibilityLabel("Max snoozes")
                    }
                }
                .padding(16)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(12)
            }

            InfoBoxView(
                message: "DoseTap tracks a window of 150 to 240 minutes after Dose 1. Choose a reminder between 165 and 225 minutes. Follow your prescriber's instructions for when to take your medication.",
                type: .warning
            )
        }
    }
}

struct NotificationStepView: View {
    @Binding var config: NotificationConfig
    let requestPermissions: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            StepHeaderView(
                title: "Notifications",
                subtitle: "Choose how you want to receive reminders."
            )

            VStack(spacing: 16) {
                if #available(iOS 26.0, *) {
                    NavigationLink {
                        SystemAlarmSettingsView()
                    } label: {
                        Label("Locked-phone alarm setup & test", systemImage: "alarm")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("wizard-locked-alarm")
                    Text("Alarms have a separate permission. You can try a one-minute test without creating a diary entry.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Enable Notifications")
                                .font(.subheadline)
                                .fontWeight(.medium)

                            Text("Allow standard reminder notifications")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        if config.notificationsAuthorized {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                        } else {
                            Button("Grant Permission") {
                                Task {
                                    await requestPermissions()
                                }
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }
                .padding(16)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(12)

                if config.notificationsAuthorized {
                    // Only choices that the app applies are shown here. Auto-snooze, sound
                    // choices, and the unbacked Focus/DND critical-alert override were removed
                    // because they did not reflect an active entitlement (DOSETAP-91, DOSETAP-127).
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Standard iOS reminders enabled", systemImage: "bell.badge.fill")
                            .font(.subheadline)
                            .fontWeight(.medium)

                        Text("Silent mode and Focus can quiet notifications. A notification does not guarantee an audible alarm.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(16)
                    .background(Color(UIColor.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Notifications are recommended so scheduled Dose 2 reminders can fire.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(.orange)

                        Toggle("I understand reminders may not fire without notifications", isOn: $config.acknowledgedNotificationRisk)
                            .font(.caption)
                    }
                    .padding(16)
                    .background(Color(UIColor.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }
            }
        }
    }
}

struct PrivacyStepView: View {
    @Binding var config: PrivacyConfig

    static let diagnosticsConsentDescription = "Optional and off by default. Turning this on during setup enables both On-Device Usage Diagnostics and local Diagnostic Logging (Tier 1 safety/lifecycle events plus Tier 2 sleep-event and check-in timing context). Logs record session IDs, dose and alarm timestamps, window phases, and timezone info on this device with no automatic upload. You can turn them off separately or delete diagnostic logs anytime in Settings > Privacy & Diagnostics."

    static func storageNotice(
        cloudSyncAvailable: Bool,
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild
    ) -> String {
        let sourceText = whoopAvailable
            ? "Apple Health and Debug WHOOP connections are optional. Health information can appear in exports you choose to share."
            : "Apple Health access is optional and read-only. Health information can appear in exports you choose to share."
        if cloudSyncAvailable {
            return sourceText + " This build can sync DoseTap records through your private iCloud account when you use the manual sync controls."
        }
        #if DOSETAP_IPHONE_ONLY
        return sourceText + " DoseTap does not require an account or upload health data to DoseTap servers. " + AppPrivacySummaryCopy.recoveryNotice
        #else
        return sourceText + " DoseTap does not require an account or upload health data to DoseTap servers. Paired Apple Watch snapshots transfer directly between your paired devices when the Watch app is installed, and Nearby iPad sharing is optional and user-initiated."
        #endif
    }

    private var cloudSyncAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "DoseTapCloudSyncEnabled") as? Bool ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            StepHeaderView(
                title: "Privacy & Data",
                subtitle: "Control how your health data is stored and shared"
            )

            VStack(spacing: 16) {
                // No automatic age-based deletion exists, so setup does not offer a
                // retention period it cannot enforce (DOSETAP-91).
                VStack(alignment: .leading, spacing: 12) {
                    Text("Data Retention")
                        .font(.subheadline)
                        .fontWeight(.medium)

                    Text("DoseTap saves your diary on this device until you delete it. Deleting it does not remove copies you exported or shared.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(12)

                VStack(alignment: .leading, spacing: 12) {
                    Toggle("On-Device Usage Diagnostics", isOn: $config.analyticsEnabled)
                        .font(.subheadline)

                    Text(Self.diagnosticsConsentDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(16)
                .background(Color(UIColor.secondarySystemGroupedBackground))
                .cornerRadius(12)
            }

            InfoBoxView(
                message: Self.storageNotice(cloudSyncAvailable: cloudSyncAvailable),
                type: .info
            )
        }
    }
}
