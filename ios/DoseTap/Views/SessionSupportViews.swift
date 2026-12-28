import SwiftUI
import Combine
import DoseCore
#if canImport(UIKit)
import UIKit
#endif

struct FullSessionDetails: View {
    @ObservedObject var core: DoseTapCore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Session Details")
                .font(.headline)

            VStack(spacing: 12) {
                DetailRow(
                    icon: "1.circle.fill",
                    title: "Dose 1",
                    value: core.dose1Time?.formatted(date: .abbreviated, time: .shortened) ?? "Not taken",
                    color: .blue
                )

                DetailRow(
                    icon: "2.circle.fill",
                    title: "Dose 2",
                    value: dose2String,
                    color: .green
                )

                if let dose1 = core.dose1Time {
                    DetailRow(
                        icon: "clock.fill",
                        title: "Window Opens",
                        value: dose1.addingTimeInterval(150 * 60).formatted(date: .omitted, time: .shortened),
                        color: .orange
                    )

                    DetailRow(
                        icon: "clock.badge.exclamationmark.fill",
                        title: "Window Closes",
                        value: dose1.addingTimeInterval(240 * 60).formatted(date: .omitted, time: .shortened),
                        color: .red
                    )

                    if let dose2 = core.dose2Time {
                        let interval = TimeIntervalMath.minutesBetween(start: dose1, end: dose2)
                        DetailRow(
                            icon: "timer",
                            title: "Interval",
                            value: TimeIntervalMath.formatMinutes(interval),
                            color: .purple
                        )
                    }
                }

                DetailRow(
                    icon: "bell.badge.fill",
                    title: "Snoozes Used",
                    value: "\(core.snoozeCount) of 3",
                    color: .orange
                )
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }

    private var dose2String: String {
        if let time = core.dose2Time {
            return time.formatted(date: .abbreviated, time: .shortened)
        }
        if core.isSkipped { return "Skipped" }
        return "Pending"
    }
}

struct DetailRow: View {
    let icon: String
    let title: String
    let value: String
    let color: Color

    var body: some View {
        HStack {
            Image(systemName: icon)
                .foregroundColor(color)
                .frame(width: 30)
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
        }
    }
}

struct FullEventLogGrid: View {
    let eventTypes: [(name: String, icon: String, color: Color)]
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject var settings: UserSettingsManager

    let columns = [
        GridItem(.flexible()),
        GridItem(.flexible()),
        GridItem(.flexible()),
        GridItem(.flexible())
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Log Sleep Event")
                    .font(.headline)
                Spacer()
                Text("Tap to log")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(eventTypes, id: \.name) { event in
                    let cooldown = settings.cooldown(for: event.name)
                    EventGridButton(
                        name: event.name,
                        icon: event.icon,
                        color: event.color,
                        cooldownEnd: eventLogger.cooldownEnd(for: event.name),
                        cooldownDuration: cooldown,
                        lastLogTime: eventLogger.lastEventTime(for: event.name),
                        onTap: {
                            eventLogger.logEvent(name: event.name, color: event.color, cooldownSeconds: cooldown)
                        }
                    )
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }
}

struct EventGridButton: View {
    let name: String
    let icon: String
    let color: Color
    let cooldownEnd: Date?
    let cooldownDuration: TimeInterval
    let lastLogTime: Date?
    let onTap: () -> Void

    var body: some View {
        QuickLogCooldownButton(name: name, cooldownEnd: cooldownEnd, cooldownDuration: cooldownDuration, onTap: onTap) { isOnCooldown, progress, waitLabel in
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(color.opacity(isOnCooldown ? 0.1 : 0.15))
                        .frame(height: 60)

                    if isOnCooldown {
                        RoundedRectangle(cornerRadius: 12)
                            .trim(from: 0, to: progress)
                            .stroke(color.opacity(0.3), lineWidth: 2)
                            .frame(height: 60)
                    }

                    Image(systemName: icon)
                        .font(.title2)
                        .foregroundColor(isOnCooldown ? color.opacity(0.4) : color)
                }

                Text(name)
                    .font(.caption2)
                    .foregroundColor(isOnCooldown ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                if let badge = waitLabel ?? EventLogger.relativeBadge(since: lastLogTime) {
                    Text(badge)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(waitLabel == nil ? color.opacity(0.7) : .primary)
                        .lineLimit(1)
                } else {
                    Text(" ")
                        .font(.system(size: 9))
                }
            }
        }
    }
}

struct EventHistorySection: View {
    let events: [LoggedEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Event History")
                    .font(.headline)
                Spacer()
                Text("\(events.count) events")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if events.isEmpty {
                Text("No events logged tonight")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                ForEach(events) { event in
                    HStack {
                        Circle()
                            .fill(event.color)
                            .frame(width: 10, height: 10)
                        Text(event.name)
                            .font(.subheadline)
                        Spacer()
                        Text(event.time, style: .time)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }
}

struct StatusCard: View {
    let status: DoseStatus

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: statusIcon)
                    .font(.title2)
                Text(statusTitle)
                    .font(.headline)
            }
            .foregroundColor(statusColor)

            Text(statusDescription)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(statusColor.opacity(0.1))
        )
    }

    private var statusIcon: String {
        switch status {
        case .noDose1: return "1.circle"
        case .beforeWindow: return "clock"
        case .active: return "checkmark.circle"
        case .nearClose: return "exclamationmark.triangle"
        case .closed: return "questionmark.circle"
        case .completed: return "checkmark.seal.fill"
        case .finalizing: return "sunrise.fill"
        }
    }

    private var statusTitle: String {
        switch status {
        case .noDose1: return "Ready for Dose 1"
        case .beforeWindow: return "Waiting for Window"
        case .active: return "Window Open"
        case .nearClose: return "Window Closing Soon"
        case .closed: return "Dose 2 Record Needed"
        case .completed: return "Dose 2 Outcome Recorded"
        case .finalizing: return "Finalizing Session"
        }
    }

    private var statusDescription: String {
        switch status {
        case .noDose1: return "Take Dose 1 to start your session"
        case .beforeWindow: return "Dose 2 window opens in \(TimeIntervalMath.formatMinutes(150))"
        case .active: return "Take Dose 2 now"
        case .nearClose: return "Less than \(TimeIntervalMath.formatMinutes(15)) remaining!"
        case .closed: return "Window ended — record what actually happened"
        case .completed: return "Dose 2 outcome recorded"
        case .finalizing: return "Complete morning check-in"
        }
    }

    private var statusColor: Color {
        switch status {
        case .noDose1: return .blue
        case .beforeWindow: return .orange
        case .active: return .green
        case .nearClose: return .red
        case .closed: return .orange
        case .completed: return .purple
        case .finalizing: return .yellow
        }
    }
}

struct TimeUntilWindowCard: View {
    let dose1Time: Date
    @State private var timeRemaining: TimeInterval = 0
    let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private let windowOpenMinutes: TimeInterval = 150

    var body: some View {
        VStack(spacing: 8) {
            Text("Window Opens In")
                .font(.subheadline)
                .foregroundColor(.secondary)

            Text(formatTimeRemaining)
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .foregroundColor(.orange)
                .monospacedDigit()

            Text("Take Dose 2 after \(formatWindowOpenTime)")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.orange.opacity(0.1))
        )
        .onAppear { updateTimeRemaining() }
        .onReceive(timer) { _ in updateTimeRemaining() }
    }

    private func updateTimeRemaining() {
        let windowOpenTime = dose1Time.addingTimeInterval(windowOpenMinutes * 60)
        timeRemaining = max(0, windowOpenTime.timeIntervalSince(Date()))
    }

    private var formatTimeRemaining: String {
        let hours = Int(timeRemaining) / 3600
        let minutes = (Int(timeRemaining) % 3600) / 60
        let seconds = Int(timeRemaining) % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }

    private var formatWindowOpenTime: String {
        dose1Time.addingTimeInterval(windowOpenMinutes * 60).formatted(date: .omitted, time: .shortened)
    }
}

private enum ExpiredDose2ResolutionChoice: String, CaseIterable, Identifiable {
    case recorded = "Already taken"
    case missed = "Missed / not taken"

    var id: String { rawValue }
}

/// Resolves an unanswered Dose 2 record after the planned timing window ends.
/// Recording an occurrence is retrospective only: this view never presents an
/// outside-window medication action as a prospective "take now" command.
struct ExpiredDose2ResolutionSheet: View {
    let allowsMarkMissed: Bool
    let dose1Time: Date
    let referenceTime: Date
    let isAlreadyMarkedMissed: Bool
    let sessionId: String?
    let repository: SessionRepository
    let recordOccurrence: (Date, String?, String?, WorkWakeWarning?, Dose2WakeKind) async -> DoseActionCoordinator.ActionResult
    let markMissed: (String?, String?) async -> DoseActionCoordinator.ActionResult
    let onCommitted: (DoseActionCoordinator.ActionResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var choice: ExpiredDose2ResolutionChoice
    @State private var selectedOccurrenceTime: Date?
    @State private var draftOccurrenceTime: Date
    @State private var isPickingTime = false
    @State private var occurrenceConfirmed = false
    @State private var outsideWindowConfirmed = false
    @State private var wakeMethod: Dose2WakeKind = .unknown
    @State private var takenReason: Dose2TakenReason = .unsure
    @State private var skippedReason: Dose2SkippedReason = .unsure
    @State private var notes = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var workWarning: WorkWakeWarning?

    init(
        dose1Time: Date,
        referenceTime: Date,
        isAlreadyMarkedMissed: Bool,
        repository: SessionRepository,
        sessionId: String? = nil,
        recordOccurrence: @escaping (Date, String?, String?, WorkWakeWarning?, Dose2WakeKind) async -> DoseActionCoordinator.ActionResult,
        markMissed: @escaping (String?, String?) async -> DoseActionCoordinator.ActionResult,
        onCommitted: @escaping (DoseActionCoordinator.ActionResult) -> Void,
        allowsMarkMissed: Bool = true
    ) {
        self.repository = repository
        self.allowsMarkMissed = allowsMarkMissed
        self.dose1Time = dose1Time
        self.referenceTime = referenceTime
        self.isAlreadyMarkedMissed = isAlreadyMarkedMissed
        self.sessionId = sessionId ?? repository.activeSessionId
        self.recordOccurrence = recordOccurrence
        self.markMissed = markMissed
        self.onCommitted = onCommitted
        _choice = State(initialValue: .recorded)
        let plannedDefault = min(max(dose1Time, referenceTime), dose1Time.addingTimeInterval(Double(repository.activeDoseTargetMinutes) * 60))
        _selectedOccurrenceTime = State(initialValue: nil)
        _draftOccurrenceTime = State(initialValue: max(dose1Time, plannedDefault))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("The planned Dose 2 window ended without a confirmed outcome. Complete the medication record; elapsed time alone never marks a dose missed.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Section("What happened?") {
                    Picker("Dose 2 outcome", selection: $choice) {
                        ForEach(ExpiredDose2ResolutionChoice.allCases.filter { allowsMarkMissed || $0 == .recorded }) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if choice == .recorded {
                    Section {
                        Label(
                            "Only continue if Dose 2 was actually taken. This records history; it does not advise taking medication now.",
                            systemImage: "exclamationmark.shield.fill"
                        )
                        .foregroundColor(.orange)

                        if isAlreadyMarkedMissed {
                            Label(
                                "This record is currently marked missed. Saving an actual occurrence will replace that outcome while preserving the audit history.",
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                            .font(.subheadline)
                            .foregroundColor(.orange)
                        }

                        if isPickingTime || selectedOccurrenceTime != nil {
                            DatePicker(
                                "Actual Dose 2 time",
                                selection: $draftOccurrenceTime,
                                in: dose1Time...latestSelectableTime,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            .onChange(of: draftOccurrenceTime) { newValue in
                                selectedOccurrenceTime = newValue
                                occurrenceConfirmed = false
                                outsideWindowConfirmed = false
                                errorMessage = nil
                            }
                        } else {
                            Button("Select actual Dose 2 time") {
                                isPickingTime = true
                                selectedOccurrenceTime = draftOccurrenceTime
                                occurrenceConfirmed = false
                                outsideWindowConfirmed = false
                                errorMessage = nil
                            }
                            .accessibilityIdentifier("expired-dose2-select-time")
                            Text("Choose when you actually took Dose 2 rather than the current time.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }

                        if selectedOccurrenceTime != nil {
                            Label(timingWarningText, systemImage: timingWarningSymbol)
                                .font(.subheadline)
                                .foregroundColor(timingWarningColor)
                        }
                        Dose2WakeSelection(selection: $wakeMethod)
                    } header: {
                        Text("Actual occurrence")
                    } footer: {
                        Text("Use the time the medication was actually taken, not the time this entry is being made.")
                    }

                    Section("Timing context") {
                        Picker("Reason", selection: $takenReason) {
                            ForEach(Dose2TakenReason.allCases, id: \.self) { reason in
                                Text(reason.displayText).tag(reason)
                            }
                        }

                        Toggle(
                            "I confirm Dose 2 was already taken at the time shown.",
                            isOn: $occurrenceConfirmed
                        )
                        .disabled(selectedOccurrenceTime == nil)

                        if selectedOccurrenceTime != nil && isOutsideWindow {
                            Toggle(
                                "I confirm this outside-window time reflects when I actually took Dose 2.",
                                isOn: $outsideWindowConfirmed
                            )
                        }
                    }
                } else {
                    Section {
                        Label(
                            isAlreadyMarkedMissed
                                ? "Dose 2 is already marked missed / not taken."
                                : "This records that Dose 2 was not taken; it cannot be inferred from the clock or an unanswered alarm.",
                            systemImage: "forward.fill"
                        )
                        .foregroundColor(.orange)

                        Picker("Reason", selection: $skippedReason) {
                            ForEach(Dose2SkippedReason.allCases, id: \.self) { reason in
                                Text(reason.displayText).tag(reason)
                            }
                        }
                    } header: {
                        Text("Missed / not taken")
                    } footer: {
                        Text("For medication decisions, follow your current prescription instructions and contact your care team with questions.")
                    }
                }

                Section("Notes") {
                    TextField("Optional notes", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                }

                Section {
                    Button {
                        saveResolution()
                    } label: {
                        HStack {
                            Spacer()
                            if isSaving {
                                ProgressView()
                            } else {
                                Text(choice == .recorded ? "Save Actual Dose 2" : "Mark Missed / Not Taken")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(saveDisabled)
                }
            }
            .navigationTitle("Resolve Dose 2")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onChange(of: scenePhase) { phase in
            if phase != .active && !isSaving {
                dismiss()
            }
        }
        .sheet(item: $workWarning) { warning in
            WorkWakeWarningSheet(warning: warning, repository: repository, recordOccurrence: { acknowledged in
                guard let chosenTime = selectedOccurrenceTime else {
                    return .blocked(reason: "Choose the actual Dose 2 time first.")
                }
                return await recordOccurrence(chosenTime, takenReason == .unsure ? nil : takenReason.rawValue, normalizedNotes, acknowledged, wakeMethod)
            }, onResult: { result in
                onCommitted(result)
                dismiss()
            })
            .nightModePresentation()
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var latestSelectableTime: Date {
        max(referenceTime, dose1Time)
    }

    private var elapsedMinutes: Int {
        guard let selectedOccurrenceTime else { return 0 }
        return max(0, Int(selectedOccurrenceTime.timeIntervalSince(dose1Time) / 60))
    }

    private var elapsedSeconds: TimeInterval {
        guard let selectedOccurrenceTime else { return 0 }
        return max(0, selectedOccurrenceTime.timeIntervalSince(dose1Time))
    }

    private var timingConfig: DoseCore.DoseWindowConfig {
        DoseCore.DoseWindowConfig()
    }

    private var isOutsideWindow: Bool {
        MedicationTiming.classify(elapsedSeconds: elapsedSeconds, config: timingConfig) != .inWindow
    }

    private var timingWarningText: String {
        if MedicationTiming.classify(elapsedSeconds: elapsedSeconds, config: timingConfig) == .early {
            return "\(elapsedMinutes) minutes after Dose 1 — before the configured \(timingConfig.minIntervalMin)-minute window. Saving requires confirmation."
        }
        if MedicationTiming.classify(elapsedSeconds: elapsedSeconds, config: timingConfig) == .late {
            return "\(elapsedMinutes) minutes after Dose 1 — outside the configured \(timingConfig.maxIntervalMin)-minute window. Saving requires confirmation."
        }
        return "\(elapsedMinutes) minutes after Dose 1 — within the configured timing window. Verify this historical time before saving."
    }

    private var timingWarningSymbol: String {
        isOutsideWindow ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    private var timingWarningColor: Color {
        isOutsideWindow ? .orange : .green
    }

    private var normalizedNotes: String? {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var saveDisabled: Bool {
        if isSaving { return true }
        switch choice {
        case .recorded:
            guard selectedOccurrenceTime != nil, occurrenceConfirmed else { return true }
            if isOutsideWindow && !outsideWindowConfirmed { return true }
            return false
        case .missed:
            return isAlreadyMarkedMissed
        }
    }

    private func saveResolution() {
        guard scenePhase == .active else { dismiss(); return }
        if let expectedSession = sessionId, repository.activeSessionId != expectedSession {
            errorMessage = "The active session changed. Close and review tonight again."
            return
        }
        isSaving = true
        errorMessage = nil
        Task {
            let result: DoseActionCoordinator.ActionResult
            switch choice {
            case .recorded:
                guard let chosenTime = selectedOccurrenceTime else {
                    await MainActor.run {
                        isSaving = false
                        errorMessage = "Choose the actual Dose 2 time before saving."
                    }
                    return
                }
                result = await recordOccurrence(
                    chosenTime,
                    takenReason == .unsure ? nil : takenReason.rawValue,
                    normalizedNotes,
                    nil, wakeMethod
                )
            case .missed:
                result = await markMissed(
                    skippedReason == .unsure ? nil : skippedReason.rawValue,
                    normalizedNotes
                )
            }

            await MainActor.run {
                isSaving = false
                switch result {
                case .success, .attentionRequired:
                    onCommitted(result)
                    dismiss()
                case .retryRequired(let message):
                    errorMessage = message
                case .blocked(let reason):
                    errorMessage = reason
                case .needsConfirm(.workWake(let warning)):
                    workWarning = warning
                case .needsConfirm:
                    errorMessage = "Confirm the occurrence and its actual time before saving."
                }
            }
        }
    }
}

/// The first dose-button activation only presents this review. Only its
/// deliberate confirm action may consume the coordinator's session-bound intent.
struct Dose2RecordConfirmationSheet: View {
    let confirmation: DoseActionCoordinator.Dose2Confirmation
    let coordinator: DoseActionCoordinator
    let onCommitted: (DoseActionCoordinator.ActionResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var wakeMethod: Dose2WakeKind = .unknown
    @State private var takenNow = true
    @State private var earlierTime = Date()

    private var now: Date { coordinator.dateProvider.now() }

    private var earliestSelectable: Date {
        confirmation.dose1Time.addingTimeInterval(60)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Have you taken Dose 2?")
                        .font(.title2.bold())
                    Text("Confirm only if you have already taken it. Opening or stopping an alarm does not record a dose.")
                        .foregroundStyle(.secondary)
                }
                Section("Dose 2 taken at") {
                    Picker("Recorded occurrence", selection: $takenNow) {
                        Text("Now").tag(true)
                        Text("Earlier tonight").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: takenNow) { isNow in
                        if !isNow {
                            let defaultEarlier = max(earliestSelectable, now.addingTimeInterval(-10 * 60))
                            earlierTime = min(now, defaultEarlier)
                        }
                        errorMessage = nil
                    }
                    if !takenNow {
                        HStack(spacing: 8) {
                            ForEach([10, 15, 30], id: \.self) { minutes in
                                let candidate = now.addingTimeInterval(Double(-minutes) * 60)
                                let isValid = candidate > confirmation.dose1Time
                                Button("\(minutes)m ago") {
                                    earlierTime = candidate
                                    errorMessage = nil
                                }
                                .buttonStyle(.bordered)
                                .font(.caption.weight(.medium))
                                .disabled(!isValid)
                            }
                        }
                        DatePicker(
                            "Taken at",
                            selection: $earlierTime,
                            in: min(earliestSelectable, now)...now,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .onChange(of: earlierTime) { _ in errorMessage = nil }
                    }
                }
                Section { Dose2WakeSelection(selection: $wakeMethod) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button {
                        guard !isSaving, scenePhase == .active else { return }
                        isSaving = true
                        errorMessage = nil
                        let occurrence = takenNow ? nil : earlierTime
                        Task {
                            let result = await coordinator.confirmDose2(
                                confirmation,
                                occurrence: occurrence,
                                wakeMethod: wakeMethod
                            )
                            isSaving = false
                            switch result {
                            case .success, .attentionRequired:
                                onCommitted(result)
                                dismiss()
                            case .blocked(let message), .retryRequired(let message):
                                errorMessage = message
                            case .needsConfirm:
                                errorMessage = "The timing or work warning changed. Cancel and review Record Dose 2 again."
                            }
                        }
                    } label: {
                        Text(takenNow ? "Yes — Record Dose 2 Now" : "Yes — Record Dose 2 Earlier")
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("dose2-confirm-record")
                    .disabled(isSaving)
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle("Confirm Dose 2")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("dose2-cancel-record")
                        .disabled(isSaving)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onDisappear { coordinator.cancelDose2Confirmation(confirmation) }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                coordinator.cancelDose2Confirmation(confirmation)
                dismiss()
            }
        }
    }
}

struct DoseButtonsSection: View {
    @ObservedObject var core: DoseTapCore
    @Binding var showEarlyDoseAlert: Bool
    @Binding var earlyDoseMinutes: Int
    @State private var workWakeWarning: WorkWakeWarning?
    @State private var dose1Review: DoseActionCoordinator.Dose1Review?
    @State private var dose2Confirmation: DoseActionCoordinator.Dose2Confirmation?
    @State private var showExpiredDose2Resolution = false
    @State private var expiredResolutionReferenceTime = Date()
    @State private var reasonCaptureMode: Dose2OutcomeReasonMode?
    @State private var actionFeedback: DoseActionFeedback?
    @State private var clearFeedbackTask: Task<Void, Never>?

    var coordinator: DoseActionCoordinator

    private let windowOpenMinutes: Double = 150

    var body: some View {
        VStack(spacing: 12) {
            Button(action: handlePrimaryButtonTap) {
                Text(primaryButtonText)
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .background(primaryButtonColor)
                    .cornerRadius(12)
            }
            .disabled(primaryButtonDisabled)
            .sheet(item: $dose1Review) { review in
                Dose1ReviewSheet(review: review, coordinator: coordinator, onCommitted: handleActionResult)
                    .nightModePresentation()
            }
            .sheet(item: $dose2Confirmation) { confirmation in
                Dose2RecordConfirmationSheet(confirmation: confirmation, coordinator: coordinator, onCommitted: handleActionResult)
                    .nightModePresentation()
            }
            .sheet(item: $workWakeWarning) { warning in
                Group {
                    if let repository = coordinator.sessionRepo {
                        WorkWakeWarningSheet(warning: warning, repository: repository, coordinator: coordinator, onResult: handleActionResult)
                    }
                }
                .nightModePresentation()
            }
            .sheet(isPresented: $showExpiredDose2Resolution) {
                Group {
                    if let repository = coordinator.sessionRepo, let dose1Time = core.dose1Time {
                        ExpiredDose2ResolutionSheet(
                            dose1Time: dose1Time,
                            referenceTime: expiredResolutionReferenceTime,
                            isAlreadyMarkedMissed: core.isSkipped,
                            repository: repository,
                            recordOccurrence: { occurrenceTime, reason, notes, workWarning, wakeMethod in
                                await coordinator.recordDose2Occurrence(
                                    at: occurrenceTime,
                                    warningConfirmed: true,
                                    acknowledgedWorkWarning: workWarning,
                                    reason: reason,
                                    reasonNotes: notes,
                                    surface: .sessionDetail, wakeMethod: wakeMethod
                                )
                            },
                            markMissed: { reason, notes in
                                await coordinator.skipDose(
                                    reason: reason,
                                    reasonNotes: notes,
                                    surface: .sessionDetail
                                )
                            },
                            onCommitted: handleActionResult
                        )
                    }
                }
                .nightModePresentation()
            }
            .sheet(item: $reasonCaptureMode) { mode in
                Group {
                    if mode == .earlyDose {
                        EarlyDoseOverrideSheet(minutesRemaining: earlyDoseMinutes, onConfirm: { reason, notes, wakeMethod in
                            Task {
                                let result = await coordinator.takeDose2(override: .earlyConfirmed,
                                    reason: reason, reasonNotes: notes, surface: .sessionDetail, wakeMethod: wakeMethod)
                                handleActionResult(result)
                                reasonCaptureMode = nil
                            }
                        }, onCancel: { reasonCaptureMode = nil })
                    } else {
                        Dose2OutcomeReasonSheet(
                            mode: mode,
                            onConfirm: { reason, notes in
                                Task {
                                    let result: DoseActionCoordinator.ActionResult
                                    switch mode {
                                    case .skipDose:
                                        result = await coordinator.skipDose(reason: reason, reasonNotes: notes)
                                    case .earlyDose:
                                        return // Early dosing uses the hold confirmation above.
                                    }
                                    handleActionResult(result)
                                    reasonCaptureMode = nil
                                }
                            },
                            onCancel: { reasonCaptureMode = nil }
                        )
                    }
                }
                .nightModePresentation()
            }

            if let actionFeedback {
                DoseActionFeedbackBanner(feedback: actionFeedback)
            }

            if core.currentStatus == .beforeWindow {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text("Dose 2 window not yet open")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(Color.orange.opacity(0.1))
                .cornerRadius(8)
            }

            HStack(spacing: 12) {
                Button(DoseControlCopy.snoozeLabel(minutes: coordinator.alarmService.snoozeDurationMinutes)) {
                    Task {
                        handleActionResult(await coordinator.snooze())
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!snoozeEnabled)

                Button("Skip Dose") {
                    reasonCaptureMode = .skipDose
                }
                .buttonStyle(.bordered)
                .disabled(!skipEnabled)
            }
        }
        .onDisappear {
            clearFeedbackTask?.cancel()
        }
    }

    private func handlePrimaryButtonTap() {
        if core.currentStatus == .closed
            || (core.currentStatus == .completed && core.isSkipped && core.dose2Time == nil) {
            expiredResolutionReferenceTime = Date()
            showExpiredDose2Resolution = true
            Haptics.light.play()
            return
        }

        Task {
            let isDose1 = core.dose1Time == nil
            let result = isDose1 ? await coordinator.takeDose1() : await coordinator.takeDose2()
            handleActionResult(result)
        }
    }

    private func handleActionResult(_ result: DoseActionCoordinator.ActionResult) {
        let presentation = DoseActionResultPresentation(result: result)
        if let feedback = presentation.feedback {
            showActionFeedback(feedback)
        }
        if let confirmation = presentation.confirmation {
            handleConfirmation(confirmation)
        }
    }

    private func handleConfirmation(_ confirmation: DoseActionCoordinator.ConfirmationType) {
        switch confirmation {
        case .dose1Record(let review):
            dose1Review = review
        case .dose2Record(let request):
            dose2Confirmation = request
        case .workWake(let warning):
            workWakeWarning = warning
        case .earlyDose(let minutes):
            earlyDoseMinutes = minutes
            showEarlyDoseAlert = true
        case .outsideWindowOccurrence, .afterSkip:
            expiredResolutionReferenceTime = Date()
            showExpiredDose2Resolution = true
        case .extraDose:
            showActionFeedback(
                DoseActionFeedback(
                    kind: .blocked,
                    title: "Extra dose requires Tonight",
                    message: "Open the Tonight dose controls to confirm an extra dose.",
                    systemImageName: "exclamationmark.triangle.fill"
                )
            )
        case .skipDose:
            reasonCaptureMode = .skipDose
        }
    }

    private func showActionFeedback(_ feedback: DoseActionFeedback) {
        actionFeedback = feedback
        clearFeedbackTask?.cancel()
        clearFeedbackTask = Task {
            let delay: UInt64 = feedback.kind == .blocked ? 6_000_000_000 : 3_000_000_000
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if actionFeedback == feedback {
                    actionFeedback = nil
                }
            }
        }
    }

    private var primaryButtonText: String {
        switch core.currentStatus {
        case .noDose1: return "Take Dose 1"
        case .beforeWindow: return "Waiting..."
        case .active, .nearClose: return "Record Dose 2"
        case .closed: return "Resolve Dose 2"
        case .completed:
            return core.isSkipped && core.dose2Time == nil ? "Correct Dose 2 Record" : "Complete ✓"
        case .finalizing: return "Check-In"
        }
    }

    private var primaryButtonColor: Color {
        switch core.currentStatus {
        case .noDose1: return .blue
        case .beforeWindow: return .gray
        case .active: return .green
        case .nearClose: return .orange
        case .closed: return .orange
        case .completed: return .purple
        case .finalizing: return .yellow
        }
    }

    private var snoozeEnabled: Bool {
        if case .snoozeEnabled = core.windowContext.snooze { return true }
        return false
    }

    private var skipEnabled: Bool {
        if case .skipEnabled = core.windowContext.skip { return true }
        return false
    }

    private var primaryButtonDisabled: Bool {
        if core.currentStatus == .completed && core.isSkipped && core.dose2Time == nil {
            return false
        }
        return core.currentStatus == .completed
    }
}

enum Dose2OutcomeReasonMode: Identifiable {
    case earlyDose
    case skipDose

    var id: String {
        switch self {
        case .earlyDose: return "early_dose"
        case .skipDose: return "skip_dose"
        }
    }
}

struct Dose2OutcomeReasonSheet: View {
    let mode: Dose2OutcomeReasonMode
    let onConfirm: (String?, String?) -> Void
    let onCancel: () -> Void

    @State private var takenReason: Dose2TakenReason = .unsure
    @State private var skippedReason: Dose2SkippedReason = .unsure
    @State private var notes = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(promptText)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Section(mode == .skipDose ? "Skip Reason" : "Timing Reason") {
                    if mode == .skipDose {
                        Picker("Reason", selection: $skippedReason) {
                            ForEach(Dose2SkippedReason.allCases, id: \.self) { reason in
                                Text(reason.displayText).tag(reason)
                            }
                        }
                    } else {
                        Picker("Reason", selection: $takenReason) {
                            ForEach(Dose2TakenReason.allCases, id: \.self) { reason in
                                Text(reason.displayText).tag(reason)
                            }
                        }
                    }
                }

                Section("Notes") {
                    TextField("Optional notes", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .navigationTitle(titleText)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmText) {
                        onConfirm(selectedReason, normalizedNotes)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var selectedReason: String? {
        switch mode {
        case .skipDose:
            return skippedReason == .unsure ? nil : skippedReason.rawValue
        case .earlyDose:
            return takenReason == .unsure ? nil : takenReason.rawValue
        }
    }

    private var normalizedNotes: String? {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var titleText: String {
        switch mode {
        case .earlyDose: return "Early Dose Reason"
        case .skipDose: return "Skip Dose Reason"
        }
    }

    private var confirmText: String {
        switch mode {
        case .skipDose: return "Skip Dose"
        default: return "Continue"
        }
    }

    private var promptText: String {
        switch mode {
        case .earlyDose:
            return "Capture why you are taking Dose 2 before the window opened."
        case .skipDose:
            return "Capture why Dose 2 is being skipped now."
        }
    }
}

struct EarlyDoseOverrideSheet: View {
    let minutesRemaining: Int
    var dose1Time: Date? = nil
    let onConfirm: (String?, String?, Dose2WakeKind) -> Void
    let onCancel: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    @State private var holdProgress: CGFloat = 0
    @State private var wakeMethod: Dose2WakeKind = .unknown
    @State private var isHolding = false
    @State private var holdTimer: Timer?
    @State private var takenReason: Dose2TakenReason = .unsure
    @State private var notes = ""

    private let requiredHoldDuration: CGFloat = 3.0

    private func liveMinutesRemaining(at now: Date) -> Int {
        guard let dose1Time else { return minutesRemaining }
        let remaining = dose1Time.addingTimeInterval(150 * 60).timeIntervalSince(now)
        return max(0, Int(ceil(remaining / 60)))
    }

    var body: some View {
        ScrollView {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 52))
                    .foregroundColor(.red)

                Text("Record Early Dose 2")
                    .font(.title2.bold())

                Text("Confirm only if you already took Dose 2 before the window opened. This records history; it does not advise taking medication early.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            .padding(.top, 20)

            TimelineView(.periodic(from: .now, by: 15)) { context in
                let remaining = liveMinutesRemaining(at: context.date)
                VStack(alignment: .leading, spacing: 12) {
                    WarningRow(
                        icon: "clock.badge.exclamationmark",
                        text: remaining > 0
                            ? "\(TimeIntervalMath.formatMinutes(remaining)) before window opens"
                            : "Dose 2 window has now opened",
                        color: .orange
                    )
                    WarningRow(icon: "pills.fill", text: "Recorded as an early dose for your safety log", color: .red)
                }
                .padding()
                .background(Color.red.opacity(0.1))
                .cornerRadius(12)
                .padding(.horizontal)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("Why was Dose 2 taken early?")
                    .font(.headline)
                Picker("Reason", selection: $takenReason) {
                    ForEach(Dose2TakenReason.allCases, id: \.self) { reason in
                        Text(reason.displayText).tag(reason)
                    }
                }
                .pickerStyle(.menu)

                TextField("Optional notes", text: $notes, axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal)

            Dose2WakeSelection(selection: $wakeMethod).padding(.horizontal)

            VStack(spacing: 12) {
                Text("Hold for 3 seconds to record")
                    .font(.caption)
                    .foregroundColor(.secondary)

                ZStack {
                    Circle()
                        .stroke(Color.gray.opacity(0.3), lineWidth: 8)
                        .frame(width: 100, height: 100)

                    Circle()
                        .trim(from: 0, to: holdProgress)
                        .stroke(Color.red, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .frame(width: 100, height: 100)
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.1), value: holdProgress)

                    Image(systemName: isHolding ? "hand.tap.fill" : "hand.tap")
                        .font(.title)
                        .foregroundColor(isHolding ? .red : .gray)
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in if !isHolding { startHolding() } }
                        .onEnded { _ in stopHolding() }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Record early Dose 2 already taken")
                .accessibilityHint("Hold for 3 seconds, or activate the custom action with VoiceOver or Switch Control")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Record early Dose 2 already taken") {
                    triggerConfirm()
                }
            }

            Button("Cancel") { onCancel() }
                .font(.headline)
                .foregroundColor(.blue)
                .padding(.bottom, 30)
        }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onDisappear { stopHolding() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { stopHolding() }
        }
    }

    private func triggerConfirm() {
        guard scenePhase == .active else { return }
        stopHolding()
        Haptics.warning.play()
        onConfirm(selectedReason, normalizedNotes, wakeMethod)
    }

    private func startHolding() {
        isHolding = true
        holdProgress = 0
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            guard isHolding, scenePhase == .active else { stopHolding(); return }
            holdProgress += 0.05 / requiredHoldDuration
            if holdProgress >= 1.0 {
                holdTimer?.invalidate()
                Haptics.warning.play()
                onConfirm(selectedReason, normalizedNotes, wakeMethod)
            }
        }
    }

    private func stopHolding() {
        isHolding = false
        holdTimer?.invalidate()
        withAnimation(.easeOut(duration: 0.3)) { holdProgress = 0 }
    }

    private var selectedReason: String? {
        takenReason == .unsure ? nil : takenReason.rawValue
    }

    private var normalizedNotes: String? {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct WarningRow: View {
    let icon: String
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundColor(color)
                .frame(width: 24)
            Text(text)
                .font(.subheadline)
        }
    }
}

struct WorkWakeWarningSheet: View {
    @State var warning: WorkWakeWarning
    let repository: SessionRepository
    var coordinator: DoseActionCoordinator? = nil
    var recordOccurrence: ((WorkWakeWarning) async -> DoseActionCoordinator.ActionResult)? = nil
    let onResult: (DoseActionCoordinator.ActionResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var saving = false
    @State private var changingWake = false
    @State private var wakeTime = Date()
    @State private var dose2Confirmation: DoseActionCoordinator.Dose2Confirmation?

    var body: some View {
        NavigationStack {
            Form {
                if !changingWake {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Later than your work-night target", systemImage: "clock.badge.exclamationmark")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Text("The selected dose time is later than the target you saved for this working date.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    LabeledContent("Working date", value: warning.dateLabel)
                    LabeledContent("Wake time", value: warning.wakeLabel)
                    LabeledContent("Warning target", value: warning.target.title)
                } footer: {
                    Text("Times use \(warning.timeZoneIdentifier). This advisory does not change your medication timing window.")
                }
                Section {
                    Button("Continue to Record Dose 2") {
                        saving = true
                        Task {
                            let result: DoseActionCoordinator.ActionResult
                            if let recordOccurrence {
                                result = await recordOccurrence(warning)
                            } else if let coordinator {
                                result = await coordinator.takeDose2(acknowledgedWorkWarning: warning)
                            } else {
                                result = .blocked(reason: "Reopen the dose record and retry.")
                            }
                            saving = false
                            switch result {
                            case .success, .attentionRequired:
                                dismiss()
                                onResult(result)
                            case .needsConfirm(.workWake(let updated)):
                                warning = updated
                                error = "Your schedule changed. Review the updated warning."
                            case .needsConfirm(.dose2Record(let confirmation)):
                                dose2Confirmation = confirmation
                            case .blocked(let message), .retryRequired(let message): error = message
                            case .needsConfirm: error = "Dose state changed. Cancel and review the current dose action."
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .disabled(saving)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .sheet(item: $dose2Confirmation) { confirmation in
                        Group {
                            if let coordinator {
                                Dose2RecordConfirmationSheet(confirmation: confirmation, coordinator: coordinator) { result in
                                    onResult(result)
                                    dismiss()
                                }
                            }
                        }
                        .nightModePresentation()
                    }
                }
                Section {
                    Button {
                        saveException(isWorking: false)
                    } label: {
                        Label("I'm not working this date", systemImage: "calendar.badge.minus")
                    }
                    .accessibilityLabel("I'm Not Working \(warning.dateLabel)")
                    .disabled(saving)
                    Button {
                        wakeTime = warning.requiredWake
                        changingWake = true
                    } label: {
                        Label("Change this date's wake time", systemImage: "alarm")
                    }
                    .accessibilityLabel("Change \(warning.dateLabel)'s Wake Time")
                    .disabled(saving)
                } header: {
                    Text("Adjust this date")
                } footer: {
                    Text("Schedule changes leave Dose 2 unrecorded.")
                }
                }
                if changingWake {
                    Section {
                        DatePicker("Required wake", selection: $wakeTime, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .accessibilityLabel("Required wake time")
                            .environment(\.timeZone, TimeZone(identifier: warning.timeZoneIdentifier) ?? .current)
                        Button("Save Wake Time") { saveException(isWorking: true) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .frame(maxWidth: .infinity)
                            .disabled(saving)
                    } header: {
                        Text(warning.dateLabel)
                    } footer: {
                        Text("Times use \(warning.timeZoneIdentifier). This updates only this date and leaves Dose 2 unrecorded. Your recurring schedule stays the same.")
                    }
                }
                if let error { Text(error).foregroundStyle(.primary).accessibilityLabel("Not saved. \(error)") }
            }
            .navigationTitle(changingWake ? "Change Wake Time" : "Work and Wake Warning")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) } }
        }
        .interactiveDismissDisabled(saving)
    }

    private func saveException(isWorking: Bool) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: warning.timeZoneIdentifier) ?? .current
        let minutes = changingWake ? calendar.component(.hour, from: wakeTime) * 60 + calendar.component(.minute, from: wakeTime) : nil
        let result = repository.changeWorkWakeDate(warning, isWorking: isWorking, wakeMinutes: minutes)
        if result.isCommitted {
            dismiss() // Schedule changes never submit a medication action.
        } else {
            error = result.failure?.detail ?? "Schedule was not saved. Please retry."
        }
    }
}

/// Session-bound retrospective recording flow for an extra dose already taken after Dose 2 (N5).
struct ExtraDoseRecordSheet: View {
    let confirmation: DoseActionCoordinator.ExtraDoseConfirmation
    let coordinator: DoseActionCoordinator
    let onResult: (DoseActionCoordinator.ActionResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var holdProgress: CGFloat = 0
    @State private var isHolding = false
    @State private var holdTimer: Timer?
    @State private var isSaving = false
    @State private var notes = ""
    @State private var errorMessage: String?

    private let requiredHoldDuration: CGFloat = 3.0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .font(.system(size: 52))
                            .foregroundColor(.red)
                        Text("Record Extra Dose Already Taken")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        Text("Dose 2 was already recorded at \(confirmation.dose2Time.formatted(date: .omitted, time: .shortened)). Confirm only if you already took an additional dose tonight. This records history; it does not advise taking medication.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 16)
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Notes (optional)")
                            .font(.headline)
                        TextField("What happened?", text: $notes, axis: .vertical)
                            .lineLimit(2...4)
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(.horizontal)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .padding(.horizontal)
                    }

                    VStack(spacing: 12) {
                        Text("Hold for 3 seconds to record extra dose")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        ZStack {
                            Circle()
                                .stroke(Color.gray.opacity(0.3), lineWidth: 8)
                                .frame(width: 100, height: 100)
                            Circle()
                                .trim(from: 0, to: holdProgress)
                                .stroke(Color.red, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                                .frame(width: 100, height: 100)
                                .rotationEffect(.degrees(-90))
                                .animation(.linear(duration: 0.1), value: holdProgress)
                            Image(systemName: isHolding ? "hand.tap.fill" : "hand.tap")
                                .font(.title)
                                .foregroundColor(isHolding ? .red : .gray)
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in if !isHolding && !isSaving { startHolding() } }
                                .onEnded { _ in stopHolding() }
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Record extra dose already taken")
                        .accessibilityHint("Hold for 3 seconds, or activate the custom action with VoiceOver or Switch Control")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(named: "Record extra dose already taken") {
                            submitExtraDose()
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("Extra Dose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onDisappear {
            stopHolding()
            coordinator.cancelExtraDoseConfirmation(confirmation)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                stopHolding()
                coordinator.cancelExtraDoseConfirmation(confirmation)
                if !isSaving { dismiss() }
            }
        }
    }

    private func startHolding() {
        isHolding = true
        holdProgress = 0
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            guard isHolding, scenePhase == .active else { stopHolding(); return }
            holdProgress += 0.05 / requiredHoldDuration
            if holdProgress >= 1.0 {
                stopHolding()
                submitExtraDose()
            }
        }
    }

    private func stopHolding() {
        isHolding = false
        holdTimer?.invalidate()
        withAnimation(.easeOut(duration: 0.2)) { holdProgress = 0 }
    }

    private func submitExtraDose() {
        guard !isSaving, scenePhase == .active else { return }
        isSaving = true
        errorMessage = nil
        Haptics.warning.play()
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let result = await coordinator.confirmExtraDose(
                confirmation,
                reason: nil,
                reasonNotes: trimmed.isEmpty ? nil : trimmed
            )
            isSaving = false
            switch result {
            case .success, .attentionRequired:
                onResult(result)
                dismiss()
            case .blocked(let detail), .retryRequired(let detail):
                errorMessage = detail
            case .needsConfirm:
                errorMessage = "The session changed. Cancel and review Tonight again."
            }
        }
    }
}
