import SwiftUI
import DoseCore

/// Detailed view for diagnostic logging settings
struct DiagnosticLoggingSettingsView: View {
    static let tier1Description = "Always logged when enabled: app lifecycle, dose and alarm timestamps, window phases, timezone changes, and undo actions."
    static let tier2Description = "Enabled by default when Diagnostic Logging is on: sleep-event types, pre-sleep logs, check-in timing, and session flow. Turn off here to keep Tier 1 only."
    static let localStorageBullets: [String] = [
        "Stored locally in Documents/diagnostics/sessions/ (entries older than 14 days prune on app launch)",
        "No automatic uploads or network transmissions",
        "Includes session IDs, dose and alarm timestamps, window phases, timezone offsets, and (when Tier 2 is on) sleep-event and check-in timing metadata",
        "Excludes free-text diary notes and medication mg amounts",
        "Retained after Clear All Data unless deleted here or by uninstalling the app",
    ]

    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static func showsTier3Control(debugBuild: Bool = isDebugBuild) -> Bool {
        debugBuild
    }

    @ObservedObject private var settings = UserSettingsManager.shared
    @State private var showDeleteConfirmation = false
    @State private var deleteFeedback: String?
    
    var body: some View {
        List {
            Section {
                Toggle(isOn: $settings.diagnosticLoggingEnabled) {
                    Label("Enable Diagnostic Logging", systemImage: "doc.text")
                }
                .onChange(of: settings.diagnosticLoggingEnabled) { newValue in
                    Task {
                        await DiagnosticLogger.shared.updateSettings(
                            isEnabled: newValue,
                            tier2Enabled: settings.diagnosticTier2Enabled,
                            tier3Enabled: settings.diagnosticTier3Enabled
                        )
                    }
                }
            } footer: {
                Text("Creates local JSONL logs for troubleshooting. Review any logs you export before sharing them.")
            }
            
            if settings.diagnosticLoggingEnabled {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Image(systemName: "1.circle.fill")
                                .foregroundColor(.green)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Tier 1: Safety-Critical")
                                    .font(.subheadline.bold())
                                Text(Self.tier1Description)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Divider()
                        
                        Toggle(isOn: $settings.diagnosticTier2Enabled) {
                            HStack {
                                Image(systemName: "2.circle.fill")
                                    .foregroundColor(.blue)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Tier 2: Session Context")
                                        .font(.subheadline.bold())
                                    Text(Self.tier2Description)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .onChange(of: settings.diagnosticTier2Enabled) { newValue in
                            Task {
                                await DiagnosticLogger.shared.updateSettings(
                                    isEnabled: settings.diagnosticLoggingEnabled,
                                    tier2Enabled: newValue,
                                    tier3Enabled: settings.diagnosticTier3Enabled
                                )
                            }
                        }
                        
                        if Self.showsTier3Control() {
                            Divider()

                            Toggle(isOn: $settings.diagnosticTier3Enabled) {
                                HStack {
                                    Image(systemName: "3.circle.fill")
                                        .foregroundColor(.orange)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Tier 3: Forensic")
                                            .font(.subheadline.bold())
                                        Text("Full state snapshots (not yet implemented)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                            .onChange(of: settings.diagnosticTier3Enabled) { newValue in
                                Task {
                                    await DiagnosticLogger.shared.updateSettings(
                                        isEnabled: settings.diagnosticLoggingEnabled,
                                        tier2Enabled: settings.diagnosticTier2Enabled,
                                        tier3Enabled: newValue
                                    )
                                }
                            }
                            .disabled(true) // Not implemented yet
                        }
                    }
                    .padding(.vertical, 8)
                } header: {
                    Label("Logging Tiers", systemImage: "chart.bar.fill")
                } footer: {
                    Text("Choose what level of detail to capture. More tiers = larger log files.")
                }
            }
            
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "lock.shield.fill")
                            .foregroundColor(.green)
                        Text("What Stays Local")
                            .font(.subheadline.bold())
                    }

                    ForEach(Self.localStorageBullets, id: \.self) { bullet in
                        Text("• \(bullet)")
                            .font(.caption)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Label("Delete All Diagnostic Logs", systemImage: "trash")
                }
                if let deleteFeedback {
                    Text(deleteFeedback)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } footer: {
                Text("Removes all stored diagnostic session folders from Documents/diagnostics/sessions/ without affecting your sleep or dose history.")
            }
        }
        .navigationTitle("Diagnostic Logging")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Delete All Diagnostic Logs?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Logs", role: .destructive) {
                Task {
                    let deleted = await DiagnosticLogger.shared.deleteAllSessions()
                    deleteFeedback = deleted
                        ? "All local diagnostic log folders were deleted."
                        : "Could not delete all diagnostic logs. Please retry."
                }
            }
        } message: {
            Text("This deletes all troubleshooting log files in Documents/diagnostics/sessions/. Your dose history and check-ins are untouched.")
        }
    }
}

#Preview {
    NavigationView {
        DiagnosticLoggingSettingsView()
    }
}
