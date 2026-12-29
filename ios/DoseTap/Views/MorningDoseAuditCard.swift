//
//  MorningDoseAuditCard.swift
//  DoseTap
//
//  Top-pinned morning wake-up dose audit card (DOSETAP-103).
//  Shows a compact summary on complete normal nights and expands with explicit
//  missing-dose choices, direct Dose 1 → Dose 2 switching, and full night editing.
//

import SwiftUI
import DoseCore

struct MorningDoseAuditCard: View {
    @ObservedObject var viewModel: MorningCheckInViewModel
    @State private var showNightDosesEditor = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var canEditDoses: Bool {
        !viewModel.isHistory && !viewModel.hasCommittedDoseReconciliation
    }

    var body: some View {
        VStack(spacing: 14) {
            if let message = viewModel.doseOrderFeedback {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.12)))
                    .accessibilityIdentifier("morning-dose-order-feedback")
            }

            if !viewModel.needsMorningDoseAudit {
                compactSummaryBanner
            } else {
                auditHeader
                dose1Card
                if !viewModel.loggedDose1Skipped && viewModel.dose1Reconciliation != .skipped {
                    dose2Card
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("morning-dose-audit-card")
        .sheet(isPresented: $showNightDosesEditor) {
            NightDosesEditorSheet(
                sessionDate: viewModel.sessionDate,
                surface: "morning_check_in",
                source: "morning_reconciliation"
            ) { result in
                let feedback = DoseActionResultPresentation(result: result).feedback
                viewModel.reloadAfterDoseEditorSave(feedback: feedback?.message ?? "Dose changes saved.")
            }
            .nightModePresentation()
        }
    }

    private var summaryLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
    }

    private var compactSummaryBanner: some View {
        summaryLayout {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Last Night's Doses")
                    .font(.subheadline.weight(.semibold))
                Text(compactSummaryDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("morning-dose2-in-window")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            if canEditDoses {
                Button("Edit") { showNightDosesEditor = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("morning-edit-doses")
            }
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
    }

    private var compactSummaryDetail: String {
        if viewModel.loggedDose1Skipped {
            return "No medication tonight (explicitly recorded)"
        }
        let d1: String
        if viewModel.loggedDose1UnknownTime {
            d1 = "Time unknown"
        } else {
            d1 = viewModel.loggedDose1Time.map { AppFormatters.shortTime.string(from: $0) } ?? "—"
        }
        let d2: String
        if viewModel.loggedDose2UnknownTime {
            d2 = "Time unknown"
        } else if let second = viewModel.loggedDose2Time {
            d2 = AppFormatters.shortTime.string(from: second)
        } else if viewModel.loggedDose2Skipped {
            d2 = "Skipped"
        } else {
            d2 = "Not logged"
        }
        let separator = typeSize.isAccessibilitySize ? "\n" : " · "
        let times = "Dose 1 \(d1)\(separator)Dose 2 \(d2)"
        if let interval = viewModel.recordedDoseIntervalText {
            return times + separator + interval
        }
        return times
    }

    private var auditHeader: some View {
        summaryLayout {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            Text("Last Night's Doses")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if canEditDoses && (viewModel.loggedDose1Time != nil || viewModel.loggedDose2Time != nil || viewModel.loggedDose1Skipped || viewModel.loggedDose2Skipped) {
                Button("Edit doses") { showNightDosesEditor = true }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("morning-edit-doses")
            }
            if viewModel.hasUntouchedMissingDose {
                Text("Needs review")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.orange.opacity(0.18)))
                    .foregroundStyle(.orange)
            }
        }
    }

    private var dose1Card: some View {
        MorningCheckInSectionCard(title: "Dose 1", icon: "1.circle.fill") {
            VStack(alignment: .leading, spacing: 12) {
                if let loggedDose1Time = viewModel.loggedDose1Time {
                    MorningCheckInDoseStatusRow(
                        title: "Dose 1 recorded",
                        detail: viewModel.loggedDose1UnknownTime
                            ? "Recorded as taken (time unknown)."
                            : (viewModel.loggedDose1Approximate
                                ? "Estimated time: \(AppFormatters.shortTime.string(from: loggedDose1Time))."
                                : "Taken at \(AppFormatters.shortTime.string(from: loggedDose1Time)).")
                    )

                    if canEditDoses, let review = viewModel.doseOrderReview, review.firstDoseToMove != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Missed logging Dose 1 and tapped Dose 2 by mistake?")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                DoseOrderCorrectionButton(
                                    review: review,
                                    surface: "morning_check_in",
                                    source: "morning_reconciliation",
                                    style: .prominent
                                ) { message in
                                    viewModel.reloadAfterDoseEditorSave(feedback: message)
                                }
                                Button("Edit times") { showNightDosesEditor = true }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                } else if viewModel.loggedDose1Skipped {
                    MorningCheckInDoseStatusRow(
                        title: "No medication tonight — already recorded",
                        detail: "Zero medication recorded for this treatment night. Tap Edit doses above if you need to change this."
                    )
                } else {
                    Text("Dose 1 wasn't logged last night. What happened?")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Picker("Dose 1 outcome", selection: $viewModel.dose1Reconciliation) {
                        ForEach(Dose1ReconciliationChoice.allCases) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("morning-dose-1-outcome-picker")

                    switch viewModel.dose1Reconciliation {
                    case .leaveAsIs:
                        MorningCheckInDoseStatusRow(
                            title: "Leave unrecorded",
                            detail: "Keeps Dose 1 unrecorded and flags this night as Needs review in History."
                        )
                    case .taken:
                        MorningDoseEstimateField(
                            dose: 1,
                            estimate: $viewModel.reconcileDose1Time,
                            allowedRange: viewModel.treatmentNightEstimateRange,
                            clock: SessionRepository.shared.clock,
                            isDraftingEstimate: $viewModel.hasUnconfirmedDose1Draft
                        )
                        amountEditor(
                            label: "Dose 1 amount",
                            entry: $viewModel.dose1AmountEntry
                        )
                    case .takenUnknownTime:
                        MorningCheckInDoseStatusRow(
                            title: "Took Dose 1 · time unknown",
                            detail: "Counted for dose log and bottle supply; excluded from measured interval statistics."
                        )
                        amountEditor(
                            label: "Dose 1 amount",
                            entry: $viewModel.dose1AmountEntry
                        )
                    case .skipped:
                        MorningCheckInDoseStatusRow(
                            title: "No medication tonight",
                            detail: "Records an explicit skip for the night and deducts 0 g from bottle supply."
                        )
                    }
                }
            }
        }
    }

    private var dose2Card: some View {
        MorningCheckInSectionCard(title: "Dose 2", icon: "2.circle.fill") {
            VStack(alignment: .leading, spacing: 12) {
                if let loggedDose2Time = viewModel.loggedDose2Time {
                    MorningCheckInDoseStatusRow(
                        title: "Dose 2 recorded",
                        detail: viewModel.loggedDose2UnknownTime
                            ? "Recorded as taken (time unknown)."
                            : (viewModel.loggedDose2Approximate
                                ? "Estimated time: \(AppFormatters.shortTime.string(from: loggedDose2Time))."
                                : "Taken at \(AppFormatters.shortTime.string(from: loggedDose2Time)).")
                    )
                    if let interval = viewModel.recordedDoseIntervalText {
                        Text(interval)
                            .font(.subheadline)
                            .accessibilityIdentifier("morning-dose2-in-window")
                    }
                } else if viewModel.loggedDose2Skipped {
                    MorningCheckInDoseStatusRow(
                        title: "Dose 2 not taken — already recorded",
                        detail: "The omission is already recorded. Tap Edit doses above if you need to change it."
                    )
                    .accessibilityIdentifier("morning-dose2-omission-already-recorded")
                } else {
                    Text("Dose 2 wasn't logged last night. What happened?")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Picker("Dose 2 status", selection: dose2SegmentBinding) {
                        Text(Dose2ReconciliationChoice.leaveAsIs.rawValue).tag(Dose2ReconciliationChoice.leaveAsIs)
                        Text(Dose2ReconciliationChoice.taken.rawValue).tag(Dose2ReconciliationChoice.taken)
                        Text(Dose2ReconciliationChoice.skipped.rawValue).tag(Dose2ReconciliationChoice.skipped)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("morning-dose-2-outcome-picker")

                    switch viewModel.dose2Reconciliation {
                    case .leaveAsIs:
                        MorningCheckInDoseStatusRow(
                            title: "Leave unrecorded",
                            detail: "Leaves Dose 2 unrecorded (not skipped) and flags this night as Needs review in History."
                        )
                    case .taken, .takenUnknownTime:
                        Toggle(
                            "I took Dose 2, but I'm unsure of the time",
                            isOn: Binding(
                                get: { viewModel.dose2Reconciliation == .takenUnknownTime },
                                set: { unknown in
                                    viewModel.dose2Reconciliation = unknown ? .takenUnknownTime : .taken
                                    if unknown {
                                        viewModel.reconcileDose2Time = nil
                                        viewModel.hasUnconfirmedDose2Draft = false
                                    }
                                }
                            )
                        )
                        .font(.subheadline)
                        .accessibilityIdentifier("morning-dose-2-unknown-time-toggle")

                        if viewModel.dose2Reconciliation == .takenUnknownTime {
                            MorningCheckInDoseStatusRow(
                                title: "Took Dose 2 · time unknown",
                                detail: "Counted for dose log and bottle supply; excluded from measured interval statistics."
                            )
                        } else {
                            MorningDoseEstimateField(
                                dose: 2,
                                estimate: $viewModel.reconcileDose2Time,
                                allowedRange: viewModel.treatmentNightEstimateRange,
                                referenceDose1Time: viewModel.loggedDose1Time ?? (viewModel.reconcileDose1Taken ? viewModel.reconcileDose1Time : nil),
                                clock: SessionRepository.shared.clock,
                                isDraftingEstimate: $viewModel.hasUnconfirmedDose2Draft
                            )
                            if viewModel.isDose2EstimateBeforeDose1 {
                                Label(
                                    viewModel.doseOrderReview?.firstDoseToMove != nil
                                        ? "That time is earlier than Dose 1. If the saved entry was actually Dose 2, tap “This was Dose 2” in the Dose 1 card above."
                                        : "Dose 2 must be later than Dose 1. Tap Edit doses above to adjust both times together.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.footnote)
                                .foregroundStyle(.orange)
                            }
                            if viewModel.needsOutsideWindowEstimateConfirmation {
                                MorningOutsideWindowEstimateConfirmation(confirmed: $viewModel.outsideWindowEstimateConfirmed)
                            }
                        }
                        amountEditor(
                            label: "Dose 2 amount",
                            entry: $viewModel.dose2AmountEntry
                        )
                    case .skipped:
                        MorningCheckInDoseStatusRow(
                            title: "Mark Dose 2 skipped",
                            detail: "Records that Dose 2 was skipped and deducts 0 g for Dose 2 from bottle supply."
                        )
                    }
                }
            }
        }
    }

    private var dose2SegmentBinding: Binding<Dose2ReconciliationChoice> {
        Binding(
            get: {
                viewModel.dose2Reconciliation == .takenUnknownTime ? .taken : viewModel.dose2Reconciliation
            },
            set: { choice in
                viewModel.dose2Reconciliation = choice
                if choice != .taken {
                    viewModel.reconcileDose2Time = nil
                    viewModel.hasUnconfirmedDose2Draft = false
                }
            }
        )
    }

    @ViewBuilder
    private func amountEditor(label: String, entry: Binding<DoseAmountEntry>) -> some View {
        OptionalDoseAmountEditor(
            label: label, entry: entry,
            accessibilityPrefix: label.lowercased().replacingOccurrences(of: " ", with: "-")
        )
    }
}

/// The draft is owned by the form, including any temporarily invalid paste.
/// Grouping belongs only in formatted output. A comma can also be a decimal mark.
struct DoseAmountEntry: Equatable {
    static let bounds = 250...20_000
    private(set) var enabled: Bool
    var text: String

    init(amountMg: Int? = nil, confirmed: Bool = true) {
        enabled = confirmed && amountMg != nil
        text = amountMg.map(String.init) ?? ""
    }

    static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(trimmed), bounds.contains(value) else { return nil }
        return value
    }

    var amountMg: Int? { Self.parse(text) }
    var confirmedAmountMg: Int? { enabled ? amountMg : nil }
    var hasInvalidText: Bool {
        enabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amountMg == nil
    }
    static let correction = "Enter whole milligrams using digits only, without commas or decimal points. Leave blank if unknown."
    mutating func setEnabled(_ value: Bool) {
        enabled = value
        if !value { text = "" }
    }
}

struct OptionalDoseAmountEditor: View {
    let label: String
    @Binding var entry: DoseAmountEntry
    var warningThresholdMg: Int? = 9_000
    var accessibilityPrefix: String = "dose"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Record specific dose amount (optional)", isOn: Binding(
                get: { entry.enabled }, set: { entry.setEnabled($0) }
            ))
            .font(.subheadline)
            .accessibilityIdentifier("\(accessibilityPrefix)-amount-toggle")

            if entry.enabled {
                HStack(spacing: 8) {
                    Text(label)
                    Spacer()
                    TextField("mg taken", text: $entry.text)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 120)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("\(label) in milligrams")
                    .accessibilityIdentifier("\(accessibilityPrefix)-amount-input")
                    Text("mg")
                        .foregroundStyle(.secondary)
                }

                if let value = entry.confirmedAmountMg {
                    Stepper(value: Binding(
                        get: { value },
                        set: { updated in
                            entry.text = "\(updated)"
                        }
                    ), in: DoseAmountEntry.bounds, step: 250) {
                        Text("Confirmed: \(value.formatted(.number.grouping(.automatic))) mg")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let threshold = warningThresholdMg, value > threshold {
                        Text("\(label) is above \(threshold.formatted(.number.grouping(.automatic))) mg. Double-check before saving.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else if !entry.hasInvalidText {
                    Text("Amount stays unknown until you enter a value.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Enter 250 to 20000 mg using digits only. Clear the field if unknown.")
                        .accessibilityIdentifier("\(accessibilityPrefix)-amount-error")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}


/// The summary may change as dashboard data arrives. Questions remain available
/// for the same recorded outcome, without adding another medication event.
struct MorningDoseReasonSection: View {
    @ObservedObject var viewModel: MorningCheckInViewModel

    var body: some View {
        if viewModel.showsDose2TakenReason || viewModel.showsDose2SkippedReason {
            VStack(alignment: .leading, spacing: 10) {
                if viewModel.showsDose2SkippedReason {
                    Text("Why was Dose 2 skipped? (optional)")
                        .font(.subheadline.weight(.semibold))
                    OptionGrid(options: Dose2SkippedReason.allCases, selection: $viewModel.dose2SkippedReason)
                } else {
                    Text("What affected Dose 2 timing? (optional)")
                        .font(.subheadline.weight(.semibold))
                    Text("Use the time you actually took Dose 2. You can correct a recorded time in History.")
                        .font(.caption).foregroundStyle(.secondary)
                    OptionGrid(options: Dose2TakenReason.allCases, selection: $viewModel.dose2TakenReason)
                }
                TextField("Dose 2 reason notes (optional)", text: $viewModel.dose2ReasonNotes, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("morning-dose2-reason-notes")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
