import SwiftUI
import UIKit
import DoseCore
import os.log

// MARK: - Home Presentation State
struct HomePresentationState: Equatable {
    enum Primary: Equatable {
        case previousSessionNeedsReview
        case tonightReady
        case dose1TimeUnknown
        case dose2Waiting
        case dose2Ready
        case dose2NeedsResolution
        case morningCloseout
        case reviewOnly
    }

    struct PriorSessionReview: Equatable {
        let sessionDate: String
        let isBlocking: Bool
    }

    let primary: Primary
    let priorSessionReview: PriorSessionReview?

    var isBlockedByPriorSession: Bool {
        primary == .previousSessionNeedsReview
    }

    var showsDoseStatusCard: Bool {
        switch primary {
        case .dose1TimeUnknown, .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout:
            return true
        case .previousSessionNeedsReview, .tonightReady, .reviewOnly:
            return false
        }
    }

    var showsDosePrimaryAction: Bool {
        switch primary {
        case .tonightReady, .dose1TimeUnknown, .dose2Waiting, .dose2Ready, .dose2NeedsResolution:
            return true
        case .previousSessionNeedsReview, .morningCloseout, .reviewOnly:
            return false
        }
    }

    var showsWakeAction: Bool {
        primary == .morningCloseout
    }

    var showsPreSleepCard: Bool {
        switch primary {
        case .previousSessionNeedsReview, .reviewOnly:
            return false
        case .tonightReady, .dose1TimeUnknown, .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout:
            return true
        }
    }

    var showsQuickLog: Bool {
        switch primary {
        case .previousSessionNeedsReview, .reviewOnly:
            return false
        case .tonightReady, .dose1TimeUnknown, .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout:
            return true
        }
    }

    var showsSessionSummary: Bool {
        switch primary {
        case .previousSessionNeedsReview, .tonightReady:
            return false
        case .dose1TimeUnknown, .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout, .reviewOnly:
            return true
        }
    }

    var showsWeeklyInsights: Bool {
        !isBlockedByPriorSession
    }

    var showsLiveDoseIntervals: Bool {
        switch primary {
        case .dose1TimeUnknown, .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout, .reviewOnly:
            return true
        case .previousSessionNeedsReview, .tonightReady:
            return false
        }
    }
}

enum HomeStateResolver {
    static func resolve(
        doseStatus: DoseStatus,
        currentSessionDate: String,
        activeSessionDate: String?,
        incompleteSessionDate: String?,
        awaitingRolloverMessage: String?,
        checkInCompleted: Bool,
        hasMorningCheckIn: Bool
    ) -> HomePresentationState {
        let priorReview = incompleteSessionDate.map { sessionDate in
            HomePresentationState.PriorSessionReview(
                sessionDate: sessionDate,
                isBlocking: incompleteSessionBlocksCurrentSession(
                    sessionDate: sessionDate,
                    currentSessionDate: currentSessionDate,
                    activeSessionDate: activeSessionDate,
                    awaitingRolloverMessage: awaitingRolloverMessage
                )
            )
        }

        if let priorReview, priorReview.isBlocking {
            return HomePresentationState(primary: .previousSessionNeedsReview, priorSessionReview: priorReview)
        }

        if checkInCompleted || hasMorningCheckIn {
            return HomePresentationState(primary: .reviewOnly, priorSessionReview: priorReview)
        }

        let primary: HomePresentationState.Primary
        switch doseStatus {
        case .noDose1:
            primary = .tonightReady
        case .dose1TimeUnknown:
            primary = .dose1TimeUnknown
        case .beforeWindow:
            primary = .dose2Waiting
        case .active, .nearClose:
            primary = .dose2Ready
        case .closed:
            primary = .dose2NeedsResolution
        case .completed, .finalizing:
            primary = .morningCloseout
        }

        return HomePresentationState(primary: primary, priorSessionReview: priorReview)
    }

    private static func incompleteSessionBlocksCurrentSession(
        sessionDate: String,
        currentSessionDate: String,
        activeSessionDate: String?,
        awaitingRolloverMessage: String?
    ) -> Bool {
        if sessionDate == currentSessionDate { return true }
        if sessionDate == activeSessionDate { return true }
        return awaitingRolloverMessage != nil && sessionDate == activeSessionDate
    }
}

enum TonightNightlyBarrier: Equatable {
    case none
    case verifiedClosedNight
    case morningCheckInDue
    case historyReviewRequired
    case readFailure

    static func resolve(
        lastStorageReadFailed: Bool,
        hasUnprojectedMedicationEvidence: Bool,
        isCurrentNightVerifiedClosed: Bool,
        hasLinkedMissedCheckIn: Bool = false
    ) -> Self {
        if lastStorageReadFailed { return .readFailure }
        if hasUnprojectedMedicationEvidence {
            if isCurrentNightVerifiedClosed { return .verifiedClosedNight }
            return hasLinkedMissedCheckIn ? .morningCheckInDue : .historyReviewRequired
        }
        return .none
    }

    var allowsIndependentRecords: Bool { self != .readFailure }
    var allowsNightlyDoseActions: Bool { self == .none }
}

// MARK: - Legacy Tonight View
struct LegacyTonightView: View {
    @ObservedObject var core: DoseTapCore
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject var undoState: UndoStateManager
    @ObservedObject var coordinator: DoseActionCoordinator
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isInSplitView) private var isInSplitView
    @ObservedObject var sessionRepo: SessionRepository
    @ObservedObject private var sleepPlanStore = SleepPlanStore.shared
    @State private var showMorningCheckIn = false
    @State private var showPreSleepLog = false
    @State private var showMedications = false
    @State private var showExtraDoseWarning = false  // For second dose 2 attempt
    @Environment(\.scenePhase) private var scenePhase
    // A save may replace the entire Tonight screen with a storage warning.
    @State private var dose1Review: DoseActionCoordinator.Dose1Review?
    @State private var dose2Confirmation: DoseActionCoordinator.Dose2Confirmation?
    @State private var bedtimeReview: DoseActionCoordinator.BedtimeDose2Review?
    @State private var deferredBedtimeReview: DoseActionCoordinator.BedtimeDose2Review?
    @State private var extraDoseConfirmation: DoseActionCoordinator.ExtraDoseConfirmation?
    @State private var showEditTonightDoses = false
    @State private var overrideFeedback: DoseActionFeedback?
    @State private var receiptID = UUID()
    @Binding private var recordingUsesSplitView: Bool?
    @State private var incompleteSessionDate: String? = nil
    @State private var showIncompleteCheckIn = false
    @State private var preSleepLog: StoredPreSleepLog? = nil
    @State private var preSleepEditingLog: StoredPreSleepLog? = nil
    @State private var morningCheckIn: StoredMorningCheckIn? = nil
    @State private var closedNight: ClosedNightReview?
    @State private var closedNightEditor: ClosedNightReview?
    @State private var upcomingLogDate: String?
    @State private var showingNightReview = false

    init(
        core: DoseTapCore,
        eventLogger: EventLogger,
        undoState: UndoStateManager,
        coordinator: DoseActionCoordinator,
        recordingUsesSplitView: Binding<Bool?> = .constant(nil),
        sessionRepo: SessionRepository? = nil
    ) {
        self.core = core
        self.eventLogger = eventLogger
        self.undoState = undoState
        self.coordinator = coordinator
        self._recordingUsesSplitView = recordingUsesSplitView
        self._sessionRepo = ObservedObject(wrappedValue: sessionRepo ?? .shared)
    }

    private var nightlyBarrier: TonightNightlyBarrier {
        let review = closedNight?.sessionDate == sessionRepo.currentSessionKey ? closedNight : nil
        return TonightNightlyBarrier.resolve(
            lastStorageReadFailed: sessionRepo.lastStorageReadFailed,
            hasUnprojectedMedicationEvidence: sessionRepo.hasUnprojectedMedicationEvidence,
            isCurrentNightVerifiedClosed: review?.checkIn != nil,
            hasLinkedMissedCheckIn: review != nil && review?.checkIn == nil
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if isInSplitView {
                tonightContent
            } else {
                NavigationStack { tonightContent }
            }
        }
        .onChange(of: presentingReview || overrideFeedback != nil) { reviewing in
            recordingUsesSplitView = reviewing ? isInSplitView : nil
        }
        .sheet(item: $dose1Review) { review in
            Dose1ReviewSheet(review: review, coordinator: coordinator, onCommitted: handleOverrideActionResult)
                .nightModePresentation()
        }
        // Session-bound extra dose sheet (N5)
        .onChange(of: showExtraDoseWarning) { requested in
            if requested {
                showExtraDoseWarning = false
                extraDoseConfirmation = coordinator.prepareExtraDoseConfirmation(surface: .tonightButton)
            }
        }
        .sheet(item: $dose2Confirmation, onDismiss: {
            if let pending = deferredBedtimeReview {
                deferredBedtimeReview = nil
                if coordinator.isBedtimeReviewActive(pending) {
                    bedtimeReview = pending
                }
            }
        }) { confirmation in
            Dose2RecordConfirmationSheet(
                confirmation: confirmation,
                coordinator: coordinator,
                onCommitted: handleOverrideActionResult,
                onSwitchToOutsideWindow: { selectedDate, wake in
                    if let review = coordinator.transitionToOutsideWindowReview(from: confirmation, occurrence: selectedDate, wakeMethod: wake) {
                        deferredBedtimeReview = review
                    } else {
                        handleOverrideActionResult(.blocked(reason: "The session changed. Reopen Record Dose 2 to review it."))
                    }
                }
            )
            .nightModePresentation()
        }
        .sheet(item: $bedtimeReview) { review in
            BedtimeDose2Sheet(review: review, coordinator: coordinator, onCommitted: handleOverrideActionResult)
                .nightModePresentation()
        }
        .sheet(item: $extraDoseConfirmation) { confirmation in
            ExtraDoseRecordSheet(
                confirmation: confirmation,
                coordinator: coordinator,
                onResult: handleOverrideActionResult
            )
            .nightModePresentation()
        }
    }

    private var presentingReview: Bool {
        dose1Review != nil || dose2Confirmation != nil || deferredBedtimeReview != nil ||
            bedtimeReview != nil || extraDoseConfirmation != nil || showEditTonightDoses
    }

    private var visibleReceiptID: UUID? {
        scenePhase == .active && !presentingReview ? receiptID : nil
    }

    @ViewBuilder private var recordingReceipt: some View {
        if let feedback = overrideFeedback {
            DoseActionFeedbackBanner(feedback: feedback)
                .accessibilityIdentifier("tonight-record-feedback")
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
                .task(id: visibleReceiptID) {
                    guard let id = visibleReceiptID else { return }
                    // Let sheet dismissal finish before announcing or timing the receipt.
                    do {
                        try await Task.sleep(nanoseconds: 400_000_000)
                        guard id == visibleReceiptID else { return }
                        if UIAccessibility.isVoiceOverRunning {
                            UIAccessibility.post(notification: .announcement, argument: feedback.title + ". " + feedback.message)
                        }
                        let longer = UIAccessibility.isVoiceOverRunning || feedback.kind != .success
                        try await Task.sleep(nanoseconds: longer ? 10_000_000_000 : 4_000_000_000)
                        guard !Task.isCancelled, id == visibleReceiptID else { return }
                        overrideFeedback = nil
                    } catch {
                        // Inactive, obscured or replaced. A new visible receipt gets its own timer.
                    }
                }
        }
    }

    @ViewBuilder private var completionCleanupBanner: some View {
        if let cleanupNotice = coordinator.completionCleanupNotice {
            DoseCompletionCleanupBanner(notice: cleanupNotice) {
                Task {
                    let result = await coordinator.retryCompletionReminderCleanup()
                    if case .success = result {
                        handleOverrideActionResult(result)
                    }
                }
            }
        }
    }

    @ViewBuilder private var tonightContent: some View {
        VStack(spacing: 0) {
            switch nightlyBarrier {
            case .readFailure:
                readFailureContent
            case .historyReviewRequired:
                historyBarrierContent
            case .verifiedClosedNight, .morningCheckInDue:
                if let closedNight {
                    closedNightContent(closedNight)
                } else {
                    historyBarrierContent
                }
            case .none:
                verifiedTonightContent
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { recordingReceipt }
        .scrollIndicators(.hidden)
        .background(themeManager.currentTheme.backgroundColor.ignoresSafeArea())
        .toolbarBackground(themeManager.currentTheme.backgroundColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(themeManager.currentTheme.resolvedColorScheme, for: .navigationBar)
        .navigationTitle("Tonight")
        .navigationBarTitleDisplayMode(isInSplitView ? .automatic : .inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar { PageToolbar { EmptyView() } }
        .modifier(TonightContentBounce())
        .sheet(isPresented: $showMorningCheckIn) {
            Group {
                if let existing = morningCheckIn {
                    MorningCheckInView(
                        sessionId: existing.sessionId,
                        sessionDate: existing.sessionDate,
                        existingCheckIn: existing,
                        onComplete: {
                            appLogger.info("Morning check-in updated")
                            reloadMorningCheckIn()
                        }
                    )
                } else {
                    MorningCheckInView(
                        sessionId: sessionRepo.currentSessionIdString(),
                        sessionDate: sessionRepo.currentSessionDateString(),
                        onComplete: {
                            appLogger.info("Morning check-in complete")
                            reloadMorningCheckIn()
                        }
                    )
                }
            }
            .nightModePresentation()
        }
        .sheet(item: $closedNightEditor, onDismiss: refreshTonightContext) { review in
            MorningCheckInView(closedNight: review, repository: sessionRepo, onComplete: refreshTonightContext)
                .nightModePresentation()
        }
        .sheet(isPresented: $showingNightReview) {
            if let closedNight {
                NightReviewView(sessionKey: closedNight.sessionDate).nightModePresentation()
            }
        }
        .sheet(isPresented: $showMedications) { MedicationPickerView().nightModePresentation() }
        .sheet(isPresented: $showPreSleepLog, onDismiss: {
            upcomingLogDate = nil
            preSleepEditingLog = nil
            reloadPreSleepLog()
        }) {
            PreSleepLogView(
                existingLog: preSleepEditingLog,
                onComplete: { try savePreSleep($0, skipped: false) },
                onSkip: { try savePreSleep(PreSleepLogAnswers(), skipped: true) }
            )
            .nightModePresentation()
        }
        .onAppear { refreshTonightContext() }
        .onChange(of: sessionRepo.currentSessionKey) { _ in refreshTonightContext() }
        .onReceive(sessionRepo.sessionDidChange) { _ in refreshTonightContext() }
        .onChange(of: showMorningCheckIn) { newValue in
            if !newValue { reloadMorningCheckIn() }
        }
    }

    private var reloadTonight: some View {
        Button { sessionRepo.refreshForTimeChange() } label: {
            Text("Reload Tonight").foregroundStyle(.black)
        }
        .modifier(DoseReviewPrimaryAction())
        .controlSize(.large)
        .accessibilityIdentifier("tonight-retry-evidence")
    }

    private var readFailureContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                completionCleanupBanner
                Label("Can’t verify tonight’s record", systemImage: "exclamationmark.triangle")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Your medication records couldn’t be read. Unlock your phone and retry before relying on the dose status or reminders.")
                reloadTonight
            }
            .padding()
        }
    }

    private var historyBarrierContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TonightDateLabel()
                    .accessibilityIdentifier("tonight-session-date")
                completionCleanupBanner
                Label("Review tonight in History", systemImage: "exclamationmark.triangle")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("History already has medication information for tonight. Review that night before starting another record.")
                reloadTonight
            }
            .padding()
            otherRecordButtons
            Spacer().frame(height: 12)
        }
    }

    private func closedNightContent(_ review: ClosedNightReview) -> some View {
        let night = AppFormatters.sessionDate.date(from: review.sessionDate)
            .map(AppFormatters.weekdayMedium.string(from:)) ?? review.sessionDate
        let next = sessionRepo.preSleepDisplaySessionKey(for: Date())
        return ScrollView {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Night of \(night)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("tonight-session-date")
                    completionCleanupBanner
                    if let checkIn = review.checkIn {
                        MorningCheckInCompactCard(checkIn: checkIn) { openClosedMorning(review) }
                            .accessibilityIdentifier("tonight-verified-closed-night")
                    } else {
                        Button { openClosedMorning(review) } label: {
                            Label("Finish morning check-in", systemImage: "sunrise.fill")
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 14))
                        .accessibilityIdentifier("tonight-finish-morning")
                    }
                    Text("This night is saved. The next night starts at 6 PM.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    DoseTimingCard(sessionKey: review.sessionDate, reviewedEvents: review.events)
                        .accessibilityIdentifier("tonight-saved-dose-times")
                    Button { showingNightReview = true } label: {
                        Label("Review this night", systemImage: "calendar")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 14))
                    .accessibilityIdentifier("tonight-review-closed")
                }
                .padding(.horizontal)
                .padding(.top, 8)

                if next > review.sessionDate {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Upcoming night")
                            .font(.headline)
                            .padding(.horizontal)
                            .accessibilityAddTraits(.isHeader)
                        planningCards(upcoming: next)
                    }
                }
                BottleSupplyCard()
                if horizontalSizeClass == .regular {
                    HStack(alignment: .top, spacing: 16) {
                        otherRecordButtons
                            .frame(maxWidth: .infinity)
                        WeeklyInsightsCard(sessionRepo: sessionRepo)
                            .padding(.horizontal)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    WeeklyInsightsCard(sessionRepo: sessionRepo)
                        .padding(.horizontal)
                    otherRecordButtons
                }

                Spacer().frame(height: 12)
            }
        }
    }

    @ViewBuilder private var verifiedTonightContent: some View {
        let homeState = resolvedHomeState

        ScrollView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    TonightDateLabel()
                        .accessibilityIdentifier("tonight-session-date")

                    // A failed restore cleanup remains actionable even after a completed dose.
                    AlarmIndicatorView(dose1Time: sessionRepo.dose1Time)
                        .padding(.top, 4)

                    completionCleanupBanner
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 8)

                if let message = sessionRepo.awaitingRolloverMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundColor(.orange)
                        Text(message)
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.orange)
                        Spacer()
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.1))
                    .cornerRadius(10)
                    .padding(.horizontal)
                }

            if let priorReview = homeState.priorSessionReview {
                IncompleteSessionBanner(
                    sessionDate: priorReview.sessionDate,
                    isBlocking: priorReview.isBlocking,
                    onComplete: {
                        showIncompleteCheckIn = true
                    },
                    onDismiss: {
                        Self.dismissIncompleteSession(priorReview.sessionDate)
                        incompleteSessionDate = nil
                    }
                )
                .padding(.horizontal)
                .padding(.top, 4)
            }

            if homeState.showsDoseStatusCard {
                Spacer().frame(height: 12)

                // Combined Status + Timer Card (compact)
                CompactStatusCard(core: core)
            }

            Spacer().frame(height: 12)

            if homeState.showsPreSleepCard && !sessionRepo.checkInCompleted {
                planningCards(upcoming: nil)
                Spacer().frame(height: 12)
            }

            if !homeState.isBlockedByPriorSession, horizontalSizeClass != .regular {
                if homeState.showsDosePrimaryAction {
                    CompactDoseButton(
                        core: core,
                        eventLogger: eventLogger,
                        undoState: undoState,
                        sessionRepo: sessionRepo,
                        showExtraDoseWarning: $showExtraDoseWarning,
                        showMorningCheckIn: $showMorningCheckIn,
                        dose1Review: $dose1Review,
                        dose2Confirmation: $dose2Confirmation,
                        bedtimeReview: $bedtimeReview,
                        coordinator: coordinator
                    )
                }

            }

            if sessionRepo.dose1Time != nil || sessionRepo.isDose1TimeUnknown || sessionRepo.dose2Time != nil || sessionRepo.isDose2TimeUnknown || sessionRepo.dose2Skipped {
                Button {
                    showEditTonightDoses = true
                } label: {
                    Label("Edit tonight's doses", systemImage: "pencil.and.list.clipboard")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(themeManager.currentTheme.reviewControlColor)
                .padding(.horizontal)
                .padding(.top, 8)
                .accessibilityIdentifier("tonight-edit-doses")
            }

            BottleSupplyCard().padding(.top, 12)

            if let night = sessionRepo.activeSessionDate, sessionRepo.dose2Time != nil {
                NightOutcomeButton(sessionDate: night).padding(.horizontal)
            }

            // Morning Check-In Card (view/edit completed check-in)
            if let checkIn = morningCheckIn {
                MorningCheckInCompactCard(checkIn: checkIn) {
                    showMorningCheckIn = true
                }
                .padding(.horizontal)

                Spacer().frame(height: 12)
            }

            // Wide layout: dose controls left, events right
            // Compact layout: stacked vertically (default)
            if !homeState.isBlockedByPriorSession, horizontalSizeClass == .regular {
                HStack(alignment: .top, spacing: 16) {
                    // LEFT: Dose controls + status
                    VStack(spacing: 12) {
                        if homeState.showsDosePrimaryAction {
                            CompactDoseButton(
                                core: core,
                                eventLogger: eventLogger,
                                undoState: undoState,
                                sessionRepo: sessionRepo,
                                showExtraDoseWarning: $showExtraDoseWarning,
                                showMorningCheckIn: $showMorningCheckIn,
                                dose1Review: $dose1Review,
                                dose2Confirmation: $dose2Confirmation,
                                bedtimeReview: $bedtimeReview,
                                coordinator: coordinator
                            )
                        }

                        if homeState.showsWakeAction {
                            WakeUpButton(
                                eventLogger: eventLogger,
                                showMorningCheckIn: $showMorningCheckIn
                            )
                        }

                        if homeState.showsLiveDoseIntervals {
                            LiveDoseIntervalsCard(sessionRepo: sessionRepo)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    // RIGHT: Event log + session summary
                    VStack(spacing: 12) {
                        if homeState.showsQuickLog {
                            QuickEventPanel(eventLogger: eventLogger)
                        }

                        if homeState.showsSessionSummary {
                            CompactSessionSummary(core: core, eventLogger: eventLogger, sessionRepo: sessionRepo,
                                                  maxSnoozes: coordinator.alarmService.maxSnoozesAllowed)
                        }

                        if homeState.showsWeeklyInsights {
                            WeeklyInsightsCard(sessionRepo: sessionRepo)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal)
            } else if !homeState.isBlockedByPriorSession {
                if homeState.showsQuickLog {
                    Spacer().frame(height: 12)

                    QuickEventPanel(eventLogger: eventLogger)
                        .padding(.horizontal)
                }

                if homeState.showsWakeAction {
                    Spacer().frame(height: 12)

                    WakeUpButton(
                        eventLogger: eventLogger,
                        showMorningCheckIn: $showMorningCheckIn
                    )
                    .padding(.horizontal)
                }

                if homeState.showsSessionSummary {
                    Spacer().frame(height: 12)

                    CompactSessionSummary(core: core, eventLogger: eventLogger, sessionRepo: sessionRepo,
                                          maxSnoozes: coordinator.alarmService.maxSnoozesAllowed)
                        .padding(.horizontal)
                }

                if homeState.showsWeeklyInsights {
                    Spacer().frame(height: 12)

                    WeeklyInsightsCard(sessionRepo: sessionRepo)
                        .padding(.horizontal)
                }

                if homeState.showsLiveDoseIntervals {
                    Spacer().frame(height: 12)

                    LiveDoseIntervalsCard(sessionRepo: sessionRepo)
                        .padding(.horizontal)
                }
            } // end compact layout

            // General records are not nightly dose actions. They follow the
            // nightly actions and quick log so the dose action stays near the
            // top of the screen (DOSETAP-90).
            Spacer().frame(height: 12)
            otherRecordButtons

            // ContentView already reserves the tab bar's safe-area space.
            // Keep a small content inset, not a second tab-bar-sized spacer.
            Spacer().frame(height: 12)
            }
        }
        .sheet(isPresented: $showEditTonightDoses) {
            NightDosesEditorSheet(
                sessionDate: sessionRepo.activeSessionDate ?? sessionRepo.currentSessionKey,
                surface: "tonight_editor",
                source: "tonight_user_review",
                onSaved: handleOverrideActionResult
            )
            .nightModePresentation()
        }
        // Incomplete session check-in sheet
        .sheet(isPresented: $showIncompleteCheckIn) {
            Group {
            if let sessionDate = incompleteSessionDate {
                let sessionId = sessionRepo.fetchSessionId(forSessionDate: sessionDate) ?? sessionDate
                MorningCheckInView(
                    sessionId: sessionId,
                    sessionDate: sessionDate,
                    // This banner can surface a much older record. Use the same blank
                    // draft as History, independent of the currently saved week.
                    loadRememberedSettings: false,
                    onComplete: {
                        appLogger.info("Incomplete session check-in complete for: \(sessionDate, privacy: .private)")
                        incompleteSessionDate = nil
                    }
                )
            }
            }
            .nightModePresentation()
        }
    }

    private func openClosedMorning(_ review: ClosedNightReview) {
        guard let current = sessionRepo.closedNightReview(), review.matches(current) else {
            sessionRepo.reload()
            return
        }
        closedNightEditor = current
    }

    @ViewBuilder
    private func planningCards(upcoming: String?) -> some View {
        TonightWakeLabel(
            wake: sleepPlanStore.wakeByDate(for: upcoming ?? sessionRepo.preSleepDisplaySessionKey(for: Date())),
            scheduleLoadFailed: sleepPlanStore.scheduleLoadFailed
        )
        .padding(.horizontal)
        .padding(.bottom, 8)
        PreSleepCard(state: PreSleepCardState(log: preSleepLog)) { action in
            if case .edit(let id) = action, preSleepLog?.id == id {
                preSleepEditingLog = preSleepLog
            } else {
                preSleepEditingLog = nil
            }
            upcomingLogDate = upcoming
            showPreSleepLog = true
        }
        .padding(.horizontal)
    }

    private func savePreSleep(_ answers: PreSleepLogAnswers, skipped: Bool) throws {
        let log = try sessionRepo.savePreSleepLog(
            answers: answers,
            completionState: skipped ? "skipped" : "complete",
            existingLog: preSleepEditingLog,
            upcomingNight: upcomingLogDate
        )
        // Planning ahead must never add a lights-out event to the previous night.
        if upcomingLogDate == nil && preSleepLog == nil {
            sessionRepo.insertSleepEvent(
                id: UUID().uuidString, eventType: "lightsOut", timestamp: Date(), colorHex: "#6366F1",
                notes: skipped ? "Pre-sleep check skipped" : "Pre-sleep check completed"
            )
        }
        preSleepLog = log
        preSleepEditingLog = log
    }

    private func handleOverrideActionResult(_ result: DoseActionCoordinator.ActionResult) {
        let presentation = DoseActionResultPresentation(result: result)
        let handledByPersistentCleanup: Bool
        if case .attentionRequired = result, coordinator.completionCleanupNotice != nil {
            handledByPersistentCleanup = true
        } else {
            handledByPersistentCleanup = false
        }
        if let feedback = presentation.feedback, !handledByPersistentCleanup {
            overrideFeedback = feedback
            receiptID = UUID()
        }
        if case .blocked(let reason) = result {
            appLogger.warning("Dose override blocked: \(reason, privacy: .private)")
        } else if case .retryRequired(let message) = result {
            appLogger.error("Dose override retry required: \(message, privacy: .private)")
        } else if case .attentionRequired(let message) = result {
            appLogger.warning("Dose override attention required: \(message, privacy: .private)")
        }
    }

    private var otherRecordButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Other records")
                .font(.caption.bold())
                .foregroundColor(.secondary)
                .accessibilityAddTraits(.isHeader)

            Button { showMedications = true } label: {
                Label("Log Medication", systemImage: "pills.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("tonight-log-medication")

            if nightlyBarrier == .none,
               sessionRepo.activeSessionId != nil,
               (sessionRepo.dose2Time != nil || sessionRepo.isDose2TimeUnknown),
               !sessionRepo.checkInCompleted {
                Button(role: .destructive) {
                    extraDoseConfirmation = coordinator.prepareExtraDoseConfirmation(surface: .tonightButton)
                } label: {
                    Label("Record extra dose already taken", systemImage: "exclamationmark.octagon")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("tonight-record-extra-dose")
            }

            TonightDaytimeCheckInCard()
        }
        .padding(.horizontal)
    }

    private var resolvedHomeState: HomePresentationState {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--uitesting-layout") {
            return HomePresentationState(primary: .tonightReady, priorSessionReview: .init(sessionDate: "2020-01-14", isBlocking: false))
        }
        #endif
        return HomeStateResolver.resolve(
            doseStatus: core.currentStatus,
            currentSessionDate: sessionRepo.currentSessionDateString(),
            activeSessionDate: sessionRepo.activeSessionDate,
            incompleteSessionDate: incompleteSessionDate,
            awaitingRolloverMessage: sessionRepo.awaitingRolloverMessage,
            checkInCompleted: sessionRepo.checkInCompleted,
            hasMorningCheckIn: morningCheckIn != nil
        )
    }

    private func reloadPreSleepLog() {
        let key = sessionRepo.preSleepLogSessionKey(for: Date())
        preSleepLog = sessionRepo.fetchMostRecentPreSleepLog(sessionId: key)

        // Fallback: if the primary key is a UUID (post-dose-1) and linking hasn't
        // updated the pre-sleep log yet, try the date-string key.
        if preSleepLog == nil {
            let displayKey = sessionRepo.preSleepDisplaySessionKey(for: Date())
            if displayKey != key {
                preSleepLog = sessionRepo.fetchMostRecentPreSleepLog(sessionId: displayKey)
            }
        }
        // Last-resort fallback: try the raw date string (pre-session key)
        if preSleepLog == nil {
            let dateKey = preSleepSessionKey(for: Date(), timeZone: .current)
            if dateKey != key {
                preSleepLog = sessionRepo.fetchMostRecentPreSleepLog(sessionId: dateKey)
            }
        }

        if preSleepLog == nil {
            preSleepEditingLog = nil
        }
    }

    private func refreshTonightContext() {
        closedNight = sessionRepo.closedNightReview()
        guard !sessionRepo.lastStorageReadFailed else { return }
        if let candidate = sessionRepo.mostRecentIncompleteSession(),
           !Self.isDismissed(candidate) {
            incompleteSessionDate = candidate
        } else {
            incompleteSessionDate = nil
        }
        sleepPlanStore.clearObsoleteOverrides(currentSessionKey: sessionRepo.preSleepDisplaySessionKey(for: Date()))
        reloadPreSleepLog()
        reloadMorningCheckIn()
    }

    private func reloadMorningCheckIn() {
        let key = sessionRepo.activeSessionDate ?? sessionRepo.currentSessionKey
        morningCheckIn = sessionRepo.fetchMorningCheckIn(for: key)
    }

    // MARK: - Persistent Banner Dismissal

    /// Persist that a user dismissed the incomplete-session banner for this date.
    static func dismissIncompleteSession(_ sessionDate: String) {
        let preferences = DiaryPreferences.store()
        var dismissed = preferences.dismissedSessions
        if !dismissed.contains(sessionDate) {
            dismissed.append(sessionDate)
            // Keep only the 30 most recent dismissals to avoid unbounded growth
            if dismissed.count > 30 { dismissed = Array(dismissed.suffix(30)) }
            preferences.saveDismissedSessions(dismissed)
        }
    }

    /// Check if a session date has been permanently dismissed.
    static func isDismissed(_ sessionDate: String) -> Bool {
        DiaryPreferences.store().dismissedSessions.contains(sessionDate)
    }
}

private struct TonightContentBounce: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.scrollBounceBehavior(.basedOnSize)
        } else {
            content
        }
    }
}

// MARK: - Quick Theme Switch Button
struct QuickThemeSwitchButton: View {
    @EnvironmentObject var themeManager: ThemeManager
    var compact = false

    private var nextTheme: AppTheme {
        switch themeManager.currentTheme {
        case .light:
            return .dark
        case .dark:
            return .night
        case .night:
            return .light
        }
    }

    var body: some View {
        Menu {
            if themeManager.canResumeAutomaticNight {
                Button {
                    themeManager.resumeAutomaticNight()
                } label: {
                    Label("Resume Automatic Night Mode", systemImage: "bed.double.fill")
                }
                Divider()
            } else if themeManager.isAutomaticNightActive {
                Button {
                    themeManager.temporarilyOverrideTheme(.light, duration: 15 * 60)
                } label: {
                    Label("Pause Night Mode (15 min)", systemImage: "sun.max")
                }
                Divider()
            }
            ForEach(AppTheme.allCases) { theme in
                Button {
                    themeManager.applyTheme(theme)
                } label: {
                    Label(theme.rawValue, systemImage: theme.icon)
                }
            }
        } label: {
            if compact {
                Image(systemName: themeManager.currentTheme.icon)
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: themeManager.currentTheme.icon)
                        .font(.caption.bold())
                    Text(themeManager.currentTheme.rawValue)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .background(
                    Capsule()
                        .fill(Color(.secondarySystemBackground))
                )
                .overlay(
                    Capsule()
                        .stroke(themeManager.currentTheme.accentColor.opacity(0.35), lineWidth: 1)
                )
            }
        } primaryAction: {
            themeManager.applyTheme(nextTheme)
            Haptics.light.play()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Theme quick switch")
        .accessibilityValue(themeManager.isAutomaticNightActive ? "Automatic Night Mode" : themeManager.currentTheme.rawValue)
        .accessibilityHint("Switches to \(nextTheme.rawValue)")
    }
}

// MARK: - Tonight Date Label
struct TonightDateLabel: View {
    @ObservedObject private var sessionRepo = SessionRepository.shared

    var body: some View {
        Text(tonightDateString)
            .font(.subheadline)
            .foregroundColor(.secondary)
    }

    private var tonightDateString: String {
        // Use the session key to determine the "Tonight" date
        // If the session key is 2025-12-26, we want to show Friday, Dec 26
        let key = sessionRepo.currentSessionKey

        if let date = AppFormatters.sessionDate.date(from: key) {
            return "Tonight – " + AppFormatters.weekdayMedium.string(from: date)
        }

        return "Tonight – " + AppFormatters.weekdayMedium.string(from: Date())
    }
}

// MARK: - Tonight Events Sheet (Popover replacement for better visibility)
struct TonightEventsSheet: View {
    let events: [LoggedEvent]
    let onDelete: (UUID) -> Void
    let onEditTime: ((UUID, Date) -> Void)?
    let onEditNotes: ((UUID, String?) -> Void)?
    let onAddEvent: ((String, Color, Date) -> Bool)?
    let storedEventLookup: ((UUID) -> StoredSleepEvent?)?
    @Environment(\.dismiss) private var dismiss
    @State private var editingEvent: StoredSleepEvent?
    @State private var showAddEvent = false

    init(
        events: [LoggedEvent],
        onDelete: @escaping (UUID) -> Void,
        onEditTime: ((UUID, Date) -> Void)? = nil,
        onEditNotes: ((UUID, String?) -> Void)? = nil,
        onAddEvent: ((String, Color, Date) -> Bool)? = nil,
        storedEventLookup: ((UUID) -> StoredSleepEvent?)? = nil
    ) {
        self.events = events
        self.onDelete = onDelete
        self.onEditTime = onEditTime
        self.onEditNotes = onEditNotes
        self.onAddEvent = onAddEvent
        self.storedEventLookup = storedEventLookup
    }

    var body: some View {
        NavigationView {
            Group {
                if events.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "moon.zzz.fill")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary)
                        Text("No events logged tonight")
                            .font(.headline)
                            .foregroundColor(.secondary)
                        Text("Use the Quick Log buttons to track sleep events")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                } else {
                    List {
                        ForEach(events.sorted(by: { $0.time > $1.time })) { event in
                            let stored = storedEventLookup?(event.id)
                            let isFinalWake = EventType(stored?.eventType ?? event.name) == .wakeFinal
                            Button {
                                if let latest = storedEventLookup?(event.id) { editingEvent = latest }
                            } label: {
                                HStack(spacing: 12) {
                                    Circle()
                                        .fill(event.color)
                                        .frame(width: 12, height: 12)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(event.name)
                                            .font(.body)
                                        Text(event.time.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        if let notes = stored?.notes,
                                           !notes.isEmpty, notes != "manual" {
                                            Text(notes)
                                                .font(.caption2)
                                                .italic()
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(2)
                                        }
                                    }

                                    Spacer()

                                    if storedEventLookup != nil {
                                        Image(systemName: "pencil")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .tint(.primary)
                            .deleteDisabled(isFinalWake)
                            .accessibilityHint(isFinalWake ? "Open to review, edit or remove the final wake." : "")
                        }
                        .onDelete { indexSet in
                            let sorted = events.sorted(by: { $0.time > $1.time })
                            for index in indexSet {
                                onDelete(sorted[index].id)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Tonight's Events")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showAddEvent = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add event")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $editingEvent) { event in
                Group {
                    if EventType.editsFinalWake(event.eventType, replacing: nil) {
                        HistoryRecordsEditor(sessionDate: event.sessionDate, initialSleepID: event.id)
                    } else {
                        EditEventTimeView(
                            event: event,
                            sessionDate: event.sessionDate,
                            onSave: { newTime in
                                guard let id = UUID(uuidString: event.id) else { return }
                                onEditTime?(id, newTime)
                            },
                            onSaveNotes: onEditNotes.map { handler in
                                { notes in
                                    guard let id = UUID(uuidString: event.id) else { return }
                                    handler(id, notes)
                                }
                            }
                        )
                    }
                }
                .nightModePresentation()
            }
            .sheet(isPresented: $showAddEvent) {
                ManualEventLogView { eventType, color, timestamp in
                    onAddEvent?(eventType, color, timestamp) ?? false
                }
                .nightModePresentation()
            }
        }
    }
}
