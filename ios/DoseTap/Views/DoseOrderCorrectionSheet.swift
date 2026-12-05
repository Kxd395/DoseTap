import DoseCore
import SwiftUI

/// Saves a correction to an existing night independently of the morning questionnaire.
struct DoseOrderCorrectionButton: View {
    let review: HistoryRecordSnapshot
    let onSaved: (String) -> Void
    @State private var showingCorrection = false

    var body: some View {
        if let original = review.firstDoseToMove {
            Button("This was Dose 2") { showingCorrection = true }
                .accessibilityHint("Moves the saved Dose 1 entry to Dose 2 and lets you enter Dose 1.")
                .accessibilityIdentifier("correct-dose-order")
                .sheet(isPresented: $showingCorrection) {
                    DoseOrderCorrectionSheet(review: review, original: original) { message in
                        showingCorrection = false
                        onSaved(message)
                    }
                }
        }
    }
}

private struct DoseOrderCorrectionSheet: View {
    @EnvironmentObject private var container: AppContainer
    @Environment(\.dismiss) private var dismiss
    let review: HistoryRecordSnapshot
    let original: DoseCore.StoredDoseEvent
    let onSaved: (String) -> Void
    @State private var firstTime: Date?
    @State private var unknown = false
    @State private var outsideConfirmed = false
    @State private var saving = false
    @State private var error: String?

    private var bounds: ClosedRange<Date> {
        container.sessionRepository.treatmentNightEstimateBounds(for: review.sessionDate)
    }

    private var pickerBounds: ClosedRange<Date> {
        let upper = max(bounds.lowerBound, min(bounds.upperBound, original.timestamp))
        return bounds.lowerBound...upper
    }

    private var timing: MedicationTiming? {
        guard !unknown, let firstTime, firstTime < original.timestamp else { return nil }
        return MedicationTiming.classify(dose1: firstTime, dose2: original.timestamp)
    }

    private var needsWarning: Bool { timing == .early || timing == .late }
    private var canSave: Bool { (unknown || timing != nil) && (!needsWarning || outsideConfirmed) && !saving }

    var body: some View {
        NavigationStack {
            Form {
                Section("Dose 2") {
                    Text(original.hasApproximateOccurrence ? "Estimated time: \\(original.timestamp.formatted())" : "Recorded time: \\(original.timestamp.formatted())")
                    Text("The saved entry will move from Dose 1 to Dose 2. Its time will stay the same.")
                }
                Section("Dose 1") {
                    Toggle("I took Dose 1 but don’t know the time", isOn: $unknown)
                        .accessibilityIdentifier("dose-order-unknown")
                    if !unknown {
                        DatePicker("Approximate time", selection: Binding(
                            get: { firstTime ?? pickerBounds.upperBound },
                            set: {
                                firstTime = Calendar.current.dateInterval(of: .minute, for: $0)?.start
                                outsideConfirmed = false
                            }
                        ), in: pickerBounds, displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.wheel)
                        .accessibilityIdentifier("dose-order-time")
                        if timing == nil { Text("Choose a time before the saved Dose 2 entry.").foregroundStyle(.secondary) }
                        if needsWarning { MorningOutsideWindowEstimateConfirmation(confirmed: $outsideConfirmed) }
                    }
                }
                if let error { Text(error).foregroundStyle(.red).accessibilityIdentifier("dose-order-error") }
            }
            .navigationTitle("Correct dose order")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving).accessibilityIdentifier("cancel-dose-order") }
            }
            .safeAreaInset(edge: .bottom) {
                Button("Save both doses") { save() }
                    .buttonStyle(.borderedProminent).disabled(!canSave)
                    .accessibilityIdentifier("save-dose-order")
                    .frame(maxWidth: .infinity).padding().background(.bar)
            }
        }
        .interactiveDismissDisabled(saving)
        .onChange(of: unknown) { _ in outsideConfirmed = false }
    }

    private func save() {
        guard canSave else { return }
        saving = true
        Task { @MainActor in
            let result = await container.doseCoordinator.correctMorningDoseOrder(
                review: review, firstTime: unknown ? nil : firstTime, outsideWindowConfirmed: outsideConfirmed)
            saving = false
            switch result {
            case .success(let message), .attentionRequired(let message): onSaved(message)
            case .blocked(let message), .retryRequired(let message): error = message
            case .needsConfirm: error = "Review both doses before saving."
            }
        }
    }
}
