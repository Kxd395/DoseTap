import DoseCore
import SwiftUI

/// Existing instants are evidence. Only a new picker selection is minute-granular.
/// The preview, warning, validation and write all use the same draft.
@MainActor
struct NightDoseEditorDraft {
    enum Dose1Mode: String, CaseIterable, Identifiable {
        case taken = "Taken"
        case unknownTime = "Unsure of time"
        case skipped = "No med"
        case unrecorded = "None"

        var id: String { rawValue }
    }

    enum Dose2Mode: String, CaseIterable, Identifiable {
        case taken = "Taken"
        case unknownTime = "Unsure of time"
        case skipped = "Skipped"
        case unrecorded = "None"

        var id: String { rawValue }
    }

    var dose1Mode: Dose1Mode = .unrecorded
    var dose1Time: Date = Date()
    var dose1Approximate = false
    var dose1AmountEntry = DoseAmountEntry()

    var dose2Mode: Dose2Mode = .unrecorded
    var dose2Time: Date = Date()
    var dose2Approximate = false
    var dose2AmountEntry = DoseAmountEntry()

    init() {}

    init(snapshot: HistoryRecordSnapshot, bounds: ClosedRange<Date>, targetSeconds: TimeInterval) {
        func clampToBounds(_ date: Date) -> Date {
            let minute = Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
            return min(bounds.upperBound, max(bounds.lowerBound, minute))
        }
        let defaultD1 = clampToBounds(bounds.lowerBound.addingTimeInterval(6 * 3600)) // 22:00
        let defaultD2 = clampToBounds(defaultD1.addingTimeInterval(targetSeconds))

        if let d1 = snapshot.events.first(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 }) {
            if d1.hasUnknownOccurrenceTime {
                dose1Mode = .unknownTime
                dose1Time = defaultD1
            } else {
                dose1Mode = .taken
                dose1Time = d1.timestamp
                dose1Approximate = d1.hasApproximateOccurrence
            }
            if let amt = MorningCheckInViewModel.parseDoseAmount(from: snapshot.events, eventType: "dose1") {
                dose1AmountEntry = DoseAmountEntry(amountMg: amt)
            }
        } else if snapshot.events.contains(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1Skipped }) {
            dose1Mode = .skipped
            dose1Time = defaultD1
        } else {
            dose1Mode = .unrecorded
            dose1Time = defaultD1
        }

        if let d2 = snapshot.events.first(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2 }) {
            if d2.hasUnknownOccurrenceTime {
                dose2Mode = .unknownTime
                dose2Time = defaultD2
            } else {
                dose2Mode = .taken
                dose2Time = d2.timestamp
                dose2Approximate = d2.hasApproximateOccurrence
            }
            if let amt = MorningCheckInViewModel.parseDoseAmount(from: snapshot.events, eventType: "dose2") {
                dose2AmountEntry = DoseAmountEntry(amountMg: amt)
            }
        } else if snapshot.events.contains(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2Skipped }) {
            dose2Mode = .skipped
            dose2Time = defaultD2
        } else {
            dose2Mode = .unrecorded
            dose2Time = clampToBounds(dose1Time.addingTimeInterval(targetSeconds))
        }
    }

    func makePlan(reason: String, outsideWindowConfirmed: Bool) -> NightDoseEditPlan {
        let d1: NightDose1State
        switch dose1Mode {
        case .unrecorded:
            d1 = .unrecorded
        case .skipped:
            d1 = .skipped
        case .taken:
            d1 = .taken(
                at: dose1Time,
                approximate: dose1Approximate,
                amountMg: dose1AmountEntry.confirmedAmountMg
            )
        case .unknownTime:
            d1 = .takenUnknownTime(amountMg: dose1AmountEntry.confirmedAmountMg)
        }

        let d2: NightDose2State
        if !d1.isTaken {
            d2 = .unrecorded
        } else {
            switch dose2Mode {
            case .unrecorded:
                d2 = .unrecorded
            case .skipped:
                d2 = .skipped
            case .taken:
                d2 = .taken(
                    at: dose2Time,
                    approximate: dose2Approximate,
                    amountMg: dose2AmountEntry.confirmedAmountMg
                )
            case .unknownTime:
                d2 = .takenUnknownTime(amountMg: dose2AmountEntry.confirmedAmountMg)
            }
        }

        return NightDoseEditPlan(
            dose1: d1,
            dose2: d2,
            reason: reason,
            outsideWindowConfirmed: outsideWindowConfirmed
        )
    }
}

/// Unified night-level dose editor used across Morning Check-In, Tonight, and History.
/// Edits Dose 1 and Dose 2 together in one atomic transaction, supports 1-tap Move/Swap,
/// midnight-safe time picking, unknown-time recording, and 1-tap audit reasons.
struct NightDosesEditorSheet: View {
    @EnvironmentObject private var container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let sessionDate: String
    var surface: String = "history_editor"
    var source: String = "history_user_review"
    var onSaved: (DoseActionCoordinator.ActionResult) -> Void = { _ in }

    private static let quickReasons = [
        "Logged Dose 2 as Dose 1",
        "Forgot to log",
        "Wrong time",
        "Swapped Dose 1 & Dose 2",
        "Mistap"
    ]

    @State private var review: HistoryRecordSnapshot?
    @State private var loadError: String?

    @State private var draft = NightDoseEditorDraft()
    @State private var reason = ""
    @State private var outsideWindowConfirmed = false
    @State private var saving = false
    @State private var saveError: String?
    @State private var initialized = false

    private var now: Date { container.dateProvider.now() }

    private var bounds: ClosedRange<Date> {
        container.sessionRepository.treatmentNightEstimateBounds(for: sessionDate, now: now)
    }

    private var spansMidnight: Bool {
        !Calendar.current.isDate(bounds.lowerBound, inSameDayAs: bounds.upperBound)
    }

    private var nightPlan: NightDoseEditPlan {
        draft.makePlan(reason: reason, outsideWindowConfirmed: outsideWindowConfirmed)
    }

    private var validationError: String? {
        guard let review else { return loadError ?? "Loading night records…" }
        if [.taken, .unknownTime].contains(draft.dose1Mode), draft.dose1AmountEntry.hasInvalidText {
            return "Dose 1. " + DoseAmountEntry.correction
        }
        if [.taken, .unknownTime].contains(draft.dose1Mode),
           [.taken, .unknownTime].contains(draft.dose2Mode), draft.dose2AmountEntry.hasInvalidText {
            return "Dose 2. " + DoseAmountEntry.correction
        }
        return nightPlan.validationError(existing: review.events, bounds: bounds, now: now)
    }

    private var canMoveDose1ToDose2: Bool {
        draft.dose1Mode == .taken && draft.dose2Mode == .unrecorded
    }

    private var canSwapBothDoses: Bool {
        draft.dose1Mode == .taken && draft.dose2Mode == .taken
    }

    var body: some View {
        NavigationStack {
            Form {
                if let loadError {
                    Section("Unable to load night") {
                        Label(loadError, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Button("Retry") { load() }
                    }
                } else {
                    summarySection
                    quickOrderSection
                    dose1Section
                    if draft.dose1Mode == .taken || draft.dose1Mode == .unknownTime {
                        dose2Section
                    }
                    reasonSection
                    if let saveError {
                        Section {
                            Label(saveError, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .accessibilityIdentifier("night-doses-error")
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit Night Doses")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                        .accessibilityIdentifier("night-doses-cancel")
                }
            }
            .safeAreaInset(edge: .bottom) {
                pinnedFooter
            }
        }
        .interactiveDismissDisabled(saving)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            load()
        }
        .onChange(of: draft.dose1Time) { _ in outsideWindowConfirmed = false; saveError = nil }
        .onChange(of: draft.dose2Time) { _ in outsideWindowConfirmed = false; saveError = nil }
        .onChange(of: draft.dose1Mode) { newMode in
            outsideWindowConfirmed = false
            saveError = nil
            if newMode == .skipped || newMode == .unrecorded {
                draft.dose2Mode = .unrecorded
            }
        }
        .onChange(of: draft.dose2Mode) { _ in
            outsideWindowConfirmed = false
            saveError = nil
        }
    }

    // MARK: - Sections

    private var summarySection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Treatment night \(sessionDate)")
                        .font(.subheadline.weight(.semibold))
                    Text(summarySubtitle)
                        .font(.caption)
                        .foregroundStyle(summaryColor)
                }
                Spacer()
                Image(systemName: summaryIcon)
                    .font(.title3)
                    .foregroundStyle(summaryColor)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("night-doses-summary")
        }
    }

    @ViewBuilder
    private var quickOrderSection: some View {
        if canMoveDose1ToDose2 {
            Section("Quick Fix") {
                Button {
                    moveDose1ToDose2()
                } label: {
                    Label("Move Dose 1 (\(draft.dose1Time.formatted(date: .omitted, time: .shortened))) → Dose 2", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .accessibilityIdentifier("night-doses-move-d1-to-d2")
                Text("Use this if you missed logging Dose 1 and accidentally logged Dose 2 as Dose 1. We’ll shift that time to Dose 2 so you can set Dose 1.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if canSwapBothDoses {
            Section("Quick Fix") {
                Button {
                    swapDoses()
                } label: {
                    Label("Swap Dose 1 ↔ Dose 2", systemImage: "arrow.up.arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .accessibilityIdentifier("night-doses-swap")
            }
        }
    }

    private var dose1Section: some View {
        Section("Dose 1") {
            Picker("Dose 1 status", selection: $draft.dose1Mode) {
                ForEach(NightDoseEditorDraft.Dose1Mode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("night-doses-d1-mode")

            switch draft.dose1Mode {
            case .taken:
                if draft.dose2Mode == .taken {
                    relativeChips(
                        title: "Quick set before Dose 2",
                        anchor: draft.dose2Time,
                        offsetsMinutes: [-165, -180, -210, -240],
                        selection: $draft.dose1Time
                    )
                }
                midnightSafeTimeControls(
                    label: "Dose 1 time",
                    time: $draft.dose1Time,
                    accessibilityID: "night-doses-d1-time"
                )
                Toggle("Approximate time", isOn: $draft.dose1Approximate)
                    .font(.subheadline)
                amountRow(
                    label: "Dose 1 amount",
                    entry: $draft.dose1AmountEntry
                )
            case .unknownTime:
                Text("Counted for dose count and bottle supply; excluded from measured interval charts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                amountRow(
                    label: "Dose 1 amount",
                    entry: $draft.dose1AmountEntry
                )
            case .skipped:
                Text("Records an explicit “No medication tonight” outcome and deducts 0 g from bottle supply.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .unrecorded:
                Text("Leaves Dose 1 unrecorded (not skipped).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var dose2Section: some View {
        Section("Dose 2") {
            Picker("Dose 2 status", selection: Binding(
                get: { draft.dose2Mode },
                set: { choice in
                    if choice == .taken && draft.dose2Mode != .taken && draft.dose1Mode == .taken &&
                        draft.dose2Time <= draft.dose1Time {
                        let target = Double(container.sessionRepository.activeDoseTargetMinutes) * 60
                        draft.dose2Time = clampToBounds(draft.dose1Time.addingTimeInterval(target))
                    }
                    draft.dose2Mode = choice
                }
            )) {
                ForEach(NightDoseEditorDraft.Dose2Mode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("night-doses-d2-mode")

            switch draft.dose2Mode {
            case .taken:
                if draft.dose1Mode == .taken {
                    relativeChips(
                        title: "Quick set after Dose 1",
                        anchor: draft.dose1Time,
                        offsetsMinutes: [165, 180, 210, 240],
                        selection: $draft.dose2Time
                    )
                }
                midnightSafeTimeControls(
                    label: "Dose 2 time",
                    time: $draft.dose2Time,
                    accessibilityID: "night-doses-d2-time"
                )
                Toggle("Approximate time", isOn: $draft.dose2Approximate)
                    .font(.subheadline)
                amountRow(
                    label: "Dose 2 amount",
                    entry: $draft.dose2AmountEntry
                )
            case .unknownTime:
                Text("Counted for dose count and bottle supply; excluded from measured interval charts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                amountRow(
                    label: "Dose 2 amount",
                    entry: $draft.dose2AmountEntry
                )
            case .skipped:
                Text("Records that Dose 2 was explicitly skipped (0 g deducted for Dose 2).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .unrecorded:
                Text("Leaves Dose 2 unrecorded (flagged as Needs review in History).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var reasonSection: some View {
        Section("Reason for update (required for audit log)") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.quickReasons, id: \.self) { chip in
                        let selected = reason.trimmingCharacters(in: .whitespacesAndNewlines) == chip
                        Button(chip) {
                            reason = chip
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.borderedProminent)
                        .tint(selected ? .accentColor : Color(.systemGray5))
                        .foregroundStyle(selected ? .white : .primary)
                        .accessibilityIdentifier("night-doses-reason-chip-\(chip)")
                    }
                }
                .padding(.vertical, 2)
            }

            TextField("Or type a short reason…", text: $reason, axis: .vertical)
                .lineLimit(1...3)
                .accessibilityIdentifier("night-doses-reason-input")
        }
    }

    private var pinnedFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if nightPlan.needsOutsideWindowConfirmation {
                MorningOutsideWindowEstimateConfirmation(confirmed: $outsideWindowConfirmed)
            }
            if let validationError, !(nightPlan.needsOutsideWindowConfirmation && !outsideWindowConfirmed) {
                Label(validationError, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("night-doses-validation")
            }
            Button {
                save()
            } label: {
                Text(saving ? "Saving…" : "Save Night Doses")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(saving || validationError != nil)
            .accessibilityIdentifier("night-doses-save")
        }
        .padding()
        .background(.bar)
    }

    // MARK: - Controls

    @ViewBuilder
    private func midnightSafeTimeControls(
        label: String,
        time: Binding<Date>,
        accessibilityID: String
    ) -> some View {
        if spansMidnight {
            let eveningDay = Calendar.current.startOfDay(for: bounds.lowerBound)
            let morningDay = Calendar.current.startOfDay(for: bounds.upperBound)
            let isEvening = Calendar.current.isDate(time.wrappedValue, inSameDayAs: eveningDay)
            Picker("Day", selection: Binding(
                get: { isEvening ? 0 : 1 },
                set: { idx in
                    let targetDay = idx == 0 ? eveningDay : morningDay
                    let cal = Calendar.current
                    let comps = cal.dateComponents([.hour, .minute], from: time.wrappedValue)
                    let candidate = cal.date(
                        bySettingHour: comps.hour ?? (idx == 0 ? 22 : 2),
                        minute: comps.minute ?? 0,
                        second: 0,
                        of: targetDay
                    ) ?? targetDay
                    time.wrappedValue = clampToBounds(candidate)
                }
            )) {
                Text("\(eveningDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) (evening)").tag(0)
                Text("\(morningDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) (after midnight)").tag(1)
            }
            .pickerStyle(.segmented)
        }

        DatePicker(
            label,
            selection: Binding(
                get: { min(bounds.upperBound, max(bounds.lowerBound, time.wrappedValue)) },
                set: { selected in
                    guard !Calendar.current.isDate(time.wrappedValue, equalTo: selected, toGranularity: .minute) else { return }
                    time.wrappedValue = clampToBounds(selected)
                }
            ),
            in: bounds,
            displayedComponents: [.hourAndMinute]
        )
        .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private func relativeChips(
        title: String,
        anchor: Date,
        offsetsMinutes: [Int],
        selection: Binding<Date>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(offsetsMinutes, id: \.self) { offset in
                        let candidate = anchor.addingTimeInterval(Double(offset) * 60)
                        let valid = bounds.contains(candidate) && candidate <= now
                        let selected = abs(selection.wrappedValue.timeIntervalSince(candidate)) < 1
                        let minutes = abs(offset)
                        let text = "\(minutes / 60)h" + (minutes % 60 > 0 ? " \(minutes % 60)m" : "")
                        Button {
                            selection.wrappedValue = candidate
                        } label: {
                            VStack(spacing: 1) {
                                Text(offset < 0 ? "−\(text)" : "+\(text)")
                                    .font(.caption.weight(.semibold))
                                Text(candidate.formatted(date: .omitted, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(selected ? .white.opacity(0.9) : .secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(selected ? .accentColor : Color(.systemGray5))
                        .foregroundStyle(selected ? .white : .primary)
                        .disabled(!valid)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func amountRow(label: String, entry: Binding<DoseAmountEntry>) -> some View {
        OptionalDoseAmountEditor(
            label: label,
            entry: entry,
            warningThresholdMg: 9_000,
            accessibilityPrefix: label.lowercased().replacingOccurrences(of: " ", with: "-")
        )
    }

    // MARK: - Summary Helpers

    private var summarySubtitle: String {
        if draft.dose1Mode == .skipped {
            return "No medication tonight (0 g)"
        }
        if draft.dose1Mode == .unrecorded {
            return "No doses recorded"
        }
        func clock(_ date: Date) -> String {
            let hasSeconds = Calendar.current.component(.second, from: date) != 0
            return date.formatted(date: .omitted, time: hasSeconds ? .standard : .shortened)
        }
        let d1Text = draft.dose1Mode == .unknownTime ? "Time unknown" : clock(draft.dose1Time)
        switch draft.dose2Mode {
        case .unrecorded:
            return "Dose 1: \(d1Text) · Dose 2: Not logged"
        case .skipped:
            return "Dose 1: \(d1Text) · Dose 2: Skipped"
        case .unknownTime:
            return "Dose 1: \(d1Text) · Dose 2: Time unknown"
        case .taken:
            let d2Text = clock(draft.dose2Time)
            if draft.dose1Mode == .taken {
                let elapsed = draft.dose2Time.timeIntervalSince(draft.dose1Time)
                if elapsed <= 0 {
                    return "Dose 1 (\(d1Text)) must be before Dose 2 (\(d2Text))"
                }
                let minutes = TimeIntervalMath.formatMinutes(Int(elapsed) / 60)
                let seconds = Int(elapsed) % 60
                let interval = seconds == 0 ? minutes : "\(minutes) \(seconds)s"
                let timing = nightPlan.timing
                let tag = timing == .inWindow ? "In window" : (timing == .early ? "Early" : "Late")
                return "\(d1Text) → \(d2Text) · \(interval) (\(tag))"
            }
            return "Dose 1: \(d1Text) · Dose 2: \(d2Text)"
        }
    }

    private var summaryColor: Color {
        if let timing = nightPlan.timing {
            switch timing {
            case .inWindow: return .green
            case .early, .late: return .orange
            case .invalid: return .red
            }
        }
        if draft.dose1Mode == .taken && draft.dose2Mode == .unrecorded { return .orange }
        return .secondary
    }

    private var summaryIcon: String {
        if let timing = nightPlan.timing {
            switch timing {
            case .inWindow: return "checkmark.circle.fill"
            case .early, .late: return "exclamationmark.triangle.fill"
            case .invalid: return "xmark.octagon.fill"
            }
        }
        return draft.dose1Mode == .skipped ? "moon.zzz.fill" : "clock.badge.checkmark"
    }

    // MARK: - Actions

    private func moveDose1ToDose2() {
        let movedTime = draft.dose1Time
        let movedApprox = draft.dose1Approximate
        let movedAmount = draft.dose1AmountEntry

        draft.dose2Mode = .taken
        draft.dose2Time = movedTime
        draft.dose2Approximate = movedApprox
        draft.dose2AmountEntry = movedAmount

        let target = Double(container.sessionRepository.activeDoseTargetMinutes) * 60
        draft.dose1Time = clampToBounds(movedTime.addingTimeInterval(-target))
        draft.dose1Approximate = true
        draft.dose1AmountEntry = DoseAmountEntry()
        if reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reason = "Logged Dose 2 as Dose 1"
        }
        outsideWindowConfirmed = false
    }

    private func swapDoses() {
        let (t1, a1, entry1) = (draft.dose1Time, draft.dose1Approximate, draft.dose1AmountEntry)
        draft.dose1Time = draft.dose2Time
        draft.dose1Approximate = draft.dose2Approximate
        draft.dose1AmountEntry = draft.dose2AmountEntry

        draft.dose2Time = t1
        draft.dose2Approximate = a1
        draft.dose2AmountEntry = entry1

        if reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reason = "Swapped Dose 1 & Dose 2"
        }
        outsideWindowConfirmed = false
    }

    private func load() {
        do {
            let snapshot = try container.sessionRepository.historySnapshot(sessionDate: sessionDate)
            review = snapshot
            loadError = nil

            draft = NightDoseEditorDraft(
                snapshot: snapshot, bounds: bounds,
                targetSeconds: Double(container.sessionRepository.activeDoseTargetMinutes) * 60
            )
        } catch let failure as MedicationStorageInjectedFailure {
            review = nil
            loadError = failure.detail
        } catch {
            review = nil
            loadError = error.localizedDescription
        }
    }

    private func save() {
        guard scenePhase == .active, !saving, let review, validationError == nil else { return }
        saving = true
        saveError = nil
        let plan = nightPlan
        Task { @MainActor in
            let result = await container.doseCoordinator.saveNightDoseEditPlan(
                plan,
                review: review,
                surface: surface,
                source: source
            )
            saving = false
            switch result {
            case .success, .attentionRequired:
                onSaved(result)
                dismiss()
            case .blocked(let message), .retryRequired(let message):
                saveError = message
            case .needsConfirm:
                saveError = "Review both doses before saving."
            }
        }
    }

    private func clampToBounds(_ date: Date) -> Date {
        min(bounds.upperBound, max(bounds.lowerBound, roundedToMinute(date)))
    }

    private func roundedToMinute(_ date: Date) -> Date {
        Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
    }
}
