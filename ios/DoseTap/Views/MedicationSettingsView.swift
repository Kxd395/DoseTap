//
//  MedicationSettingsView.swift
//  DoseTap
//
//  Settings screen for configuring which medications the user takes
//  with no preselected medication.
//

import SwiftUI
import DoseCore

/// The independent quick log stores whole milligrams. Keep the full catalog
/// for historical records, but never suggest a rounded amount or a nightly
/// total as a single administration.
enum QuickLogMedications {
    static let available = MedicationConfig.daytimeMedications.filter { $0.id != "wakix" }

    static func contains(_ id: String) -> Bool {
        available.contains { $0.id == id }
    }
}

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
                ForEach(QuickLogMedications.available) { med in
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
                Text("Choose the daytime medications to show in Quick Log. Use Tonight for nighttime dose times. Quick Log supports whole milligrams only. Never round an amount to make it fit.")
            }

            let previous = settings.userMedications.filter { !QuickLogMedications.contains($0) }
            if !previous.isEmpty {
                Section("Previous selections") {
                    ForEach(Array(Set(previous)).sorted(), id: \.self) { id in
                        Button {
                            settings.toggleMedication(id)
                        } label: {
                            Label("Remove \(MedicationConfig.type(for: id)?.displayName ?? "previous medication") from selection", systemImage: "minus.circle")
                        }
                    }
                    Text("These medications are unavailable for new Quick Log entries. Removing a selection keeps your recorded history.")
                        .font(.footnote)
                }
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
        .accessibilityIdentifier("medication-choice-\(medication.id)")
        .accessibilityLabel("\(medication.displayName), \(formulationDescription)")
        .accessibilityValue(isEnabled ? "Selected" : "Not selected")
        .accessibilityAddTraits(isEnabled ? .isSelected : [])
    }

    private var formulationDescription: String {
        switch medication.formulation {
        case .immediateRelease:
            return "Immediate release"
        case .extendedRelease:
            return "Extended release"
        case .liquid:
            return "Liquid"
        }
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
