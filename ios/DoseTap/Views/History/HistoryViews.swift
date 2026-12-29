import SwiftUI
import DoseCore

// MARK: - History Filter Chips
enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case onTime = "On Time"
    case late = "Late"
    case skipped = "Skipped"
    case dose1Only = "D1 Only"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "line.3.horizontal.decrease.circle"
        case .onTime: return "checkmark.circle.fill"
        case .late: return "clock.badge.exclamationmark"
        case .skipped: return "forward.fill"
        case .dose1Only: return "1.circle"
        }
    }

    func matches(_ session: SessionSummary) -> Bool {
        switch self {
        case .all:
            return true
        case .onTime:
            guard let interval = session.intervalMinutes else { return false }
            return MedicationTiming.classify(elapsedSeconds: Double(interval) * 60) == .inWindow
        case .late:
            guard let interval = session.intervalMinutes else { return false }
            return MedicationTiming.classify(elapsedSeconds: Double(interval) * 60) == .late
        case .skipped:
            return session.dose2Skipped || session.dose1Skipped
        case .dose1Only:
            return session.dose1Time != nil && session.dose2Time == nil && !session.dose2Skipped && !session.dose1Skipped
        }
    }
}

struct HistoryView: View {
    @Environment(\.isInSplitView) private var isInSplitView
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var selectedDate = HistoryView.initialDate
    @State private var showHistoryEditor = false
    @State private var pastSessions: [SessionSummary] = []
    @State private var showDeleteDayFailure = false
    @State private var showDeleteDayConfirmation = false
    @State private var refreshTrigger = false
    @State private var searchText = ""
    @State private var activeFilter: HistoryFilter = .all

    private let sessionRepo = SessionRepository.shared

    private static var initialDate: Date {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--uitesting-history-active-session"),
           let date = SessionRepository.shared.activeSessionDate.flatMap(AppFormatters.sessionDate.date(from:)) {
            return date
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting-history") {
            return AppFormatters.sessionDate.date(from: "2020-01-14")!
        }
        #endif
        return AppFormatters.sessionDate.date(from: sessionKey(for: Date(), timeZone: .current)) ?? Date()
    }

    private var isWideLayout: Bool { horizontalSizeClass == .regular }

    private var isSearchActive: Bool {
        !searchText.isEmpty || activeFilter != .all
    }

    private var filteredSessions: [SessionSummary] {
        var result = pastSessions
        if activeFilter != .all {
            result = result.filter { activeFilter.matches($0) }
        }
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter { session in
                if session.sessionDate.lowercased().contains(query) { return true }
                if session.sleepEvents.contains(where: {
                    $0.eventType.lowercased().contains(query)
                    || ($0.notes?.lowercased().contains(query) ?? false)
                }) { return true }
                if let interval = session.intervalMinutes, "\(interval)m".contains(query) { return true }
                if session.dose2Skipped && "skipped".contains(query) { return true }
                return false
            }
        }
        return result
    }

    var body: some View {
        if isInSplitView {
            historyContent
        } else {
            NavigationStack {
                historyContent
            }
        }
    }

    private var historyContent: some View {
        ScrollView {
            NavigationLink { MedicationHistoryView() } label: {
                Label("Medication history", systemImage: "pills.fill")
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            }.accessibilityIdentifier("history-medications")
            NavigationLink { DaytimeCheckInView() } label: {
                Label("Daytime check-in", systemImage: "sun.max").frame(maxWidth: .infinity, alignment: .leading).padding()
            }.accessibilityIdentifier("history-daytime")
            NavigationLink { IndependentDiaryHistoryView() } label: {
                Label("Diary records", systemImage: "book")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                    .frame(minHeight: 44)
            }.accessibilityIdentifier("history-diary-records")
            historyFilterBar

            if isSearchActive {
                filteredResultsList
            } else if isWideLayout {
                wideHistoryLayout
            } else {
                compactHistoryLayout
            }
        }
        .background(themeManager.currentTheme.backgroundColor.ignoresSafeArea())
        .toolbarBackground(themeManager.currentTheme.backgroundColor, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(themeManager.currentTheme.resolvedColorScheme, for: .navigationBar)
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(isInSplitView ? .automatic : .inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            PageToolbar {
                Button { showHistoryEditor = true } label: { Label("Add / Correct", systemImage: "square.and.pencil") }
                    .accessibilityIdentifier("history-manage-records")
            }
        }
        .sheet(isPresented: $showHistoryEditor) {
            HistoryRecordsEditor(sessionDate: AppFormatters.sessionDate.string(from: selectedDate)) {
                refreshTrigger.toggle(); loadHistory()
            }
            .nightModePresentation()
        }
        .searchable(text: $searchText, prompt: "Search sessions, events…")
        .onChange(of: searchText) { _ in
            if isSearchActive {
                ensureExpandedHistory()
            }
        }
        .refreshable {
            loadHistory()
        }
        .onAppear { loadHistory() }
        .alert("This day could not be deleted", isPresented: $showDeleteDayFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your session records are still available. Try again.")
        }
        .alert("Delete This Day's Data?", isPresented: $showDeleteDayConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                deleteSelectedDay()
            }
        } message: {
            Text("This will delete all dose data and events for this day. This cannot be undone.")
        }
    }

    private var historyFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(HistoryFilter.allCases) { filter in
                    Button {
                        withAccessibleAnimation(.easeInOut(duration: 0.2)) {
                            if activeFilter == filter {
                                activeFilter = .all
                            } else {
                                activeFilter = filter
                                if filter != .all {
                                    ensureExpandedHistory()
                                }
                            }
                        }
                    } label: {
                        Label(filter.rawValue, systemImage: filter.icon)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(activeFilter == filter ? Color.accentColor : Color(.systemGray5))
                            )
                            .foregroundColor(activeFilter == filter ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
        }
    }

    private var filteredResultsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(filteredSessions.count) result\(filteredSessions.count == 1 ? "" : "s")")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .padding(.horizontal)

            if filteredSessions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("No matching sessions")
                        .font(.headline)
                    Text("Try a different search term or filter.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(filteredSessions, id: \.sessionDate) { session in
                        SessionSearchResultRow(session: session)
                    }
                }
                .padding(.horizontal)
            }
        }
        .padding(.bottom, 80)
    }

    private var wideHistoryLayout: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Trends")
                    .font(.headline)
                InsightsSummaryCard()
            }
            .padding(.horizontal)

            HStack(alignment: .top, spacing: 16) {
                VStack {
                    DatePicker(
                        "Select Date",
                        selection: $selectedDate,
                        in: ...Date(),
                        displayedComponents: [.date]
                    )
                    .datePickerStyle(.graphical)
                    .padding()
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color(.systemGray6))
                    )
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 16) {
                    SelectedDayView(
                        date: selectedDate,
                        refreshTrigger: refreshTrigger,
                        onDeleteRequested: { showDeleteDayConfirmation = true }
                    )
                    RecentSessionsList(refreshTrigger: refreshTrigger)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal)

            NavigationLink {
                NightComparisonPickerView()
            } label: {
                Label("Compare Nights", systemImage: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.systemGray6)))
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
        }
        .padding(.vertical)
        .padding(.bottom, 80)
    }

    private var compactHistoryLayout: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Trends")
                    .font(.headline)
                InsightsSummaryCard()
            }

            DatePicker(
                "Select Date",
                selection: $selectedDate,
                in: ...Date(),
                displayedComponents: [.date]
            )
            .datePickerStyle(.graphical)
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(.systemGray6))
            )

            SelectedDayView(
                date: selectedDate,
                refreshTrigger: refreshTrigger,
                onDeleteRequested: { showDeleteDayConfirmation = true }
            )

            RecentSessionsList()

            NavigationLink {
                NightComparisonPickerView()
            } label: {
                Label("Compare Nights", systemImage: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(.systemGray6)))
            }
            .buttonStyle(.plain)
        }
        .padding()
        .padding(.bottom, 80)
    }

    private func loadHistory() {
        pastSessions = sessionRepo.fetchRecentSessions(days: 30)
    }

    private func ensureExpandedHistory() {
        guard pastSessions.count < 90 else { return }
        pastSessions = sessionRepo.fetchRecentSessions(days: 90)
    }

    private func deleteSelectedDay() {
        let sessionDate = sessionRepo.sessionDateString(for: eveningAnchorDate(for: selectedDate))
        guard sessionRepo.deleteSession(sessionDate: sessionDate) else {
            showDeleteDayFailure = true
            return
        }
        refreshTrigger.toggle()
        loadHistory()
    }
}

#Preview {
    let container = AppContainer()
    return ContentView()
        .environmentObject(container)
        .environmentObject(container.settings)
        .environmentObject(container.sessionRepository)
        .environmentObject(container.alarmService)
}

struct MedicationHistoryView: View {
    @ObservedObject private var repository = SessionRepository.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var records: [MedicationHistoryRecord] = []
    @State private var readFailed = false
    @State private var search = ""
    private var filtered: [MedicationHistoryRecord] {
        records.filter { search.isEmpty || $0.searchText.localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        List {
            if readFailed {
                Section {
                    Text("Medication history could not be loaded completely. Your saved records have not been changed.")
                    Button("Retry loading") { load() }
                }
            } else {
                Section("\(filtered.count) recorded administrations") {
                    if filtered.isEmpty { Text(search.isEmpty ? "No medication administrations recorded." : "No matching medication records.") }
                    ForEach(filtered) { record in
                        VStack(alignment: .leading, spacing: 6) {
                            switch record {
                            case .preset(let value):
                                Text("Saved-preset record").font(.caption).foregroundStyle(.secondary)
                                MedicationAdministrationDetails(value: value)
                            case .quick(let value):
                                Text("Medication quick log").font(.caption).foregroundStyle(.secondary)
                                Text(MedicationConfig.type(for: value.medicationId)?.displayName ?? value.medicationId).font(.headline)
                                Text("\(value.doseMg) \(value.doseUnit) · \(value.formulation)")
                                Text("Taken: \(originalTime(value.takenAtUTC, offset: value.localOffsetMinutes * 60))")
                                Text("Stored creation: \(value.createdAt.formatted(date: .abbreviated, time: .shortened)) (viewer timezone)").font(.caption)
                                if let notes = value.notes, !notes.isEmpty { Text(notes) }
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
            Section {
                DisclosureGroup("About medication history and exports") {
                    Text("All dates, including entries without a sleep session. Nighttime Dose 1 and Dose 2 remain in session history.")
                    Text("Newest taken time first. Unknown times are placed by recording time and remain marked unknown.")
                    Text("Quick-log stored creation may be the time of an import; it is not verified as the original recording time. Saved-preset records retain an explicit recording timestamp.")
                    Text("Excel: Medication Log for quick logs; Confirmed Medications for saved-preset records. ZIP: both are in insights_bundle.json. Preset settings alone are not taken doses.")
                }
            }
        }
        .navigationTitle("Medication history")
        .searchable(text: $search, prompt: "Search medication names")
        .onAppear { load() }
        .onReceive(repository.sessionDidChange) { _ in load() }
        .onChange(of: scenePhase) { phase in if phase == .active { load() } }
        .refreshable { load() }
    }
    private func load() {
        do { records = try repository.medicationHistory(); readFailed = false }
        catch { records = []; readFailed = true }
    }
    private func originalTime(_ date: Date, offset: Int) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: offset)
        formatter.dateFormat = "MMM d, yyyy HH:mm:ss XXXXX"
        return formatter.string(from: date)
    }
}
