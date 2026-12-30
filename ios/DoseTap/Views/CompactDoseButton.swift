import SwiftUI
import DoseCore
import os.log

// MARK: - Compact Dose Button
struct CompactDoseButton: View {
    @ObservedObject var core: DoseTapCore
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject var undoState: UndoStateManager
    @ObservedObject var sessionRepo: SessionRepository
    @EnvironmentObject var themeManager: ThemeManager
    @Binding var showExtraDoseWarning: Bool  // For second dose 2 attempt
    /// Optional binding to open Morning Check-In sheet when user taps primary
    /// button in `.finalizing` state.
    var showMorningCheckIn: Binding<Bool>? = nil
    @State private var dose1Review: DoseActionCoordinator.Dose1Review?
    @State private var dose2Confirmation: DoseActionCoordinator.Dose2Confirmation?
    @State private var bedtimeReview: DoseActionCoordinator.BedtimeDose2Review?
    @State private var deferredBedtimeReview: DoseActionCoordinator.BedtimeDose2Review?
    @State private var actionFeedback: DoseActionFeedback?
    @State private var clearFeedbackTask: Task<Void, Never>?
    
    /// Centralized coordinator for all dose actions.
    var coordinator: DoseActionCoordinator
    // The primary action disappears when the entry commits. Tonight owns its receipt.
    let onBedtimeCommitted: (DoseActionCoordinator.ActionResult) -> Void
    
    private let windowOpenMinutes: Double = 150
    
    var body: some View {
        VStack(spacing: 8) {
            // Prepare nudge: 5-min pre-window warning
            if let prepareMinutes = prepareNudgeMinutes {
                HStack(spacing: 8) {
                    Image(systemName: "bell.badge.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                    Text(prepareMinutes <= 1
                         ? "Dose 2 window opens in under a minute"
                         : "Dose 2 window opens in \(prepareMinutes) min")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.orange.opacity(0.12))
                )
                .padding(.horizontal)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(prepareMinutes <= 1
                                    ? "Dose 2 window opens in under a minute. Get ready."
                                    : "Dose 2 window opens in \(prepareMinutes) minutes. Get ready.")
                .accessibilityAddTraits(.updatesFrequently)
            }

            Button(action: handlePrimaryButtonTap) {
                VStack(spacing: 2) {
                    Text(copy.title)
                        .font(.headline)
                    if let subtitle = copy.subtitle {
                        Text(subtitle)
                            .font(.caption.weight(.medium))
                    }
                }
                .foregroundColor(primaryButtonTextColor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                // Grows with Dynamic Type; never shorter than the 44pt HIG minimum.
                .frame(minHeight: 50)
                .padding(.vertical, 6)
                .background(primaryButtonColor)
                .cornerRadius(12)
            }
            // Accessibility: the spoken label always contains the visible text
            // so Voice Control commands such as "Tap Record Dose 2" work.
            .accessibilityIdentifier("dose-primary-action")
            .accessibilityLabel(copy.accessibilityLabel)
            .accessibilityValue(copy.accessibilityValue)
            .accessibilityHint(copy.accessibilityHint)
            // Closed timing phases remain actionable so the record can be resolved.
            .padding(.horizontal)
            .sheet(item: $dose1Review) { review in
                Dose1ReviewSheet(review: review, coordinator: coordinator, onCommitted: handleActionResult)
                    .nightModePresentation()
            }
            .sheet(item: $dose2Confirmation, onDismiss: {
                if let pending = deferredBedtimeReview {
                    deferredBedtimeReview = nil
                    bedtimeReview = pending
                }
            }) { confirmation in
                Dose2RecordConfirmationSheet(
                    confirmation: confirmation,
                    coordinator: coordinator,
                    onCommitted: handleActionResult,
                    onSwitchToOutsideWindow: { selectedDate, wake in
                        if let review = coordinator.transitionToOutsideWindowReview(from: confirmation, occurrence: selectedDate, wakeMethod: wake) {
                            deferredBedtimeReview = review
                        } else {
                            handleActionResult(.blocked(reason: "The session changed. Reopen Record Dose 2 to review it."))
                        }
                    }
                )
                .nightModePresentation()
            }
            .sheet(item: $bedtimeReview) { review in
                BedtimeDose2Sheet(review: review, coordinator: coordinator, onCommitted: onBedtimeCommitted)
                    .nightModePresentation()
            }

            if let actionFeedback {
                DoseActionFeedbackBanner(feedback: actionFeedback)
                    .padding(.horizontal)
            }
            
            // Secondary buttons row
            if core.currentStatus != .noDose1 && core.currentStatus != .dose1TimeUnknown && core.currentStatus != .completed {
                HStack(spacing: 12) {
                    Button {
                        Task {
                            handleActionResult(await coordinator.snooze())
                        }
                    } label: {
                        Label(DoseControlCopy.snoozeLabel(minutes: coordinator.alarmService.snoozeDurationMinutes), systemImage: "bell.badge")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!snoozeEnabled)
                    
                    Button {
                        openBedtimeReview(skipOnly: true)
                    } label: {
                        Label("Skip", systemImage: "forward.fill")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!skipEnabled)
                    .accessibilityIdentifier("dose2-skip")
                }
            }
        }
        .onDisappear {
            clearFeedbackTask?.cancel()
        }
        .onReceive(URLRouter.shared.$dose2ReviewRequest.compactMap { $0 }) { _ in
            // The alarm screen asked for the normal Dose 2 review. Only phases
            // where Tonight's own button reviews Dose 2 respond (DOSETAP-90).
            // Take the request first so a redraw cannot replay it.
            guard URLRouter.shared.takeDose2ReviewRequest(),
                  Self.respondsToDose2ReviewRequest(core.currentStatus) else { return }
            handlePrimaryButtonTap()
        }
        .onReceive(URLRouter.shared.$skipReviewRequest.compactMap { $0?.id }) { _ in
            guard let surface = URLRouter.shared.takeSkipReviewRequest(),
                  skipEnabled else { return }
            openBedtimeReview(skipOnly: true, surface: surface)
        }
    }

    static func respondsToDose2ReviewRequest(_ status: DoseStatus) -> Bool {
        switch status {
        case .beforeWindow, .active, .nearClose, .closed: return true
        case .noDose1, .dose1TimeUnknown, .completed, .finalizing: return false
        }
    }
    
    private func handlePrimaryButtonTap() {
        // P0-01: Unknown-time Dose 1 never opens prospective Dose 2, bedtime exception, or duplicate Dose 1 flows.
        if core.currentStatus == .dose1TimeUnknown {
            handleActionResult(.blocked(
                reason: "Dose 1 was logged without a confirmed time. Use Edit tonight's doses to review Dose 1 or record Dose 2."
            ))
            return
        }

        // Finalizing: primary button acts as morning check-in launcher.
        if core.currentStatus == .finalizing, let binding = showMorningCheckIn {
            binding.wrappedValue = true
            Haptics.light.play()
            return
        }

        if core.currentStatus == .closed
            || (core.currentStatus == .completed && core.isSkipped && core.dose2Time == nil && !core.isDose2TimeUnknown) {
            openBedtimeReview()
            Haptics.light.play()
            return
        }

        // N5: Tapping "Complete ✓" once Dose 2 is recorded must never open an extra-dose confirmation.
        if core.currentStatus == .completed && (core.dose2Time != nil || core.isDose2TimeUnknown) {
            showActionFeedback(
                DoseActionFeedback(
                    kind: .success,
                    title: "Both doses recorded",
                    message: "Use Edit tonight's doses to correct a time.",
                    systemImageName: "checkmark.circle.fill"
                )
            )
            return
        }

        Task {
            let result: DoseActionCoordinator.ActionResult
            if core.dose1Time == nil && !core.isDose1TimeUnknown {
                result = await coordinator.takeDose1()
            } else {
                result = await coordinator.reviewDose2OnTonight()
            }
            handleActionResult(result)
        }
    }
    
    private func openBedtimeReview(skipOnly: Bool = false, surface: RegistrationSurface = .tonightButton) {
        guard let review = coordinator.prepareBedtimeDose2Review(skipOnly: skipOnly, surface: surface) else {
            handleActionResult(.blocked(reason: "Check the current Dose 1 time and Dose 2 status in Edit tonight’s doses."))
            return
        }
        bedtimeReview = review
    }

    private func handleActionResult(_ result: DoseActionCoordinator.ActionResult) {
        let presentation = DoseActionResultPresentation(result: result)
        if let feedback = presentation.feedback {
            if case .attentionRequired = result, coordinator.completionCleanupNotice != nil {
                // Tonight displays the persistent completion-cleanup warning above replaceable views.
            } else {
                showActionFeedback(feedback)
            }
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
        case .workWake:
            handleActionResult(.blocked(reason: "Your work schedule changed. Reopen Record Dose 2 to review it."))
        case .earlyDose, .outsideWindowOccurrence, .afterSkip:
            openBedtimeReview()
        case .extraDose:
            showExtraDoseWarning = true
        case .skipDose(let surface):
            openBedtimeReview(skipOnly: true, surface: surface)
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

    private var copy: DoseControlCopy.Primary {
        DoseControlCopy.primary(
            status: core.currentStatus,
            isSkipped: core.isSkipped,
            hasDose2: core.dose2Time != nil || core.isDose2TimeUnknown
        )
    }

    private var primaryButtonTextColor: Color {
        switch core.currentStatus {
        case .active, .nearClose, .finalizing, .beforeWindow, .closed:
            return .black
        case .dose1TimeUnknown:
            // White on system gray is below 3:1; use the primary label color.
            return .primary
        default:
            return .white
        }
    }

    private var primaryButtonColor: Color {
        let theme = themeManager.currentTheme
        switch core.currentStatus {
        case .noDose1: return theme == .night ? theme.buttonBackground : .blue
        case .dose1TimeUnknown: return Color(.systemGray4)
        case .beforeWindow, .closed: return .orange
        case .active: return theme == .night ? theme.successColor : .green
        case .nearClose: return theme == .night ? theme.warningColor : .orange
        case .completed: return theme == .night ? Color(red: 0.6, green: 0.3, blue: 0.2) : .purple
        case .finalizing: return theme == .night ? theme.warningColor : .yellow
        }
    }
    
    /// Minutes until the Dose 2 window opens, when <= 5 min remain and we're in pre-window.
    /// Returns nil outside the 5-min prepare zone so the banner hides.
    private var prepareNudgeMinutes: Int? {
        guard core.currentStatus == .beforeWindow,
              let dose1Time = core.measurableDose1Time else { return nil }
        let windowOpensAt = dose1Time.addingTimeInterval(windowOpenMinutes * 60)
        let remaining = windowOpensAt.timeIntervalSince(coordinator.dateProvider.now())
        guard remaining > 0, remaining <= 5 * 60 else { return nil }
        return max(1, Int(ceil(remaining / 60)))
    }

    private var snoozeEnabled: Bool {
        guard core.currentStatus != .dose1TimeUnknown else { return false }
        if case .snoozeEnabled = core.windowContext.snooze { return true }
        return false
    }
    
    private var skipEnabled: Bool {
        if case .skipEnabled = core.windowContext.skip { return true }
        return false
    }
}

// MARK: - Dose Control Copy

/// Visible text and spoken text for dose controls. Kept as pure values so the
/// label rules can be unit tested without rendering a view.
enum DoseControlCopy {
    struct Primary: Equatable {
        let title: String
        let subtitle: String?
        let accessibilityLabel: String
        let accessibilityValue: String
        let accessibilityHint: String
    }

    /// The snooze button names the configured duration (1–30 minutes).
    static func snoozeLabel(minutes: Int) -> String {
        "Snooze +\(max(1, min(30, minutes)))m"
    }

    static func primary(status: DoseStatus, isSkipped: Bool, hasDose2: Bool) -> Primary {
        switch status {
        case .noDose1:
            return Primary(title: "Record Dose 1", subtitle: nil,
                           accessibilityLabel: "Record Dose 1", accessibilityValue: "",
                           accessibilityHint: "Opens the Dose 1 review before anything is recorded")
        case .dose1TimeUnknown:
            return Primary(title: "Dose 1 Time Unconfirmed",
                           subtitle: "Use Edit tonight's doses to review or log Dose 2",
                           accessibilityLabel: "Dose 1 Time Unconfirmed. Use Edit tonight's doses to review or log Dose 2",
                           accessibilityValue: "Timing unconfirmed",
                           accessibilityHint: "Opens guidance to review or edit tonight's doses")
        case .beforeWindow, .closed:
            let early = status == .beforeWindow
            let subtitle = early ? "Early · Only log a dose already taken" : "Late · Only log a dose already taken"
            return Primary(title: "Review Dose 2", subtitle: subtitle,
                           accessibilityLabel: "Review Dose 2. \(subtitle)",
                           accessibilityValue: early ? "Window not open" : "The planned window has ended",
                           accessibilityHint: early
                               ? "Opens the early warning. Nothing is recorded unless you confirm"
                               : "Opens the late warning. You can also mark Dose 2 missed")
        case .active:
            return Primary(title: "Record Dose 2", subtitle: nil,
                           accessibilityLabel: "Record Dose 2", accessibilityValue: "Window is open",
                           accessibilityHint: "Opens the Dose 2 confirmation")
        case .nearClose:
            return Primary(title: "Record Dose 2", subtitle: nil,
                           accessibilityLabel: "Record Dose 2", accessibilityValue: "Window closing soon",
                           accessibilityHint: "Opens the Dose 2 confirmation before the window closes")
        case .completed:
            if isSkipped && !hasDose2 {
                return Primary(title: "Correct Dose 2 Record", subtitle: nil,
                               accessibilityLabel: "Correct Dose 2 Record", accessibilityValue: "Dose 2 is marked missed",
                               accessibilityHint: "Opens the Dose 2 correction")
            }
            return Primary(title: "Complete ✓", subtitle: nil,
                           accessibilityLabel: "Complete", accessibilityValue: "Dose 2 outcome recorded",
                           accessibilityHint: "")
        case .finalizing:
            return Primary(title: "Check-In", subtitle: nil,
                           accessibilityLabel: "Check-In", accessibilityValue: "Morning check-in needed",
                           accessibilityHint: "Opens the morning check-in")
        }
    }
}
