//
//  MedicationSettingsView.swift
//  DoseTap
//
//  Settings screen for configuring which medications the user takes
//  with no preselected medication.
//

import SwiftUI
import DoseCore

struct MedicationSettingsView: View {
    @StateObject private var settings = UserSettingsManager.shared
    @State private var pastSnapshots: [StoredInventorySnapshot] = []
    
    var body: some View {
        List {
            // MARK: - Medication Selection
            Section {
                if settings.medicationSelectionFailed {
                    Text("The selection could not be saved. Please try again.")
                        .foregroundStyle(.red)
                }
                ForEach(MedicationConfig.types) { med in
                    MedicationToggleRow(
                        medication: med,
                        isEnabled: settings.hasMedication(med.id),
                        onToggle: {
                            settings.toggleMedication(med.id)
                        }
                    )
                }
            } header: {
                Label("My Medications", systemImage: "pills.fill")
            } footer: {
                Text("Select the medications you take. Only selected medications will appear in the medication picker.")
            }
            
            // MARK: - Supply Tracking (D5: unified under Bottles & supply; legacy snapshots read-only)
            Section {
                NavigationLink {
                    BottleSupplyManagementView()
                } label: {
                    Label("Open Supply", systemImage: "cross.case.fill")
                }
                .accessibilityIdentifier("medication-settings-open-supply")

                DisclosureGroup("Past snapshots (\(pastSnapshots.count))") {
                    if pastSnapshots.isEmpty {
                        Text("No legacy supply snapshots recorded.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(pastSnapshots, id: \.id) { snapshot in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(snapshot.medicationName): \(snapshot.bottlesRemaining) bottle(s), \(snapshot.dosesRemaining) dose(s)")
                                    .font(.subheadline)
                                if let days = snapshot.estimatedDaysLeft {
                                    Text("Estimated days left: \(days)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                if let notes = snapshot.notes, !notes.isEmpty {
                                    Text(notes)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Text(snapshot.asOfUTC.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .accessibilityIdentifier("medication-settings-past-snapshots")
            } header: {
                Label("Medication Supply", systemImage: "shippingbox.fill")
            } footer: {
                Text("Bottle tracking, shelf checks, and order reminders live in Open Supply. Existing legacy snapshots stay read-only here and remain included in Studio inventory.csv exports.")
            }
            
            // MARK: - Info Section
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    InfoRow(
                        icon: "clock.fill",
                        iconColor: .blue,
                        title: "Duplicate Guard",
                        description: "You'll be warned if logging the same medication within 5 minutes."
                    )
                    
                    InfoRow(
                        icon: "link",
                        iconColor: .purple,
                        title: "Independent Records",
                        description: "Each new log stands on its own. Logging does not start a nighttime session or change Dose 1 or Dose 2."
                    )
                    
                    InfoRow(
                        icon: "iphone.and.arrow.forward",
                        iconColor: .green,
                        title: "Export",
                        description: "Medication logs can be exported to CSV from Data Management."
                    )
                }
                .padding(.vertical, 4)
            } header: {
                Label("How It Works", systemImage: "info.circle")
            }
        }
        .navigationTitle("Medications")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            pastSnapshots = SessionRepository.shared.listInventorySnapshots(limit: 50)
        }
    }
}

// MARK: - Medication Toggle Row
struct MedicationToggleRow: View {
    let medication: MedicationType
    let isEnabled: Bool
    let onToggle: () -> Void
    
    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                // Icon
                Image(systemName: medication.formulation == .extendedRelease ? "capsule.fill" : "pill.fill")
                    .font(.title2)
                    .foregroundColor(isEnabled ? .orange : .gray)
                    .frame(width: 32)
                
                // Info
                VStack(alignment: .leading, spacing: 2) {
                    Text(medication.displayName)
                        .font(.headline)
                        .foregroundColor(.primary)
                    
                    Text(formulationDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Spacer()
                
                // Checkmark
                Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundColor(isEnabled ? .green : .gray.opacity(0.5))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    
    private var formulationDescription: String {
        switch medication.formulation {
        case .immediateRelease:
            return "Immediate Release • Doses: \(dosesText)"
        case .extendedRelease:
            return "Extended Release • Doses: \(dosesText)"
        case .liquid:
            return "Liquid • Doses: \(dosesText)"
        }
    }
    
    private var dosesText: String {
        medication.validDoses.map { "\($0)mg" }.joined(separator: ", ")
    }
}

// MARK: - Info Row
struct InfoRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let description: String
    
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(iconColor)
                .frame(width: 24)
            
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.bold())
                Text(description)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Preview
#if DEBUG
struct MedicationSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            MedicationSettingsView()
        }
    }
}
#endif
