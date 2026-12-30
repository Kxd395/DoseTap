import SwiftUI

struct Dose1ReviewSheet: View {
    @EnvironmentObject private var theme: ThemeManager
    let review: DoseActionCoordinator.Dose1Review
    let coordinator: DoseActionCoordinator
    let onCommitted: (DoseActionCoordinator.ActionResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var settings = UserSettingsManager.shared
    @State private var takenNow = true
    @State private var earlierTime = Date()
    @State private var interval = UserSettingsManager.shared.targetIntervalMinutes
    @State private var noAlarm = !UserSettingsManager.shared.dose2ReminderEnabled
    @State private var appliedNoAlarm = false
    @State private var remember = false
    @State private var busy = false
    @State private var attemptedTime: Date?
    @State private var retrySave = false
    @State private var committed = false
    @State private var savedDose: Date?
    @State private var recordedAt: Date?
    @State private var savedSession: String?
    @State private var message: String?
    @State private var alarmVerified = false
    @State private var alarmSetupNeedsRetry = false
    @State private var changingAlarm = false
    @State private var appliedInterval = UserSettingsManager.shared.targetIntervalMinutes
    @State private var undoWarning: String?
    @State private var undoTarget: MedicationUndo?

    private func duration(_ minutes: Int) -> String { "\(minutes / 60)h \(minutes % 60)m" }
    private func clock(_ time: Date) -> String {
        "\(time.formatted(date: .abbreviated, time: .shortened)) (\(TimeZone.current.abbreviation(for: time) ?? TimeZone.current.identifier))"
    }

    var body: some View {
        NavigationStack {
            Form {
                if !committed {
                    Section("Dose 1 taken at") {
                        Text("Confirm only after taking Dose 1. Opening this sheet records nothing.")
                        Picker("Recorded occurrence", selection: $takenNow) {
                            Text("Now").tag(true)
                            Text("Earlier tonight").tag(false)
                        }.pickerStyle(.segmented).disabled(attemptedTime != nil)
                        if !takenNow {
                            DatePicker("Taken at", selection: $earlierTime, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                                .disabled(attemptedTime != nil)
                        }
                        if let attemptedTime {
                            Text("Confirmed occurrence retained for retry: \(clock(attemptedTime))")
                        }
                    }
                }
                if !committed || changingAlarm {
                    Section("Remind me for Dose 2 after") {
                        LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize
                            ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 125))]) {
                            ForEach(settings.validTargetOptions, id: \.self) { value in
                                Button { interval = value; noAlarm = false } label: {
                                    HStack {
                                        Text(duration(value))
                                        if !noAlarm && interval == value { Image(systemName: "checkmark.circle.fill") }
                                    }.frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.bordered)
                                .tint(!noAlarm && interval == value ? theme.currentTheme.reviewControlColor : .secondary)
                                .foregroundStyle(!noAlarm && interval == value ? theme.currentTheme.reviewControlColor : Color.primary)
                                .accessibilityIdentifier("dose1-interval-\(value)")
                                .accessibilityValue(!noAlarm && interval == value ? "Selected" : "Not selected")
                            }
                            Button { noAlarm = true } label: {
                                HStack {
                                    Text("No alarm")
                                    if noAlarm { Image(systemName: "checkmark.circle.fill") }
                                }.frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                            .tint(noAlarm ? theme.currentTheme.reviewControlColor : .secondary)
                            .foregroundStyle(noAlarm ? theme.currentTheme.reviewControlColor : Color.primary)
                            .accessibilityIdentifier("dose1-no-alarm")
                            .accessibilityValue(noAlarm ? "Selected" : "Not selected")
                        }.disabled(!committed && attemptedTime != nil)
                        if noAlarm {
                            Text("No Dose 2 alarm or reminders for this session.")
                                .accessibilityIdentifier("dose1-no-alarm-preview")
                        } else {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            let occurrence = savedDose ?? attemptedTime ?? (takenNow ? coordinator.dateProvider.now() : earlierTime)
                            Text("Dose 2 alarm: \(clock(occurrence.addingTimeInterval(Double(interval) * 60)))")
                                .accessibilityIdentifier("dose1-alarm-preview")
                        }
                        }
                        if !committed {
                            Toggle("Use as my usual reminder choice", isOn: $remember)
                                .accessibilityIdentifier("dose1-remember-interval")
                                .disabled(attemptedTime != nil)
                            Text("Otherwise this choice is for tonight only. The reminder target does not change your dosing window.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if let undoWarning {
                    Section("Check reminders") {
                        Label(undoWarning, systemImage: "bell.badge")
                            .accessibilityIdentifier("dose1-undo-warning")
                    }
                } else if committed, let attemptedTime {
                    Section("Recorded") {
                        Text("Dose 1 taken at \(clock(attemptedTime))")
                            .accessibilityIdentifier("dose1-saved-result")
                        if let recordedAt { Text("Recorded at \(clock(recordedAt))") }
                        if appliedNoAlarm {
                            Text(alarmSetupNeedsRetry ? "No alarm selected · Cancellation not verified" : "No Dose 2 alarm or reminders for this session.")
                                .accessibilityIdentifier("dose1-no-alarm-result")
                        } else if alarmVerified {
                            Text("Dose 2 alarm set for \(clock(coordinator.alarmService.targetWakeTime ?? attemptedTime))")
                                .accessibilityIdentifier("dose1-alarm-result")
                        } else {
                            Text("Selected Dose 2 target: \(clock(attemptedTime.addingTimeInterval(Double(appliedInterval) * 60))) · Alarm not verified")
                                .accessibilityIdentifier("dose1-unverified-target")
                        }
                        if savedSession != nil, savedDose != nil {
                            if changingAlarm || (!appliedNoAlarm && !alarmVerified) || alarmSetupNeedsRetry {
                                Button(changingAlarm ? "Update reminder choice" : (appliedNoAlarm ? "Retry turning off reminders" : "Retry alarm setup"), action: updateAlarm)
                                    .accessibilityIdentifier("dose1-retry-alarm")
                            }
                            Button(changingAlarm ? "Keep current alarm" : "Change alarm") {
                                if changingAlarm { interval = appliedInterval; noAlarm = appliedNoAlarm }
                                changingAlarm.toggle()
                            }
                                .accessibilityIdentifier("dose1-change-alarm")
                            if let repo = coordinator.sessionRepo, let target = undoTarget {
                                Button("Undo Dose 1", role: .destructive, action: undoDose1)
                                    .accessibilityIdentifier("dose1-undo-record")
                                    .onReceive(repo.medicationUndoChanges) { current in
                                        if current != target { undoTarget = nil }
                                    }
                            }
                        }
                        Text("Changing or retrying the alarm does not record another dose.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    NavigationLink("Alarm options and test") { SystemAlarmSettingsView() }
                    Text("In-app snooze: \(settings.snoozeDurationMinutes) minutes, up to \(settings.maxSnoozes) times. Change snooze preferences in Settings.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if committed, let message { Section("Result") { Text(message).accessibilityIdentifier("dose1-review-message") } }
            }
            // A successful write replaces the form with its result. Start that
            // result at the top, including when large text required scrolling.
            .id(committed)
            .disabled(busy)
            .safeAreaInset(edge: .bottom) {
                if !committed {
                    VStack(spacing: 8) {
                    if let message { Text(message).font(.footnote).accessibilityIdentifier("dose1-review-message") }
                    Button(action: save) {
                        Text(retrySave ? "Retry saving Dose 1" : (noAlarm ? "Confirm Dose 1 taken · No alarm" : "Confirm Dose 1 taken & set alarm"))
                            .foregroundStyle(.black)
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .modifier(DoseReviewPrimaryAction())
                    .accessibilityIdentifier("dose1-confirm-record")
                    .disabled(busy || (attemptedTime != nil && !retrySave))
                    }
                    .padding().background(.bar)
                }
            }
            .navigationTitle(undoWarning != nil ? "Dose 1 undone" : (committed ? "Dose 1 recorded" : "Review Dose 1"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(committed ? "Done" : "Cancel") { dismiss() }
                        .accessibilityIdentifier("dose1-close-review").disabled(busy)
                }
            }
        }
        .tint(theme.currentTheme.reviewControlColor)
        .interactiveDismissDisabled(busy)
        .onAppear {
            // A URL may have queued the sheet before the phone locked.
            if !committed && !busy && message == nil && !coordinator.isDose1ReviewActive(review) {
                dismiss()
            }
        }
        .onDisappear {
            coordinator.cancelDose1Review(review)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                coordinator.cancelDose1Review()
                if !committed && DoseReviewLifecycle.dismissOnInactivity(saving: busy, error: message) {
                    dismiss()
                }
            }
        }
    }

    private func save() {
        guard !busy, !committed, scenePhase == .active else { return }
        let occurrence = attemptedTime ?? (takenNow ? coordinator.dateProvider.now() : earlierTime)
        guard coordinator.sessionRepo?.dose1OccurrenceIsInCurrentNight(occurrence) == true else {
            message = "This earlier time crosses a session boundary. Use History to record it, or choose a time in the current session."
            return
        }
        let token: DoseActionCoordinator.Dose1Review
        if retrySave {
            guard let fresh = coordinator.prepareDose1ReviewForRetry(review) else {
                message = "The session changed. Cancel and review tonight again."; return
            }
            token = fresh
        } else { token = review }
        if attemptedTime == nil { attemptedTime = occurrence }
        busy = true
        Task {
            let result = await coordinator.confirmDose1(token, occurrence: attemptedTime, targetMinutes: interval, reminderEnabled: !noAlarm, remember: remember)
            busy = false
            switch result {
            case .success, .attentionRequired:
                committed = true
                appliedInterval = interval
                appliedNoAlarm = noAlarm
                if let receipt = coordinator.savedDose1Review, receipt.reviewId == token.id {
                    savedDose = receipt.occurrence
                    recordedAt = receipt.recordedAt
                    savedSession = receipt.sessionId
                    undoTarget = receipt.undo
                }
                alarmVerified = savedSession == coordinator.sessionRepo?.activeSessionId
                    && coordinator.sessionRepo?.dose2Time == nil && coordinator.alarmService.alarmScheduled
                message = noAlarm ? "Dose 1 is saved. No Dose 2 alarm or reminders for this session." : alarmVerified ? "Dose saved. Review the alarm result above." : "Dose 1 is saved. The Dose 2 alarm is not verified."
                if case .attentionRequired(let detail) = result { message = detail; alarmSetupNeedsRetry = true }
                onCommitted(result)
            case .retryRequired(let detail): retrySave = true; message = detail
            case .blocked(let detail): retrySave = false; message = detail
            case .needsConfirm: message = "The dose state changed. Cancel and review tonight again."
            }
        }
    }

    private func undoDose1() {
        guard !busy, scenePhase == .active, let undoTarget else { return }
        busy = true
        guard !coordinator.reviewPredatesRestore(review) else { busy = false; dismiss(); return }
        Task {
            guard !coordinator.reviewPredatesRestore(review) else { busy = false; dismiss(); return }
            let result = await coordinator.undoRecentDose1(undoTarget)
            busy = false
            guard !coordinator.reviewPredatesRestore(review) else { dismiss(); return }
            handleUndoResult(result)
        }
    }

    private func handleUndoResult(_ result: DoseActionCoordinator.ActionResult) {
        switch result {
        case .success:
            onCommitted(result)
            dismiss()
        case .attentionRequired(let detail):
            changingAlarm = false
            message = nil
            undoWarning = detail
            onCommitted(result)
        case .retryRequired(let detail), .blocked(let detail):
            message = detail
        case .needsConfirm:
            message = "The session changed. Use History to edit tonight's doses."
        }
    }

    private func updateAlarm() {
        guard !busy, scenePhase == .active, let savedSession, let savedDose else { return }
        busy = true
        Task {
            guard !coordinator.reviewPredatesRestore(review) else { busy = false; dismiss(); return }
            let result = await coordinator.retryDose1Alarm(sessionId: savedSession, dose1: savedDose, targetMinutes: interval, reminderEnabled: !noAlarm)
            busy = false
            guard !coordinator.reviewPredatesRestore(review) else { dismiss(); return }
            alarmVerified = coordinator.alarmService.alarmScheduled
            if alarmVerified, let actualTarget = coordinator.alarmService.targetWakeTime,
               abs(actualTarget.timeIntervalSince(savedDose) - Double(interval) * 60) < 1 {
                appliedInterval = interval
                appliedNoAlarm = false
            }
            switch result {
            case .success(let detail): message = detail; appliedNoAlarm = noAlarm; appliedInterval = interval; changingAlarm = false; alarmSetupNeedsRetry = false
            case .attentionRequired(let detail), .retryRequired(let detail):
                message = detail; alarmSetupNeedsRetry = true
                if noAlarm || !alarmVerified { appliedNoAlarm = noAlarm; appliedInterval = interval }
            case .blocked(let detail): message = detail; alarmVerified = false
            case .needsConfirm: message = "Review tonight before changing the alarm."
            }
            // Replace the queued receipt with the latest alarm outcome. A retry
            // here never writes Dose 1 again, even if scheduling was unsuccessful.
            switch result {
            case .success, .attentionRequired, .blocked:
                onCommitted(result)
            case .retryRequired(let detail):
                onCommitted(.attentionRequired(message: detail))
            case .needsConfirm:
                onCommitted(.blocked(reason: "Review tonight before changing the alarm."))
            }
        }
    }
}
