import DoseCore
import SwiftUI

/// Saves a Dose 1 → Dose 2 move + Dose 1 entry independently of the morning questionnaire.
struct DoseOrderCorrectionButton: View {
    let review: HistoryRecordSnapshot
    var surface: String = "morning_check_in"
    var source: String = "morning_reconciliation"
    var style: ButtonPresentation = .prominent
    let onSaved: (DoseActionCoordinator.ActionResult) -> Void
    @State private var showingCorrection = false

    enum ButtonPresentation {
        case prominent
        case bordered
        case plain
    }

    var body: some View {
        if let original = review.firstDoseToMove {
            buttonControl
                .accessibilityHint("Moves the saved Dose 1 entry to Dose 2 and lets you enter Dose 1.")
                .accessibilityIdentifier("correct-dose-order")
                .sheet(isPresented: $showingCorrection) {
                    DoseOrderCorrectionSheet(
                        review: review,
                        original: original,
                        surface: surface,
                        source: source
                    ) { result in
                        showingCorrection = false
                        onSaved(result)
                    }
                    .nightModePresentation()
                }
        }
    }

    @ViewBuilder
    private var buttonControl: some View {
        switch style {
        case .prominent:
            Button("This was Dose 2", systemImage: "arrow.left.arrow.right") {
                showingCorrection = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .bordered:
            Button("This was Dose 2", systemImage: "arrow.left.arrow.right") {
                showingCorrection = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .plain:
            Button("This was Dose 2") {
                showingCorrection = true
            }
        }
    }
}

private struct DoseOrderCorrectionSheet: View {
    @EnvironmentObject private var container: AppContainer
    @Environment(\.dismiss) private var dismiss
    let review: HistoryRecordSnapshot
    let original: DoseCore.StoredDoseEvent
    let surface: String
    let source: String
    let onSaved: (DoseActionCoordinator.ActionResult) -> Void

    @State private var firstTime: Date?
    @State private var adjustDose2 = false
    @State private var dose2Time: Date
    @State private var unknown = false
    @State private var outsideConfirmed = false
    @State private var saving = false
    @State private var error: String?

    init(
        review: HistoryRecordSnapshot,
        original: DoseCore.StoredDoseEvent,
        surface: String,
        source: String,
        onSaved: @escaping (DoseActionCoordinator.ActionResult) -> Void
    ) {
        self.review = review
        self.original = original
        self.surface = surface
        self.source = source
        self.onSaved = onSaved
        _dose2Time = State(initialValue: original.timestamp)
    }

    private var bounds: ClosedRange<Date> {
        container.sessionRepository.treatmentNightEstimateBounds(for: review.sessionDate)
    }

    private var effectiveDose2Time: Date {
        adjustDose2 ? dose2Time : original.timestamp
    }

    private var pickerBounds: ClosedRange<Date> {
        let upper = max(bounds.lowerBound, min(bounds.upperBound, effectiveDose2Time))
        return bounds.lowerBound...upper
    }

    private var spansMidnight: Bool {
        !Calendar.current.isDate(bounds.lowerBound, inSameDayAs: pickerBounds.upperBound)
    }

    private var quickOffsetsMinutes: [(label: String, minutes: Int)] {
        [
            ("−2h45", 165),
            ("−3h", 180),
            ("−3h30", 210),
            ("−4h", 240)
        ]
    }

    private var timing: MedicationTiming? {
        guard !unknown, let firstTime, firstTime < effectiveDose2Time else { return nil }
        return MedicationTiming.classify(dose1: firstTime, dose2: effectiveDose2Time)
    }

    private var intervalMinutes: Int? {
        guard !unknown, let firstTime, firstTime < effectiveDose2Time else { return nil }
        return Int(effectiveDose2Time.timeIntervalSince(firstTime) / 60)
    }

    private var needsWarning: Bool { timing == .early || timing == .late }
    private var canSave: Bool { (unknown || timing != nil) && (!needsWarning || outsideConfirmed) && !saving }

    var body: some View {
        NavigationStack {
            Form {
                Section("Dose 2 (moved from Dose 1)") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(original.hasApproximateOccurrence ? "Estimated time" : "Recorded time")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(effectiveDose2Time.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                        Button(adjustDose2 ? "Done" : "Adjust") {
                            adjustDose2.toggle()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("dose-order-adjust-dose2")
                    }

                    if adjustDose2 {
                        DatePicker(
                            "Dose 2 time",
                            selection: $dose2Time,
                            in: bounds,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .onChange(of: dose2Time) { newValue in
                            let rounded = Calendar.current.dateInterval(of: .minute, for: newValue)?.start ?? newValue
                            if rounded != newValue { dose2Time = rounded }
                            if let first = firstTime, first >= rounded {
                                firstTime = nil
                            }
                            outsideConfirmed = false
                        }
                    }
                }

                Section("Dose 1 (taken earlier)") {
                    Toggle("I took Dose 1 but don’t know the time", isOn: $unknown)
                        .accessibilityIdentifier("dose-order-unknown")

                    if !unknown {
                        // Compact single-row quick chips cross midnight cleanly while keeping the wheel unobstructed.
                        HStack(spacing: 6) {
                            ForEach(quickOffsetsMinutes, id: \.minutes) { option in
                                let candidate = Calendar.current.dateInterval(
                                    of: .minute,
                                    for: effectiveDose2Time.addingTimeInterval(-Double(option.minutes) * 60)
                                )?.start ?? effectiveDose2Time.addingTimeInterval(-Double(option.minutes) * 60)
                                let valid = bounds.contains(candidate) && candidate < effectiveDose2Time
                                let selected = firstTime.map { abs($0.timeIntervalSince(candidate)) < 60 } ?? false
                                Button {
                                    firstTime = candidate
                                    outsideConfirmed = false
                                } label: {
                                    VStack(spacing: 1) {
                                        Text(option.label)
                                            .font(.caption.weight(.semibold))
                                        Text(candidate.formatted(date: .omitted, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(selected ? .white.opacity(0.9) : .secondary)
                                    }
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(selected ? .accentColor : Color(.systemGray5))
                                .foregroundStyle(selected ? .white : .primary)
                                .disabled(!valid)
                                .accessibilityIdentifier("dose-order-quick-\(option.minutes)")
                            }
                        }

                        DatePicker("Approximate time", selection: Binding(
                            get: { firstTime ?? pickerBounds.upperBound },
                            set: {
                                firstTime = Calendar.current.dateInterval(of: .minute, for: $0)?.start ?? $0
                                outsideConfirmed = false
                            }
                        ), in: pickerBounds, displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.wheel)
                        .accessibilityIdentifier("dose-order-time")

                        if spansMidnight {
                            let eveningDay = Calendar.current.startOfDay(for: bounds.lowerBound)
                            let morningDay = Calendar.current.startOfDay(for: pickerBounds.upperBound)
                            let activeDay = Calendar.current.startOfDay(for: firstTime ?? pickerBounds.upperBound)
                            HStack(spacing: 8) {
                                daySwitchButton(
                                    title: "\(eveningDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) (evening)",
                                    isSelected: firstTime != nil && Calendar.current.isDate(activeDay, inSameDayAs: eveningDay),
                                    targetDay: eveningDay,
                                    defaultHour: 23,
                                    defaultMinute: 0
                                )
                                daySwitchButton(
                                    title: "\(morningDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) (after midnight)",
                                    isSelected: firstTime != nil && Calendar.current.isDate(activeDay, inSameDayAs: morningDay),
                                    targetDay: morningDay,
                                    defaultHour: 0,
                                    defaultMinute: 30
                                )
                            }
                        }
                    }
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("dose-order-error")
                    }
                }
            }
            .navigationTitle("Correct dose order")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                        .accessibilityIdentifier("cancel-dose-order")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    liveSummaryBanner
                    if needsWarning {
                        MorningOutsideWindowEstimateConfirmation(confirmed: $outsideConfirmed)
                    }
                    Button {
                        save()
                    } label: {
                        Text(saving ? "Saving…" : "Save both doses")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .accessibilityIdentifier("save-dose-order")
                }
                .padding()
                .background(.bar)
            }
        }
        .interactiveDismissDisabled(saving)
        .onChange(of: unknown) { _ in outsideConfirmed = false }
        .onChange(of: adjustDose2) { _ in outsideConfirmed = false }
    }

    private func daySwitchButton(
        title: String,
        isSelected: Bool,
        targetDay: Date,
        defaultHour: Int,
        defaultMinute: Int
    ) -> some View {
        Button {
            let calendar = Calendar.current
            let base = firstTime ?? pickerBounds.upperBound
            let comps = calendar.dateComponents([.hour, .minute], from: base)
            let target: Date
            if let sameClock = calendar.date(
                bySettingHour: comps.hour ?? defaultHour,
                minute: comps.minute ?? defaultMinute,
                second: 0,
                of: targetDay
            ), pickerBounds.contains(sameClock), sameClock < effectiveDose2Time {
                target = sameClock
            } else {
                let fallback = calendar.date(
                    bySettingHour: defaultHour,
                    minute: defaultMinute,
                    second: 0,
                    of: targetDay
                ) ?? pickerBounds.lowerBound
                let ceiling = effectiveDose2Time.addingTimeInterval(-60)
                target = min(max(fallback, pickerBounds.lowerBound), max(pickerBounds.lowerBound, ceiling))
            }
            firstTime = Calendar.current.dateInterval(of: .minute, for: target)?.start ?? target
            outsideConfirmed = false
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered)
        .tint(isSelected ? .accentColor : .secondary)
    }

    @ViewBuilder
    private var liveSummaryBanner: some View {
        if unknown {
            Label(
                "Dose 1: Time unknown → Dose 2: \(effectiveDose2Time.formatted(date: .omitted, time: .shortened))",
                systemImage: "checkmark.circle.fill"
            )
            .font(.footnote.weight(.medium))
            .foregroundStyle(.green)
        } else if let firstTime, let minutes = intervalMinutes, let timing {
            let statusText = timing == .inWindow ? "In window" : (timing == .early ? "Early" : "Late")
            let color: Color = timing == .inWindow ? .green : .orange
            Label(
                "Dose 1 \(firstTime.formatted(date: .omitted, time: .shortened)) → Dose 2 \(effectiveDose2Time.formatted(date: .omitted, time: .shortened)) · \(TimeIntervalMath.formatMinutes(minutes)) (\(statusText))",
                systemImage: timing == .inWindow ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            )
            .font(.footnote.weight(.medium))
            .foregroundStyle(color)
        } else {
            Label("Choose a Dose 1 time before \(effectiveDose2Time.formatted(date: .omitted, time: .shortened)).", systemImage: "clock")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard canSave else { return }
        saving = true
        error = nil
        Task { @MainActor in
            let result = await container.doseCoordinator.correctMorningDoseOrder(
                review: review,
                firstTime: unknown ? nil : firstTime,
                outsideWindowConfirmed: outsideConfirmed,
                secondTime: adjustDose2 ? dose2Time : nil,
                surface: surface,
                source: source
            )
            saving = false
            switch result {
            case .success, .attentionRequired: onSaved(result)
            case .blocked(let message), .retryRequired(let message): error = message
            case .needsConfirm: error = "Review both doses before saving."
            }
        }
    }
}
