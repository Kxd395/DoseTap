import SwiftUI
import DoseCore
import os.log

// MARK: - Home Presentation State
struct HomePresentationState: Equatable {
    enum Primary: Equatable {
        case previousSessionNeedsReview
        case tonightReady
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
        case .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout:
            return true
        case .previousSessionNeedsReview, .tonightReady, .reviewOnly:
            return false
        }
    }

    var showsDosePrimaryAction: Bool {
        switch primary {
        case .tonightReady, .dose2Waiting, .dose2Ready, .dose2NeedsResolution:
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
        case .tonightReady, .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout:
            return true
        }
    }

    var showsQuickLog: Bool {
        switch primary {
        case .previousSessionNeedsReview, .reviewOnly:
            return false
        case .tonightReady, .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout:
            return true
        }
    }

    var showsSessionSummary: Bool {
        switch primary {
        case .previousSessionNeedsReview, .tonightReady:
            return false
        case .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout, .reviewOnly:
            return true
        }
    }

    var showsWeeklyInsights: Bool {
        !isBlockedByPriorSession
    }

    var showsLiveDoseIntervals: Bool {
        switch primary {
        case .dose2Waiting, .dose2Ready, .dose2NeedsResolution, .morningCloseout, .reviewOnly:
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

// MARK: - Legacy Tonight View
struct LegacyTonightView: View {
    @ObservedObject var core: DoseTapCore
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject var undoState: UndoStateManager
    @ObservedObject var coordinator: DoseActionCoordinator
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isInSplitView) private var isInSplitView
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @ObservedObject private var sleepPlanStore = SleepPlanStore.shared
    @State private var showEarlyDoseAlert = false
    @State private var showOverrideConfirmation = false
    @State private var earlyDoseMinutesRemaining: Int = 0
    @State private var showMorningCheckIn = false
    @State private var showPreSleepLog = false
    @State private var showMedications = false
    @State private var showExtraDoseWarning = false  // For second dose 2 attempt
    @State private var extraDoseConfirmation: DoseActionCoordinator.ExtraDoseConfirmation?
    @State private var showEditTonightDoses = false
    @State private var overrideFeedback: DoseActionFeedback?
    @State private var pendingWorkWakeWarning: WorkWakeWarning?
    @State private var clearOverrideFeedbackTask: Task<Void, Never>?
    @State private var incompleteSessionDate: String? = nil
    @State private var showIncompleteCheckIn = false
    @State private var preSleepLog: StoredPreSleepLog? = nil
    @State private var preSleepEditingLog: StoredPreSleepLog? = nil
    @State private var morningCheckIn: StoredMorningCheckIn? = nil

    var body: some View {
        if isInSplitView {
            tonightContent
        } else {
            NavigationStack {
                tonightContent
            }
        }
    }

    @ViewBuilder private var tonightContent: some View {
        let homeState = resolvedHomeState

        ScrollView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    TonightDateLabel()
                        .accessibilityIdentifier("tonight-session-date")

                    // Show scheduled wake alarm when dose 1 taken
                    if sessionRepo.dose2Time == nil && !sessionRepo.dose2Skipped {
                        AlarmIndicatorView(dose1Time: sessionRepo.dose1Time)
                            .padding(.top, 4)
                    }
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
                HStack {
                    Label("Wake by", systemImage: "bed.double.fill")
                    Spacer()
                    if let wake = sleepPlanStore.wakeByDate(for: sessionRepo.preSleepDisplaySessionKey(for: Date())) {
                        Text(wake, style: .time).accessibilityIdentifier("tonightWakeTime")
                    } else {
                        Text(sleepPlanStore.scheduleLoadFailed ? "Schedule unavailable" : "No required wake time").accessibilityIdentifier("tonightWakeTime")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            // Pre-Sleep Log Card — always visible during a session so users can
            // log, view, or edit pre-sleep info at any time (before or after Dose 1).
            // Only hidden once the session has fully ended (wake/morning check-in).
            if homeState.showsPreSleepCard && !sessionRepo.checkInCompleted {
                PreSleepCard(
                    state: PreSleepCardState(log: preSleepLog),
                    onAction: { action in
                        switch action {
                        case .start:
                            preSleepEditingLog = nil
                            showPreSleepLog = true
                        case .edit(let id):
                            if preSleepLog?.id == id {
                                preSleepEditingLog = preSleepLog
                            } else {
                                preSleepEditingLog = nil
                            }
                            showPreSleepLog = true
                        }
                    }
                )
                .padding(.horizontal)

                Spacer().frame(height: 12)
            }

            if !homeState.isBlockedByPriorSession, horizontalSizeClass != .regular {
                if homeState.showsDosePrimaryAction {
                    CompactDoseButton(
                        core: core,
                        eventLogger: eventLogger,
                        undoState: undoState,
                        sessionRepo: sessionRepo,
                        showEarlyDoseAlert: $showEarlyDoseAlert,
                        earlyDoseMinutes: $earlyDoseMinutesRemaining,
                        showExtraDoseWarning: $showExtraDoseWarning,
                        showMorningCheckIn: $showMorningCheckIn,
                        coordinator: coordinator
                    )
                }

            }

            if let overrideFeedback {
                DoseActionFeedbackBanner(feedback: overrideFeedback)
                    .padding(.horizontal)
                    .padding(.top, 8)
            }

            if sessionRepo.dose1Time != nil || sessionRepo.dose2Time != nil || sessionRepo.dose2Skipped {
                Button {
                    showEditTonightDoses = true
                } label: {
                    Label("Edit tonight's doses", systemImage: "pencil.and.list.clipboard")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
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
                                showEarlyDoseAlert: $showEarlyDoseAlert,
                                earlyDoseMinutes: $earlyDoseMinutesRemaining,
                                showExtraDoseWarning: $showExtraDoseWarning,
                                showMorningCheckIn: $showMorningCheckIn,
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
                            CompactSessionSummary(core: core, eventLogger: eventLogger)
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

                    CompactSessionSummary(core: core, eventLogger: eventLogger)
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
                // Edit existing check-in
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
                // New check-in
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
        .sheet(isPresented: $showMedications) { MedicationPickerView().nightModePresentation() }
        .sheet(isPresented: $showPreSleepLog) {
                PreSleepLogView(
                    existingLog: preSleepEditingLog,
                    onComplete: { answers in
                        let log = try sessionRepo.savePreSleepLog(
                            answers: answers,
                            completionState: "complete",
                            existingLog: preSleepEditingLog
                        )
                        if preSleepLog == nil {
                            sessionRepo.insertSleepEvent(
                                id: UUID().uuidString,
                                eventType: "lightsOut",
                                timestamp: Date(),
                                colorHex: "#6366F1", // Indigo for sleep cycle events
                                notes: "Pre-sleep check completed"
                            )
                        }
                        preSleepLog = log
                        preSleepEditingLog = log
                    },
                    onSkip: {
                        let log = try sessionRepo.savePreSleepLog(
                            answers: PreSleepLogAnswers(),
                            completionState: "skipped",
                            existingLog: preSleepEditingLog
                        )
                        if preSleepLog == nil {
                            sessionRepo.insertSleepEvent(
                                id: UUID().uuidString,
                                eventType: "lightsOut",
                                timestamp: Date(),
                                colorHex: "#6366F1",
                                notes: "Pre-sleep check skipped"
                            )
                        }
                        preSleepLog = log
                        preSleepEditingLog = log
                    }
                )
                .nightModePresentation()
            }
        // Early dose alerts
        .alert("⚠️ Early Dose Warning", isPresented: $showEarlyDoseAlert) {
            Button("Cancel", role: .cancel) { }
            Button("I Understand the Risk", role: .destructive) {
                showOverrideConfirmation = true
            }
        } message: {
            Text("The planned 150-minute window hasn't opened yet.\n\n\(TimeIntervalMath.formatMinutes(earlyDoseMinutesRemaining)) remaining until the window opens.\n\nFollow your prescriber's instructions before taking an early dose.")
        }
        .sheet(isPresented: $showOverrideConfirmation) {
            EarlyDoseOverrideSheet(
                minutesRemaining: earlyDoseMinutesRemaining,
                dose1Time: core.dose1Time,
                onConfirm: { reason, notes, wakeMethod in
                    showOverrideConfirmation = false
                    Task {
                        let result = await coordinator.takeDose2(
                            override: .earlyConfirmed,
                            reason: reason,
                            reasonNotes: notes, wakeMethod: wakeMethod
                        )
                        handleOverrideActionResult(result)
                    }
                },
                onCancel: { showOverrideConfirmation = false }
            )
            .nightModePresentation()
        }
        // Session-bound extra dose sheet (N5)
        .onChange(of: showExtraDoseWarning) { requested in
            if requested {
                showExtraDoseWarning = false
                extraDoseConfirmation = coordinator.prepareExtraDoseConfirmation(surface: .tonightButton)
            }
        }
        .sheet(item: $extraDoseConfirmation) { confirmation in
            ExtraDoseRecordSheet(
                confirmation: confirmation,
                coordinator: coordinator,
                onResult: handleOverrideActionResult
            )
            .nightModePresentation()
        }
        .sheet(isPresented: $showEditTonightDoses) {
            NightDosesEditorSheet(
                sessionDate: sessionRepo.activeSessionDate ?? sessionRepo.currentSessionKey,
                surface: "tonight_editor",
                source: "tonight_user_review",
                onSaved: { message in
                    let isAttention = message.localizedCaseInsensitiveContains("cannot be scheduled")
                        || message.localizedCaseInsensitiveContains("could not")
                        || message.localizedCaseInsensitiveContains("check")
                    handleOverrideActionResult(isAttention ? .attentionRequired(message: message) : .success(message: message))
                }
            )
            .nightModePresentation()
        }
        .sheet(item: $pendingWorkWakeWarning) { warning in
            WorkWakeWarningSheet(
                warning: warning,
                repository: sessionRepo,
                coordinator: coordinator,
                onResult: handleOverrideActionResult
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
                    onComplete: {
                        appLogger.info("Incomplete session check-in complete for: \(sessionDate, privacy: .private)")
                        incompleteSessionDate = nil
                    }
                )
            }
            }
            .nightModePresentation()
        }
        .onAppear {
            // Check for incomplete sessions on view appear (skip permanently dismissed ones)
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
        .onChange(of: sessionRepo.currentSessionKey) { _ in
            sleepPlanStore.clearObsoleteOverrides(currentSessionKey: sessionRepo.preSleepDisplaySessionKey(for: Date()))
            reloadPreSleepLog()
            reloadMorningCheckIn()
        }
        .onReceive(sessionRepo.sessionDidChange) { _ in
            reloadPreSleepLog()
            reloadMorningCheckIn()
            if let candidate = sessionRepo.mostRecentIncompleteSession(), !Self.isDismissed(candidate) {
                incompleteSessionDate = candidate
            } else { incompleteSessionDate = nil }
        }
        .onChange(of: showMorningCheckIn) { newValue in
            if !newValue {
                reloadMorningCheckIn()
            }
        }
        .onChange(of: showPreSleepLog) { newValue in
            if !newValue {
                preSleepEditingLog = nil
                reloadPreSleepLog()
            }
        }
    }

    private func handleOverrideActionResult(_ result: DoseActionCoordinator.ActionResult) {
        let presentation = DoseActionResultPresentation(result: result)
        if let feedback = presentation.feedback {
            overrideFeedback = feedback
            clearOverrideFeedbackTask?.cancel()
            clearOverrideFeedbackTask = Task {
                let delay: UInt64 = feedback.kind == .success ? 4_000_000_000 : 8_000_000_000
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if overrideFeedback == feedback {
                        overrideFeedback = nil
                    }
                }
            }
        }
        if case .workWake(let warning) = presentation.confirmation {
            pendingWorkWakeWarning = warning
        } else if case .earlyDose(let minutes) = presentation.confirmation {
            earlyDoseMinutesRemaining = minutes
            showEarlyDoseAlert = true
        }
        if case .blocked(let reason) = result {
            appLogger.warning("Dose override blocked: \(reason, privacy: .public)")
        } else if case .retryRequired(let message) = result {
            appLogger.error("Dose override retry required: \(message, privacy: .public)")
        } else if case .attentionRequired(let message) = result {
            appLogger.warning("Dose override attention required: \(message, privacy: .public)")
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

            if sessionRepo.dose2Time != nil && !sessionRepo.checkInCompleted {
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

    private func reloadMorningCheckIn() {
        let key = sessionRepo.activeSessionDate ?? sessionRepo.currentSessionKey
        morningCheckIn = sessionRepo.fetchMorningCheckIn(for: key)
    }

    // MARK: - Persistent Banner Dismissal

    private static let dismissedSessionsKey = "dismissedIncompleteSessions"

    /// Persist that a user dismissed the incomplete-session banner for this date.
    static func dismissIncompleteSession(_ sessionDate: String) {
        var dismissed = UserDefaults.standard.stringArray(forKey: dismissedSessionsKey) ?? []
        if !dismissed.contains(sessionDate) {
            dismissed.append(sessionDate)
            // Keep only the 30 most recent dismissals to avoid unbounded growth
            if dismissed.count > 30 { dismissed = Array(dismissed.suffix(30)) }
            UserDefaults.standard.set(dismissed, forKey: dismissedSessionsKey)
        }
    }

    /// Check if a session date has been permanently dismissed.
    static func isDismissed(_ sessionDate: String) -> Bool {
        let dismissed = UserDefaults.standard.stringArray(forKey: dismissedSessionsKey) ?? []
        return dismissed.contains(sessionDate)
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
                            Button {
                                if let lookup = storedEventLookup,
                                   let stored = lookup(event.id) {
                                    editingEvent = stored
                                }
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
                                        if let stored = storedEventLookup?(event.id),
                                           let notes = stored.notes,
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
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $editingEvent) { event in
                EditEventTimeView(
                    event: event,
                    sessionDate: SessionRepository.shared.currentSessionKey,
                    onSave: { newTime in
                        onEditTime?(UUID(uuidString: event.id) ?? UUID(), newTime)
                    },
                    onSaveNotes: onEditNotes.map { handler in
                        { notes in
                            handler(UUID(uuidString: event.id) ?? UUID(), notes)
                        }
                    }
                )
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
