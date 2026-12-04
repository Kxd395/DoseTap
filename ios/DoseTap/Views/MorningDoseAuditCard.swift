//
//  MorningDoseAuditCard.swift
//  DoseTap
//
//  Top-pinned morning wake-up dose audit card (DOSETAP-103).
//  Shows a compact summary on complete normal nights and expands with explicit
//  missing-dose choices when Dose 1 or Dose 2 was not logged.
//

import SwiftUI
import DoseCore

struct MorningDoseAuditCard: View {
    @ObservedObject var viewModel: MorningCheckInViewModel

    var body: some View {
        VStack(spacing: 16) {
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
    }

    private var compactSummaryBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundColor(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Last Night's Doses")
                    .font(.subheadline.weight(.semibold))
                Text(compactSummaryDetail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
        .accessibilityIdentifier("morning-dose2-in-window")
    }

    private var compactSummaryDetail: String {
        if viewModel.loggedDose1Skipped {
            return "No medication tonight (explicitly recorded)"
        }
        let d1 = viewModel.loggedDose1Time.map { AppFormatters.shortTime.string(from: $0) } ?? "—"
        let d2: String
        if let second = viewModel.loggedDose2Time {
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
                .foregroundColor(.orange)
            Text("Last Night's Doses")
                .font(.headline)
            Spacer()
            if viewModel.hasUntouchedMissingDose {
                Text("Needs review")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.orange.opacity(0.18)))
                    .foregroundColor(.orange)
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
                } else if viewModel.loggedDose1Skipped {
                    MorningCheckInDoseStatusRow(
                        title: "No medication tonight — already recorded",
                        detail: "Zero medication recorded for this treatment night. Use History for corrections."
                    )
                } else {
                    Text("Dose 1 wasn't logged last night. What happened?")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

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
                            allowedRange: viewModel.treatmentNightEstimateRange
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
                        detail: "The omission is already recorded. These morning answers do not repeat it or create an administration. Use History for corrections."
                    )
                    .accessibilityIdentifier("morning-dose2-omission-already-recorded")
                } else {
                    Text("Dose 2 wasn't logged last night. What happened?")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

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
                                    if unknown { viewModel.reconcileDose2Time = nil }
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
                                allowedRange: viewModel.treatmentNightEstimateRange
                            )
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
                    Text("Check that the dose time is when you took it, not when you entered the record. Use History to correct an existing dose time.")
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
                if choice != .taken { viewModel.reconcileDose2Time = nil }
            }
        )
    }

    @ViewBuilder
    private func amountEditor(
        label: String,
        amountMg: Binding<Int>,
        confirmed: Binding<Bool>,
        needsWarning: Bool
    ) -> some View {
        Toggle("Record specific dose amount (optional)", isOn: confirmed)
            .font(.subheadline)
        if confirmed.wrappedValue {
            Stepper(value: amountMg, in: 250...20_000, step: 250) {
                HStack {
                    Text(label)
                    Spacer()
                    Text("\(amountMg.wrappedValue.formatted(.number.grouping(.automatic))) mg")
                        .foregroundColor(.secondary)
                }
            }
            if needsWarning {
                Text("\(label) is above 9,000 mg. Double-check before saving.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
    }
}
