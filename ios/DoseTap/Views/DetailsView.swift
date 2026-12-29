import SwiftUI
import DoseCore
import HealthKit
import os.log

// MARK: - Timeline Mode
enum TimelineMode: String, CaseIterable, Identifiable {
    case live = "Live"
    case review = "Review"

    var id: String { rawValue }
}

func defaultTimelineMode(
    status: DoseStatus,
    reviewSessionAvailable: Bool,
    currentHour: Int
) -> TimelineMode {
    if status == .completed || status == .finalizing {
        return .review
    }
    if (7...15).contains(currentHour), reviewSessionAvailable, status == .noDose1 {
        return .review
    }
    return .live
}

// MARK: - Alarm Ringing View
struct AlarmRingingView: View {
    @EnvironmentObject private var themeManager: ThemeManager
    @ObservedObject private var alarmService = AlarmService.shared
    let coordinator: DoseActionCoordinator
    @State private var isSnoozing = false
    @State private var snoozeMessage: String?

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 24) {
                    reminder
                    actions
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
        }
        // The presentation applies the red filter once. A neutral foreground
        // keeps the text and the filled button distinct from the dark surface.
        .foregroundStyle(Color.primary)
        .background(themeManager.currentTheme.backgroundColor.ignoresSafeArea())
    }

    private var reminder: some View {
        VStack(spacing: 12) {
            Image(systemName: "alarm.fill")
                .font(.system(size: 48))
                .foregroundStyle(themeManager.currentTheme == .night ? Color.white : .red)
                .padding(18)
                .background(Color.red.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            Text("Dose 2 Reminder")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Stopping this alarm does not record Dose 2. Review your medication record in Tonight.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        VStack(spacing: 16) {
            Button {
                // ContentView starts review after dismissal. Only review can record a dose.
                URLRouter.shared.dose2ReviewPendingAfterAlarm = true
                alarmService.stopRinging(acknowledge: true)
            } label: {
                Label("Record Dose 2…", systemImage: "pills.fill")
                    .foregroundStyle(themeManager.currentTheme.backgroundColor)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.vertical, 8)
                    .background(Color.primary, in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("alarm-record-dose2")
            .accessibilityHint("Stops the alarm and opens the Dose 2 review. Nothing is recorded until you confirm.")

            Button {
                snooze()
            } label: {
                Group {
                    if isSnoozing {
                        ProgressView().tint(Color.primary)
                    } else {
                        Text(DoseControlCopy.snoozeLabel(minutes: alarmService.snoozeDurationMinutes))
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.vertical, 8)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary, lineWidth: 2))
                .contentShape(Rectangle())
            }
            .disabled(isSnoozing)
            .accessibilityIdentifier("alarm-snooze")

            if let snoozeMessage {
                Text(snoozeMessage)
                    .font(.callout.weight(.semibold))
                    .accessibilityIdentifier("alarm-snooze-message")
            }

            Button {
                alarmService.stopRinging(acknowledge: true)
            } label: {
                Text("Stop Alarm")
                    .underline()
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityHint("Stops the sound. Dose 2 stays unrecorded.")
        }
        .font(.headline)
        .buttonStyle(.plain)
    }
}

extension AlarmRingingView {
    /// Uses the same coordinator path as the notification Snooze action, so the
    /// snooze policy (count limit, near-close block) applies unchanged.
    private func snooze() {
        isSnoozing = true
        snoozeMessage = nil
        Task {
            let result = await coordinator.snooze(surface: .notificationAction)
            isSnoozing = false
            switch result {
            case .success:
                alarmService.stopRinging(acknowledge: false)
            case .blocked(let reason), .retryRequired(let reason), .attentionRequired(let reason):
                snoozeMessage = "Snooze unavailable: \(reason)"
            case .needsConfirm:
                snoozeMessage = "Snooze needs review. Open Tonight to continue."
            }
        }
    }
}

// MARK: - Details View (Second Tab)
struct DetailsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isInSplitView) private var isInSplitView
    @EnvironmentObject private var themeManager: ThemeManager
    @ObservedObject var core: DoseTapCore
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @ObservedObject var settings = UserSettingsManager.shared
    @EnvironmentObject var undoState: UndoStateManager
    @State private var selectedMode: TimelineMode = .live
    @State private var showLiveEventsSheet = false
    @State private var showPlanForTonight = false
    @State private var reviewSessions: [SessionSummary] = []
    @State private var selectedReviewSessionKey: String?
    @State private var reviewEvents: [StoredSleepEvent] = []
    @State private var reviewNightDate: Date = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
    @State private var reviewShareImage: UIImage?
    @State private var showReviewShareSheet = false
    @State private var isPreparingReviewShare = false
    @State private var reviewShareErrorMessage: String?
    @State private var reviewNow = Date()
    
    // Use customized QuickLog buttons from settings
    private var quickLogEventTypes: [(name: String, icon: String, color: Color)] {
        settings.quickLogButtons.map { ($0.name, $0.icon, $0.color) }
    }

    private var reviewSession: SessionSummary? {
        guard let selectedReviewSessionKey else {
            return reviewSessions.first
        }
        return reviewSessions.first(where: { $0.sessionDate == selectedReviewSessionKey }) ?? reviewSessions.first
    }

    private var selectedReviewIndex: Int? {
        guard let selectedReviewSessionKey else { return nil }
        return reviewSessions.firstIndex(where: { $0.sessionDate == selectedReviewSessionKey })
    }

    private var canGoToOlderReviewNight: Bool {
        guard let index = selectedReviewIndex else { return false }
        return index < (reviewSessions.count - 1)
    }

    private var canGoToNewerReviewNight: Bool {
        guard let index = selectedReviewIndex else { return false }
        return index > 0
    }
    
    var body: some View {
        if isInSplitView {
            timelineContent
        } else {
            NavigationStack {
                timelineContent
            }
        }
    }

    private var timelineContent: some View {
            ScrollView {
                if selectedMode == .review {
                    VStack(spacing: 20) {
                        Picker("Timeline Mode", selection: $selectedMode) {
                            ForEach(TimelineMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        reviewContent
                    }
                    .padding()
                    .padding(.bottom, 80)
                } else {
                    VStack(spacing: 20) {
                        Picker("Timeline Mode", selection: $selectedMode) {
                            ForEach(TimelineMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        liveContent
                    }
                    .padding()
                    .padding(.bottom, 80)
                }
            }
            .navigationTitle("Timeline")
            .background(themeManager.currentTheme.backgroundColor.ignoresSafeArea())
            .toolbarBackground(themeManager.currentTheme.backgroundColor, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(themeManager.currentTheme.resolvedColorScheme, for: .navigationBar)
            .navigationBarTitleDisplayMode(isInSplitView ? .automatic : .inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                PageToolbar { EmptyView() }
            }
            .onAppear {
                refreshReviewContext()
                selectedMode = defaultMode()
            }
            .onReceive(sessionRepo.sessionDidChange) { _ in
                refreshReviewContext()
                if selectedMode == .review, reviewSession == nil {
                    selectedMode = .live
                }
            }
            .sheet(isPresented: $showLiveEventsSheet) {
                TonightEventsSheet(
                    events: eventLogger.events,
                    onDelete: { id in
                        if let snapshot = eventLogger.deleteEventReturningSnapshot(id: id) {
                            undoState.register(.deleteEvent(snapshot: snapshot))
                        }
                    },
                    onEditTime: { id, newTime in
                        eventLogger.updateEventTime(id: id, newTime: newTime)
                    },
                    onEditNotes: { id, notes in
                        eventLogger.updateEventNotes(id: id, notes: notes)
                    },
                    onAddEvent: { eventType, color, timestamp in
                        eventLogger.logManualEvent(eventType: eventType, color: color, timestamp: timestamp)
                    },
                    storedEventLookup: { id in
                        eventLogger.storedEvent(for: id)
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .nightModePresentation()
            }
            .sheet(isPresented: $showReviewShareSheet) {
                Group {
                    if let reviewShareImage {
                        CapturePreviewSheet(
                            title: "Review Capture",
                            image: reviewShareImage
                        ) {
                            self.reviewShareImage = nil
                            self.showReviewShareSheet = false
                        }
                    }
                }
                .nightModePresentation()
            }
            .alert("Unable to Share Review", isPresented: Binding(
                get: { reviewShareErrorMessage != nil },
                set: { if !$0 { reviewShareErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {
                    reviewShareErrorMessage = nil
                }
            } message: {
                Text(reviewShareErrorMessage ?? "Unknown error.")
            }
    }

    @ViewBuilder
    private var liveContent: some View {
        LiveNextActionCard(core: core, events: eventLogger.events)

        TonightTimelineProgressCard(core: core, events: eventLogger.events)

        FullEventLogGrid(
            eventTypes: quickLogEventTypes,
            eventLogger: eventLogger,
            settings: settings
        )

        LiveEventsPreviewCard(
            events: eventLogger.events,
            onViewAll: { showLiveEventsSheet = true }
        )
    }

    @ViewBuilder
    private var reviewContent: some View {
        if let session = reviewSession {
            VStack(spacing: 20) {
                Button {
                    shareReviewSnapshot()
                } label: {
                    Label(isPreparingReviewShare ? "Preparing review summary…" : "Capture review summary", systemImage: "doc.text.image")
                }
                .disabled(isPreparingReviewShare)
                .accessibilityLabel("Share review screenshot")

                ReviewStickyHeaderBar(
                    session: session,
                    events: reviewEvents,
                    nightDate: reviewNightDate,
                    hasMorningCheckIn: sessionRepo.fetchMorningCheckIn(for: session.sessionDate) != nil,
                    canGoToOlderNight: canGoToOlderReviewNight,
                    canGoToNewerNight: canGoToNewerReviewNight,
                    nightPositionText: reviewNightPositionText,
                    onGoOlder: goToOlderReviewNight,
                    onGoNewer: goToNewerReviewNight
                )

                CoachSummaryCard(
                    session: session,
                    events: reviewEvents,
                    now: reviewNow
                )

                TimelineDoseSleepCard(sessionDate: session.sessionDate, events: reviewEvents)
                    .id(session.sessionDate)

                MergedNightTimelineCard(
                    session: session,
                    events: reviewEvents,
                    nightDate: reviewNightDate,
                    fullViewDestination: AnyView(
                        TimelineReviewDetailView(
                            core: core,
                            initialSessionKey: session.sessionDate
                        )
                    ),
                    fullViewLabel: "Full view"
                )

                HealthDataCard(sessionKey: session.sessionDate)

                ReviewKeyMetricsCard(session: session, events: reviewEvents, now: reviewNow)

                ReviewEventsAndNotesCard(
                    events: reviewEvents,
                    onKeepEvent: { event, group in
                        keepDuplicateEvent(event, in: group)
                    },
                    onDeleteEvent: { event in
                        deleteDuplicateEvent(event)
                    },
                    onMergeGroup: { group in
                        mergeDuplicateEvents(in: group)
                    }
                )

                DisclosureGroup(isExpanded: $showPlanForTonight) {
                    FullSessionDetails(core: core)
                        .padding(.top, 10)
                } label: {
                    Text("Plan for Tonight")
                        .font(.headline)
                }
                .padding()
                .background(
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color(.systemGray6))
                )
            }
            .onAppear { reviewNow = Date() }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { reviewNow = $0 }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "moon.zzz")
                    .font(.title2)
                    .foregroundColor(.secondary)
                Text("No completed night to review yet")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("Switch to Live mode to track tonight's session.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(.systemGray6))
            )
        }
    }

    private func refreshReviewContext() {
        #if DEBUG && targetEnvironment(simulator)
        // Display-only fixture: no medication, event, or provider writes.
        if ProcessInfo.processInfo.arguments.contains("--uitesting-review-metrics") {
            let date = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
            let pendingFixture = ProcessInfo.processInfo.arguments.contains("--uitesting-review-pending")
            let first = pendingFixture ? Date().addingTimeInterval(-14400 + 20) : eveningAnchorDate(for: date)
            let key = sessionRepo.sessionDateString(for: first)
            reviewEvents = (0..<2).map { index in
                StoredSleepEvent(id: "review-fixture-\(index)", eventType: "Bathroom",
                    timestamp: first.addingTimeInterval(Double(index + 1) * 3600), sessionDate: key)
            }
            reviewSessions = [.init(sessionDate: key, dose1Time: first,
                dose2Time: pendingFixture ? nil : first.addingTimeInterval(14401), sleepEvents: reviewEvents)]
            selectedReviewSessionKey = key
            reviewNightDate = date
            return
        }
        #endif
        let fetchedSessions = sessionRepo.fetchRecentSessions(days: 120)
        var sessionByKey: [String: SessionSummary] = [:]
        for session in fetchedSessions {
            sessionByKey[session.sessionDate] = session
        }

        let calendar = Calendar.current
        let candidates: [SessionSummary] = (1...90).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else {
                return nil
            }
            let key = sessionRepo.sessionDateString(for: eveningAnchorDate(for: date))
            return sessionByKey[key] ?? SessionSummary(sessionDate: key)
        }

        reviewSessions = candidates
        if let key = selectedReviewSessionKey, candidates.contains(where: { $0.sessionDate == key }) {
            selectedReviewSessionKey = key
        } else {
            selectedReviewSessionKey = candidates.first?.sessionDate
        }
        loadSelectedReviewSessionData()
    }

    private func loadSelectedReviewSessionData() {
        guard let selected = reviewSession else {
            reviewEvents = []
            reviewNightDate = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
            return
        }

        reviewEvents = sessionRepo.fetchSleepEvents(for: selected.sessionDate).sorted(by: { $0.timestamp < $1.timestamp })
        reviewNightDate = Self.sessionDateFormatter.date(from: selected.sessionDate)
            ?? Calendar.current.date(byAdding: .day, value: -1, to: Date())
            ?? Date()
    }

    private func defaultMode() -> TimelineMode {
        defaultTimelineMode(
            status: core.currentStatus,
            reviewSessionAvailable: reviewSession != nil,
            currentHour: Calendar.current.component(.hour, from: Date())
        )
    }

    private func keepDuplicateEvent(_ keep: StoredSleepEvent, in group: StoredEventDuplicateGroup) {
        for event in group.events where event.id != keep.id {
            sessionRepo.deleteSleepEvent(id: event.id)
        }
        refreshReviewContext()
    }

    private func deleteDuplicateEvent(_ event: StoredSleepEvent) {
        sessionRepo.deleteSleepEvent(id: event.id)
        refreshReviewContext()
    }

    private func mergeDuplicateEvents(in group: StoredEventDuplicateGroup) {
        guard let canonical = group.events.sorted(by: { $0.timestamp < $1.timestamp }).first else {
            return
        }
        keepDuplicateEvent(canonical, in: group)
    }

    private var reviewNightPositionText: String {
        guard let index = selectedReviewIndex else { return "" }
        return "\(index + 1) of \(reviewSessions.count)"
    }

    private func goToOlderReviewNight() {
        guard let index = selectedReviewIndex, canGoToOlderReviewNight else { return }
        selectedReviewSessionKey = reviewSessions[index + 1].sessionDate
        loadSelectedReviewSessionData()
    }

    private func goToNewerReviewNight() {
        guard let index = selectedReviewIndex, canGoToNewerReviewNight else { return }
        selectedReviewSessionKey = reviewSessions[index - 1].sessionDate
        loadSelectedReviewSessionData()
    }

    private func shareReviewSnapshot() {
        guard let session = reviewSession else { return }
        isPreparingReviewShare = true
        reviewShareErrorMessage = nil

        Task { @MainActor in
            let snapshotTimeline = await fetchSnapshotSleepTimeline(for: reviewNightDate)
            let healthSnapshot = await HealthDataSnapshotLoader.load(sessionKey: session.sessionDate)
            InsightsCalculator.shared.computeInsights()

            let content = TimelineReviewShareSnapshotView(
                session: session,
                events: reviewEvents,
                nightDate: reviewNightDate,
                hasMorningCheckIn: sessionRepo.fetchMorningCheckIn(for: session.sessionDate) != nil,
                core: core,
                snapshotTimeline: snapshotTimeline,
                healthSnapshot: healthSnapshot
            )
            .frame(width: UIScreen.main.bounds.width - 24)
            .padding(.vertical, 8)
            .environment(\.colorScheme, colorScheme)

            if let image = renderTimelineReviewCapture(content, scale: UIScreen.main.scale) {
                reviewShareImage = image
                showReviewShareSheet = true
            } else {
                reviewShareErrorMessage = "Could not generate a screenshot for this review."
            }

            isPreparingReviewShare = false
        }
    }

    private func fetchSnapshotSleepTimeline(for nightDate: Date) async -> ReviewSnapshotSleepTimeline? {
        let healthKit = HealthKitService.shared
        let whoop = WHOOPService.shared

        let queryStart = eveningAnchorDate(for: nightDate, hour: 18)
        guard let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: nightDate) else { return nil }
        let queryEnd = eveningAnchorDate(for: nextDay, hour: 12)

        if UserSettingsManager.shared.healthKitEnabled {
            await healthKit.syncAuthorizationState()
            if healthKit.isAuthorized {
                do {
                    let segments = try await healthKit.fetchSegmentsForTimeline(from: queryStart, to: queryEnd)
                    let stages = segments
                        .compactMap { segment -> SleepStageBand? in
                            guard let stage = mapHealthStageToTimeline(segment.stage) else { return nil }
                            return SleepStageBand(
                                stage: stage,
                                startTime: segment.start,
                                endTime: segment.end
                            )
                        }
                        .sorted(by: { $0.startTime < $1.startTime })
                    let filteredStages = primaryNightSleepBands(from: stages)
                    if !filteredStages.isEmpty {
                        let start = filteredStages.map(\.startTime).min() ?? queryStart
                        let end = filteredStages.map(\.endTime).max() ?? queryEnd
                        return ReviewSnapshotSleepTimeline(stages: filteredStages, start: start, end: end)
                    }
                } catch {
                    // Fall back to WHOOP if Apple Health has no usable sleep data.
                }
            }
        }

        guard WHOOPService.isEnabled,
              UserSettingsManager.shared.whoopEnabled,
              whoop.isConnected else {
            return nil
        }

        do {
            let sleeps = try await whoop.fetchSleepData(from: queryStart, to: queryEnd)
            let candidates = sleeps.filter { $0.nap != true }
            guard let matchedSleep = candidates.max(by: {
                overlapDuration(for: $0, queryStart: queryStart, queryEnd: queryEnd) <
                overlapDuration(for: $1, queryStart: queryStart, queryEnd: queryEnd)
            }) else {
                return nil
            }

            let overlap = overlapDuration(for: matchedSleep, queryStart: queryStart, queryEnd: queryEnd)
            guard overlap > 0 else { return nil }

            let stageResponse = try await whoop.fetchSleepStages(sleepId: matchedSleep.id)
            let stages = (stageResponse.stages ?? [])
                .compactMap { $0.toSleepStageBand() }
                .sorted(by: { $0.startTime < $1.startTime })
            let filteredStages = primaryNightSleepBands(from: stages)
            guard !filteredStages.isEmpty else { return nil }

            let start = filteredStages.map(\.startTime).min() ?? queryStart
            let end = filteredStages.map(\.endTime).max() ?? queryEnd
            return ReviewSnapshotSleepTimeline(stages: filteredStages, start: start, end: end)
        } catch {
            return nil
        }
    }

    private func overlapDuration(for sleep: WHOOPSleep, queryStart: Date, queryEnd: Date) -> TimeInterval {
        guard let start = sleep.start, let end = sleep.end, end > start else {
            return 0
        }

        let overlapStart = max(start, queryStart)
        let overlapEnd = min(end, queryEnd)
        return max(0, overlapEnd.timeIntervalSince(overlapStart))
    }

    private func mapHealthStageToTimeline(_ stage: HealthKitService.SleepStage) -> SleepStage? {
        guard let displayStage = HealthKitService.mapToDisplayStage(stage) else { return nil }
        switch displayStage {
        case .awake:
            return .awake
        case .light, .core:
            return .light
        case .deep:
            return .deep
        case .rem:
            return .rem
        }
    }

    private static let sessionDateFormatter: DateFormatter = AppFormatters.sessionDate
}
