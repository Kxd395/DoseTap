import SwiftUI
import DoseCore

/// Confirmation describes an occurrence. No timer, alarm or wake selection writes a dose.
struct BedtimeDose2Sheet: View {
    let review: DoseActionCoordinator.BedtimeDose2Review
    let coordinator: DoseActionCoordinator
    let onCommitted: (DoseActionCoordinator.ActionResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @State private var earlier: Date?
    @State private var wake: Dose2WakeKind = .unknown
    @State private var saving = false
    @State private var error: String?

    init(
        review: DoseActionCoordinator.BedtimeDose2Review,
        coordinator: DoseActionCoordinator,
        onCommitted: @escaping (DoseActionCoordinator.ActionResult) -> Void
    ) {
        self.review = review
        self.coordinator = coordinator
        self.onCommitted = onCommitted
        self._earlier = State(initialValue: review.initialEarlier)
        self._wake = State(initialValue: review.initialWake)
    }

    private var displayedTime: Date { earlier ?? review.openedAt }
    private var timing: MedicationTiming { .classify(dose1: review.dose1Time, dose2: displayedTime) }
    private var warning: WorkWakeWarning? { review.warning(at: displayedTime) }
    private var valid: Bool {
        displayedTime > review.dose1Time && displayedTime <= coordinator.dateProvider.now()
    }
    private var label: String {
        switch timing {
        case .early: return "Record Early Dose 2"
        case .late: return "Record Late Dose 2"
        case .inWindow, .invalid: return "Record Dose 2"
        }
    }
    private var notice: String {
        switch timing {
        case .early: return "Early. Only log a dose already taken."
        case .late: return "Late. Only log a dose already taken."
        case .inWindow, .invalid: return "In window. Only log a dose already taken."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if review.skipOnly {
                    Section {
                        Text("Dose 2 not taken?").font(.title2.bold())
                        Text("Marking it missed stops the Dose 2 reminders. You can add details in Morning Check-In.")
                    }
                } else {
                    Section {
                        Text(notice)
                            .font(.headline)
                            .foregroundStyle(scheme == .light ? Color(red: 0.57, green: 0.23, blue: 0) : .orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("dose2-window-notice")
                        if review.wasSkipped {
                            Text("This replaces the missed dose record.")
                                .font(.subheadline.bold())
                        }
                    }
                    Dose2TimeChoice(firstDose: review.dose1Time, now: coordinator.dateProvider.now, earlier: $earlier)
                    if let warning, let repository = coordinator.sessionRepo {
                        WorkTargetNotice(warning: warning, repository: repository, onAdjusted: { dismiss() })
                    }
                    Section { Dose2WakeSelection(selection: $wake) }
                }
                if !review.wasSkipped && !review.skipOnly && MedicationTiming.classify(dose1: review.dose1Time, dose2: review.openedAt) == .late {
                    Section { missedAction }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let error {
                        Text(error).font(.subheadline).accessibilityLabel("Not saved. \(error)")
                        Button("Close") { dismiss() }.buttonStyle(.bordered)
                    } else if review.skipOnly {
                        missedAction.buttonStyle(.borderedProminent)
                    } else {
                        Dose2HoldControl(label: label, actual: earlier, confirm: { save(missed: false) })
                            .id(Selection(earlier: earlier, wake: wake))
                            .disabled(!valid || saving)
                    }
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle(review.skipOnly ? "Skip Dose 2" : "Confirm Dose 2")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("dose2-exception-cancel")
                        .disabled(saving)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .onDisappear { coordinator.cancelBedtimeDose2Review(review) }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                coordinator.cancelBedtimeDose2Review(review)
                dismiss()
            }
        }
    }

    private struct Selection: Hashable {
        let earlier: Date?
        let wake: Dose2WakeKind
    }

    private var missedAction: some View {
        Button { save(missed: true) } label: {
            Text("Mark Missed / Not Taken")
                .font(.body.weight(.medium))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityIdentifier("dose2-mark-missed")
        .disabled(saving || error != nil)
    }

    private func save(missed: Bool) {
        guard !saving, scenePhase == .active, error == nil, missed || valid else { return }
        saving = true
        let occurrence = earlier
        let method = wake
        let work = warning
        Task {
            let result: DoseActionCoordinator.ActionResult
            if missed {
                result = await coordinator.markBedtimeDose2Missed(review)
            } else {
                result = await coordinator.confirmBedtimeDose2(review, occurrence: occurrence, wakeMethod: method, warning: work)
            }
            saving = false
            switch result {
            case .success, .attentionRequired:
                onCommitted(result)
                dismiss()
            case .blocked(let message), .retryRequired(let message):
                error = message
            case .needsConfirm:
                error = "The record changed. Close and review Tonight again."
            }
        }
    }
}

struct Dose2TimeChoice: View {
    let firstDose: Date
    let now: () -> Date
    @Binding var earlier: Date?
    var defaultEarlierLowerBound: Date? = nil
    @Environment(\.dynamicTypeSize) private var textSize

    private var timeOptions: some View {
        Picker("Dose 2 taken at", selection: Binding(get: { earlier == nil }, set: { isNow in
            let current = now()
            let minBound = defaultEarlierLowerBound.map { max(firstDose.addingTimeInterval(1), $0) }
                ?? firstDose.addingTimeInterval(1)
            let earliest = min(current, minBound)
            earlier = isNow ? nil : max(earliest, current.addingTimeInterval(-600))
        })) {
            Text("Now").tag(true)
            Text("Earlier tonight").tag(false)
        }
        .labelsHidden()
    }

    var body: some View {
        let latest = now()
        let earliest = min(latest, firstDose.addingTimeInterval(1))
        Section {
            if textSize.isAccessibilitySize {
                timeOptions.pickerStyle(.inline)
            } else {
                timeOptions.pickerStyle(.segmented)
            }
            if let selected = earlier {
                let shortcuts = textSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                shortcuts {
                    ForEach([10, 15, 30], id: \.self) { minutes in
                        let delta = -Double(minutes) * 60
                        Button("\(minutes)m ago") {
                            earlier = now().addingTimeInterval(delta)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .buttonStyle(.bordered)
                        .font(.subheadline.weight(.medium))
                        .disabled(latest.addingTimeInterval(delta) <= firstDose)
                    }
                }
                DatePicker("Taken at", selection: Binding(get: { earlier ?? selected }, set: { earlier = $0 }),
                           in: earliest...latest, displayedComponents: [.date, .hourAndMinute])
            }
        } header: {
            Text("Dose 2 taken at").foregroundStyle(Color.primary)
        }
    }
}

private struct Dose2HoldControl: View {
    let label: String
    let actual: Date?
    let confirm: () -> Void
    @State private var pressing = false
    @State private var showAccessibleReview = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var timeLabel: String { actual?.formatted(date: .omitted, time: .shortened) ?? "Now" }

    var body: some View {
        VStack(spacing: 3) {
            Text(label).font(.headline)
            Text("Hold 3 seconds · \(timeLabel)").font(.subheadline)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.black)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Color.orange
                    Color.white.opacity(0.46)
                        .frame(width: pressing ? proxy.size.width : 0)
                        .animation(reduceMotion || !pressing ? nil : .linear(duration: 3), value: pressing)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .opacity(enabled ? 1 : 0.55)
        .contentShape(Rectangle())
        // Only the gesture recognizer can commit. The fill is visual feedback only.
        .onLongPressGesture(minimumDuration: 3, maximumDistance: 32) {
            guard enabled else { return }
            confirm()
        } onPressingChanged: { pressing = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(label), \(timeLabel)")
        .accessibilityHint("Opens a separate confirmation for a dose already taken.")
        .accessibilityIdentifier("dose2-hold-record")
        .accessibilityAction { if enabled { showAccessibleReview = true } }
        .alert("Already taken Dose 2?", isPresented: $showAccessibleReview) {
            Button("Cancel", role: .cancel) {}
            Button("Yes, \(label)") { if enabled { confirm() } }
        } message: {
            Text("Confirm only if you already took Dose 2. Time to record: \(timeLabel).")
        }
    }
}

/// A date exception is a schedule-only edit. It closes the review without saving medication.
struct WorkTargetNotice: View {
    let warning: WorkWakeWarning
    let repository: SessionRepository
    let onAdjusted: () -> Void
    @State private var showAdjustments = false
    @State private var wakeTime = Date()
    @State private var error: String?

    var body: some View {
        Section {
            Label("Later than your work-night target", systemImage: "alarm")
                .font(.headline)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("dose2-work-notice")
            Text("\(warning.dateLabel) · Wake at \(warning.wakeLabel)")
                .font(.subheadline)
            Button {
                showAdjustments.toggle()
            } label: {
                Label("Adjust this date", systemImage: showAdjustments ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("dose2-adjust-date")
            .accessibilityValue(showAdjustments ? "Expanded" : "Collapsed")
            if showAdjustments {
                Text("\(warning.target.title) · \(warning.timeZoneIdentifier)")
                    .font(.footnote)
                Button("I'm not working this date") { save(working: false) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("dose2-date-not-working")
                    .accessibilityLabel("I'm Not Working \(warning.dateLabel)")
                NavigationLink {
                    wakeEditor
                } label: {
                    Text("Change this date's wake time")
                }
                .accessibilityIdentifier("dose2-date-change-wake")
                .accessibilityLabel("Change \(warning.dateLabel)'s Wake Time")
                Text("Changing your schedule leaves Dose 2 unrecorded.")
                    .font(.footnote)
                if let error { Text(error) }
            }
        }
    }

    private var wakeEditor: some View {
        Form {
            DatePicker("Required wake", selection: $wakeTime, displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel)
                .labelsHidden()
                .accessibilityLabel("Required wake time")
                .environment(\.timeZone, TimeZone(identifier: warning.timeZoneIdentifier) ?? .current)
            Text("\(warning.dateLabel) · \(warning.timeZoneIdentifier). This changes only this date and leaves Dose 2 unrecorded.")
            if let error { Text(error) }
        }
        .safeAreaInset(edge: .bottom) {
            Button("Save Wake Time") { save(working: true) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding()
        }
        .navigationTitle("Change Wake Time")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { wakeTime = warning.requiredWake }
    }

    private func save(working: Bool) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: warning.timeZoneIdentifier) ?? .current
        let minutes = working ? calendar.component(.hour, from: wakeTime) * 60 + calendar.component(.minute, from: wakeTime) : nil
        let result = repository.changeWorkWakeDate(warning, isWorking: working, wakeMinutes: minutes)
        if result.isCommitted {
            onAdjusted()
        } else {
            error = result.failure?.detail ?? "Schedule was not saved. Please retry."
        }
    }
}
