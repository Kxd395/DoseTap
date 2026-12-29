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
            ) { message in
                viewModel.reloadAfterDoseEditorSave(feedback: message)
            }
            .nightModePresentation()
        }
    }

    private var compactSummaryBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Last Night's Doses")
                    .font(.subheadline.weight(.semibold))
                Text(compactSummaryDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("morning-dose2-in-window")
            }
            Spacer()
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
        if let interval = viewModel.recordedDoseIntervalText {
            return "Dose 1 \(d1) · Dose 2 \(d2) · \(interval)"
        }
        return "Dose 1 \(d1) · Dose 2 \(d2)"
    }

    private var auditHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text("Last Night's Doses")
                .font(.headline)
            Spacer()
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
                            amountMg: $viewModel.reconcileDose1AmountMg,
                            confirmed: $viewModel.didConfirmDose1Amount,
                            needsWarning: viewModel.reconcileDose1NeedsWarning
                        )
                    case .takenUnknownTime:
                        MorningCheckInDoseStatusRow(
                            title: "Took Dose 1 · time unknown",
                            detail: "Counted for dose log and bottle supply; excluded from measured interval statistics."
                        )
                        amountEditor(
                            label: "Dose 1 amount",
                            amountMg: $viewModel.reconcileDose1AmountMg,
                            confirmed: $viewModel.didConfirmDose1Amount,
                            needsWarning: viewModel.reconcileDose1NeedsWarning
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
                            amountMg: $viewModel.reconcileDose2AmountMg,
                            confirmed: $viewModel.didConfirmDose2Amount,
                            needsWarning: viewModel.reconcileDose2NeedsWarning
                        )
                    case .skipped:
                        MorningCheckInDoseStatusRow(
                            title: "Mark Dose 2 skipped",
                            detail: "Records that Dose 2 was skipped and deducts 0 g for Dose 2 from bottle supply."
                        )
                    }
                }

                if viewModel.showsDose2TakenReason {
                    Divider()
                    Text("What affected Dose 2 timing? (optional)")
                        .font(.subheadline.weight(.semibold))
                    Text("Check that the dose time is when you took it, not when you entered the record. Tap Edit doses above to correct an existing time.")
                        .font(.caption).foregroundStyle(.secondary)
                    OptionGrid(options: Dose2TakenReason.allCases, selection: $viewModel.dose2TakenReason)
                }

                if viewModel.showsDose2SkippedReason {
                    Divider()
                    Text("Why was Dose 2 skipped?")
                        .font(.subheadline.weight(.semibold))
                    OptionGrid(
                        options: Dose2SkippedReason.allCases,
                        selection: morningCheckInOptionalBinding(viewModel, \.dose2SkippedReason)
                    )
                }

                if viewModel.showsDose2TakenReason || viewModel.showsDose2SkippedReason {
                    TextField("Dose 2 reason notes (optional)", text: $viewModel.dose2ReasonNotes, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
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
    private func amountEditor(
        label: String,
        amountMg: Binding<Int?>,
        confirmed: Binding<Bool>,
        needsWarning _: Bool
    ) -> some View {
        OptionalDoseAmountEditor(
            label: label,
            confirmed: confirmed,
            amountMg: amountMg,
            warningThresholdMg: 9_000,
            accessibilityPrefix: label.lowercased().replacingOccurrences(of: " ", with: "-")
        )
    }
}

/// Explicit optional mg entry. Never prefills a planned dose or default amount;
/// leaving the field blank keeps the recorded amount unknown (`nil`).
struct OptionalDoseAmountEditor: View {
    static let minDoseAmountMg = 250
    static let maxDoseAmountMg = 20_000

    let label: String
    @Binding var confirmed: Bool
    @Binding var amountMg: Int?
    var warningThresholdMg: Int? = 9_000
    var accessibilityPrefix: String = "dose"
    @State private var rawText = ""

    static func parseEnteredAmountMg(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber), let value = Int(trimmed),
              (minDoseAmountMg...maxDoseAmountMg).contains(value) else {
            return nil
        }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Record specific dose amount (optional)", isOn: Binding(
                get: { confirmed },
                set: { enabled in
                    confirmed = enabled
                    if !enabled {
                        amountMg = nil
                        rawText = ""
                    } else if let existing = amountMg {
                        rawText = "\(existing)"
                    }
                }
            ))
            .font(.subheadline)
            .accessibilityIdentifier("\(accessibilityPrefix)-amount-toggle")

            if confirmed {
                HStack(spacing: 8) {
                    Text(label)
                    Spacer()
                    TextField("mg taken", text: Binding(
                        get: { rawText },
                        set: { newValue in
                            rawText = newValue
                            amountMg = Self.parseEnteredAmountMg(newValue)
                        }
                    ))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 120)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("\(label) in milligrams")
                    .accessibilityIdentifier("\(accessibilityPrefix)-amount-input")
                    Text("mg")
                        .foregroundStyle(.secondary)
                }

                if let value = amountMg {
                    Stepper(value: Binding(
                        get: { value },
                        set: { updated in
                            amountMg = updated
                            rawText = "\(updated)"
                        }
                    ), in: Self.minDoseAmountMg...Self.maxDoseAmountMg, step: 250) {
                        Text("Confirmed: \(value.formatted(.number.grouping(.automatic))) mg")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let threshold = warningThresholdMg, value > threshold {
                        Text("\(label) is above \(threshold.formatted(.number.grouping(.automatic))) mg. Double-check before saving.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else if rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Amount stays unknown until you enter a value.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Enter a whole number from \(Self.minDoseAmountMg) to \(Self.maxDoseAmountMg.formatted(.number.grouping(.automatic))) mg.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .onAppear {
            if let existing = amountMg {
                rawText = "\(existing)"
            }
        }
        .onChange(of: amountMg) { newValue in
            let expected = newValue.map(String.init) ?? ""
            if newValue != nil && rawText != expected {
                rawText = expected
            } else if newValue == nil && Self.parseEnteredAmountMg(rawText) != nil {
                rawText = ""
            }
        }
    }
}
