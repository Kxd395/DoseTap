import SwiftUI
import UIKit
import DoseCore

/// Confirmation describes an occurrence. No timer, alarm or wake selection writes a dose.
struct BedtimeDose2Sheet: View {
    @EnvironmentObject private var theme: ThemeManager
    let review: DoseActionCoordinator.BedtimeDose2Review
    let coordinator: DoseActionCoordinator
    let onCommitted: (DoseActionCoordinator.ActionResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var earlier: Date?
    @State private var wake: Dose2WakeKind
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
                            .foregroundStyle(theme.currentTheme.reviewWarningColor)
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
            .disabled(saving || error != nil)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let error {
                        Text("Not saved. \(error)").font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("dose2-save-error")
                        Button { dismiss() } label: { Text("Close").frame(minHeight: 44) }
                            .buttonStyle(.bordered)
                    } else if saving {
                        ProgressView("Saving Dose 2…").frame(maxWidth: .infinity, minHeight: 60)
                    } else if review.skipOnly {
                        missedAction.buttonStyle(.borderedProminent).tint(.orange)
                    } else {
                        if !valid {
                            Text("Choose a Dose 2 time after Dose 1 and no later than now.")
                                .font(.subheadline.bold())
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        DoseRecordHoldControl(entry: .dose2(label: label, actual: earlier)) { save(missed: false) }
                            .id(Selection(reviewID: review.id, earlier: earlier, wake: wake))
                            .disabled(!valid)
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
        .tint(theme.currentTheme.reviewControlColor)
        .interactiveDismissDisabled(saving)
        .onAppear {
            if !saving && error == nil && !coordinator.isBedtimeReviewActive(review) { dismiss() }
        }
        .onDisappear { coordinator.cancelBedtimeDose2Review(review) }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                coordinator.cancelBedtimeDose2Review(review)
                if DoseReviewLifecycle.dismissOnInactivity(saving: saving, error: error) { dismiss() }
            }
        }
    }

    private struct Selection: Hashable {
        let reviewID: UUID
        let earlier: Date?
        let wake: Dose2WakeKind
    }

    private var missedAction: some View {
        Button { save(missed: true) } label: {
            Text("Mark Missed / Not Taken")
                .font(.body.weight(.medium))
                .foregroundStyle(review.skipOnly ? Color.black : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityIdentifier("dose2-mark-missed")
        .disabled(saving || error != nil)
    }

    private func save(missed: Bool) {
        guard !saving, scenePhase == .active, error == nil else { return }
        guard missed || valid else {
            error = "Review the time of Dose 2."
            return
        }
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
    @EnvironmentObject private var theme: ThemeManager

    private var recordingNow: Binding<Bool> {
        Binding(get: { earlier == nil }, set: { isNow in
            let current = now()
            let minBound = defaultEarlierLowerBound.map { max(firstDose.addingTimeInterval(1), $0) }
                ?? firstDose.addingTimeInterval(1)
            let earliest = min(current, minBound)
            earlier = isNow ? nil : max(earliest, current.addingTimeInterval(-600))
        })
    }

    private var timeOptions: some View {
        Picker("Dose 2 taken at", selection: recordingNow) {
            Text("Now").tag(true)
            Text("Earlier tonight").tag(false)
        }
        .labelsHidden()
    }

    // The native selected segment loses contrast under the Night Mode filter.
    private func nightOption(_ title: LocalizedStringKey, isNow: Bool) -> some View {
        let selected = recordingNow.wrappedValue == isNow
        return Button {
            if !selected { recordingNow.wrappedValue = isNow }
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(selected ? Color.black : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Color.orange : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        let latest = now()
        let earliest = min(latest, firstDose.addingTimeInterval(1))
        Section {
            if textSize.isAccessibilitySize {
                timeOptions.pickerStyle(.inline)
            } else if theme.currentTheme == .night {
                HStack(spacing: 4) {
                    nightOption("Now", isNow: true)
                    nightOption("Earlier tonight", isNow: false)
                }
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

/// One uninterrupted contact. A lift at the threshold can arrive before UIKit
/// delivers the long press. Only the original touch's timestamps can settle that race.
struct Dose2Hold {
    static let seconds: TimeInterval = 3
    static let travel: CGFloat = 32
    let start: CGPoint
    let timestamp: TimeInterval

    func contains(_ point: CGPoint, in bounds: CGRect) -> Bool {
        bounds.contains(point) && hypot(point.x - start.x, point.y - start.y) <= Self.travel
    }

    func completed(at end: TimeInterval) -> Bool {
        timestamp.isFinite && end.isFinite && end - timestamp >= Self.seconds
    }
}

private struct Dose2HoldTarget: UIViewRepresentable {
    enum Event { case began, interrupted, confirmed }
    let send: (Event) -> Void

    func makeUIView(context: Context) -> Target { Target() }
    func updateUIView(_ view: Target, context: Context) {
        view.send = send
        view.isUserInteractionEnabled = context.environment.isEnabled
        if !view.isUserInteractionEnabled { view.hold = nil }
    }
    static func dismantleUIView(_ view: Target, coordinator: ()) {
        view.hold = nil
        view.send = nil
    }

    final class Target: UIView {
        var send: ((Event) -> Void)?
        var hold: Dose2Hold?

        override init(frame: CGRect) {
            super.init(frame: frame)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(recognized))
            press.minimumPressDuration = Dose2Hold.seconds
            press.allowableMovement = Dose2Hold.travel
            press.cancelsTouchesInView = false
            press.delaysTouchesEnded = false
            addGestureRecognizer(press)
        }
        required init?(coder: NSCoder) { nil }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            hold = Dose2Hold(start: touch.location(in: self), timestamp: touch.timestamp)
            send?(.began)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first, hold?.contains(touch.location(in: self), in: bounds) == true
            else { return finish(.interrupted) }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let hold, let touch = touches.first,
                  hold.contains(touch.location(in: self), in: bounds),
                  hold.completed(at: touch.timestamp) else { return finish(.interrupted) }
            finish(.confirmed)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            finish(.interrupted)
        }

        @objc private func recognized(_ press: UILongPressGestureRecognizer) {
            guard press.state == .began, let hold else { return }
            finish(hold.contains(press.location(in: self), in: bounds) ? .confirmed : .interrupted)
        }

        private func finish(_ event: Event) {
            guard hold != nil else { return }
            hold = nil
            guard window != nil, isUserInteractionEnabled else { return }
            send?(event)
        }
    }
}

struct DoseRecordHoldControl: View {
    enum Entry {
        case dose2(label: String, actual: Date?)
        case extra

        var prefix: String {
            switch self {
            case .dose2: return "dose2"
            case .extra: return "extra-dose"
            }
        }
        var doseName: String {
            switch self {
            case .dose2: return "Dose 2"
            case .extra: return "an extra dose"
            }
        }
    }

    let entry: Entry
    let confirm: () -> Void
    @State private var started: ContinuousClock.Instant?
    @State private var interrupted = false
    @State private var showAccessibleReview = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @ObservedObject private var settings = UserSettingsManager.shared

    private var reduceMotion: Bool { settings.reducedMotion || systemReduceMotion }
    private var label: String {
        switch entry {
        case .dose2(let label, _): return label
        case .extra: return "Record Extra Dose Already Taken"
        }
    }
    private var timeLabel: String {
        if case let .dose2(_, actual?) = entry { return actual.formatted(date: .omitted, time: .shortened) }
        return "Now"
    }

    var body: some View {
        VStack(spacing: 10) {
            if let started {
                countdown(since: started)
            } else if interrupted {
                Text("Hold interrupted. Nothing saved.")
                    .font(.subheadline.bold())
                    .accessibilityIdentifier("\(entry.prefix)-hold-interrupted")
            }
            holdButton
        }
        .onChange(of: enabled) { isEnabled in
            if !isEnabled {
                if started != nil { interrupted = true }
                started = nil
                showAccessibleReview = false
            }
        }
    }

    // Keep the countdown above the fingertip. It never drives confirmation.
    private func countdown(since start: ContinuousClock.Instant) -> some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 0.05)) { _ in
            let elapsed = start.duration(to: .now) / .seconds(1)
            let progress = min(1, elapsed / Dose2Hold.seconds)
            let remaining = max(1, Int(ceil(Dose2Hold.seconds - elapsed)))
            VStack(spacing: 6) {
                Text("Keep holding · \(remaining)")
                    .font(.title2.bold().monospacedDigit())
                    .multilineTextAlignment(.center)
                GeometryReader { proxy in
                    Capsule().fill(.primary.opacity(0.2))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.primary)
                                .frame(width: proxy.size.width * (reduceMotion ? floor(progress * 3) / 3 : progress))
                        }
                }
                .frame(height: 8)
            }
        }
    }

    private var holdButton: some View {
        VStack(spacing: 4) {
            Text(label).font(.headline)
            Text("Hold 3 seconds · \(timeLabel)")
                .font(.subheadline.bold())
                .opacity(started == nil ? 1 : 0)
                .overlay {
                    if started != nil { Text(timeLabel).font(.subheadline.bold()) }
                }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.black)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(Color.orange)
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .opacity(enabled ? 1 : 0.55)
        .overlay {
            Dose2HoldTarget { event in
                guard enabled else { return }
                switch event {
                case .began:
                    interrupted = false
                    started = .now
                case .interrupted:
                    started = nil
                    interrupted = true
                case .confirmed:
                    started = nil
                    confirm()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(label), \(timeLabel)")
        .accessibilityInputLabels([Text(label), Text("\(label), \(timeLabel)")])
        .accessibilityHint("Opens a separate confirmation for a dose already taken.")
        .accessibilityIdentifier("\(entry.prefix)-hold-record")
        .accessibilityAction { if enabled { showAccessibleReview = true } }
        .alert("Already taken \(entry.doseName)?", isPresented: $showAccessibleReview) {
            Button("Cancel", role: .cancel) {}
            Button("Yes, \(label)") { if enabled { confirm() } }
        } message: {
            Text("Confirm only if you already took \(entry.doseName). Time to record: \(timeLabel).")
        }
    }
}

/// A date exception is a schedule-only edit. It closes the review without saving medication.
struct WorkTargetNotice: View {
    @EnvironmentObject private var theme: ThemeManager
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
                .foregroundStyle(theme.currentTheme.reviewWarningColor)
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
            Button { save(working: true) } label: {
                Text("Save Wake Time").foregroundStyle(.black)
            }
            .modifier(DoseReviewPrimaryAction())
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
