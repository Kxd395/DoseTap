import SwiftUI
import DoseCore
#if canImport(UIKit)
import UIKit
#endif

struct DashboardTabView: View {
    @ObservedObject var core: DoseTapCore
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.isInSplitView) private var isInSplitView
    @StateObject private var model = DashboardAnalyticsModel()
    @StateObject private var cloudSync = DeferredCloudKitSyncService.shared
    @State private var resolvingDuplicateGroup: StoredEventDuplicateGroup?
    @State private var page: DashboardPage = .overview
    @State private var showingInspection = false
    @State private var cloudSyncError: String?

    private var palette: DashboardPalette { DashboardPalette(isNight: themeManager.currentTheme == .night) }

    var body: some View {
        Group {
            if isInSplitView {
                dashboardContent
            } else {
                NavigationStack { dashboardContent }
            }
        }.environment(\.dashboardPalette, palette)
    }

    /// A user who never connected WHOOP is told so directly instead of being asked
    /// to widen a date range that cannot contain WHOOP data (DOSETAP-91).
    static func whoopUnavailableDetail(
        isConnected: Bool,
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild
    ) -> String {
        guard whoopAvailable else {
            return "WHOOP integration is not available in this release."
        }
        return isConnected
            ? "No WHOOP nights in this range. Check the WHOOP connection in Settings, then refresh or choose a wider range."
            : "WHOOP is not connected. WHOOP recovery data appears here only after you connect WHOOP in Settings."
    }

    private var selectedPage: Binding<DashboardPage> {
        Binding(get: { page }, set: { newPage in
            if let mode = newPage.replayMode { model.replayPresentation.mode = mode }
            page = newPage
        })
    }
    private var rangePicker: some View {
        DashboardPeriodControls(model: model)
    }

    private var dashboardContent: some View {
            VStack(spacing: 8) {
                if dynamicTypeSize.isAccessibilitySize && verticalSizeClass == .compact {
                    HStack {
                        rangePicker.labelStyle(.iconOnly)
                        DashboardPagePicker(selection: selectedPage).labelStyle(.iconOnly)
                    }.padding(.horizontal)
                } else { ViewThatFits(in: .horizontal) {
                    HStack { rangePicker; DashboardPagePicker(selection: selectedPage) }
                    HStack {
                        rangePicker.labelStyle(.titleOnly)
                        DashboardPagePicker(selection: selectedPage).labelStyle(.titleOnly)
                    }
                }.padding(.horizontal) }
                if !dynamicTypeSize.isAccessibilitySize {
                    if !DashboardPage.primary.contains(page) {
                        HStack(spacing: 8) {
                            Button {
                                page = .explore
                            } label: {
                                Label("Explore", systemImage: "chevron.left")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .accessibilityIdentifier("dashboard-back-explore")
                            Text("·")
                                .foregroundStyle(.secondary)
                            Text(page.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Button("Overview") {
                                page = .overview
                            }
                            .font(.caption.weight(.semibold))
                            .accessibilityIdentifier("dashboard-back-overview")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemGroupedBackground))
                    } else {
                        Picker("Section", selection: selectedPage) {
                            ForEach(DashboardPage.primary) { primaryPage in
                                Text(primaryPage.navigationTitle).tag(primaryPage)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("dashboard-section-segmented")
                    }
                }
                if page != .overview, let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).padding(.horizontal)
                }
                if page != .overview && page.requiresNightEvidence && !model.isLoading && model.populatedNights.isEmpty {
                    VStack(spacing: 4) {
                        Text("No session or provider observations in this range").font(.headline)
                        Text("Choose a wider range, record a night from Tonight, or Refresh connected sleep sources. Independent daytime and nap records remain available in their views.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center).padding(.horizontal)
                        .accessibilityIdentifier("dashboard-empty-nights")
                }
                dashboardPageContent.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .toolbarBackground(Color(.systemGroupedBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(themeManager.currentTheme == .light ? .light : .dark, for: .navigationBar)
            .navigationTitle(dynamicTypeSize.isAccessibilitySize ? "Data" : "Dashboard")
            .navigationBarTitleDisplayMode(isInSplitView ? .automatic : .inline)
            .toolbar(.visible, for: .navigationBar)
            .refreshable {
                await model.refreshAndWait()
            }
            .toolbar {
                PageToolbar {
                    if page != .trends {
                    Button { showingInspection = true } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }.accessibilityLabel("Dashboard shared filters")
                        .accessibilityIdentifier("dashboard-shared-filters")
                    }
                    if cloudSync.cloudSyncAvailableInBuild {
                        if cloudSync.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button {
                                Task {
                                    do {
                                        try await cloudSync.syncNow(days: 120)
                                        model.refresh()
                                    } catch {
                                        cloudSyncError = error.localizedDescription
                                    }
                                }
                            } label: {
                                Image(systemName: "icloud.and.arrow.up")
                            }
                            .accessibilityLabel("Sync with iCloud")
                        }
                    }
                    if model.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            model.refresh()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Refresh dashboard")
                    }
                }
            }
            .overlay {
                if model.isLoading && model.nights.isEmpty {
                    ProgressView("Building dashboard…")
                }
            }
            .task {
                model.refresh()
            }
            .onChange(of: model.replayPresentation.mode) { mode in
                if page.replayMode != nil { page = DashboardPage.page(for: mode) }
            }
            .onChange(of: model.selectedRange) { _ in model.refresh() }
            .onReceive(sessionRepo.sessionDidChange) { _ in
                model.refresh()
            }
            .sheet(isPresented: $showingInspection) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(model.rangeDescription).font(.caption)
                            DashboardInspectionControls(model: model)
                        }.padding()
                    }
                        .navigationTitle("Dashboard filters")
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingInspection = false } } }
                }
                .nightModePresentation()
            }
            .sheet(item: $resolvingDuplicateGroup) { group in
                DuplicateResolutionSheet(
                    group: group,
                    onKeepEvent: { keep in
                        for event in group.events where event.id != keep.id {
                            sessionRepo.deleteSleepEvent(id: event.id)
                        }
                        model.refresh()
                    },
                    onDeleteEvent: { event in
                        sessionRepo.deleteSleepEvent(id: event.id)
                        model.refresh()
                    },
                    onMergeGroup: {
                        if let canonical = group.events.sorted(by: { $0.timestamp < $1.timestamp }).first {
                            for event in group.events where event.id != canonical.id {
                                sessionRepo.deleteSleepEvent(id: event.id)
                            }
                            model.refresh()
                        }
                    }
                )
                .nightModePresentation()
            }
            .alert("Cloud Sync", isPresented: Binding(
                get: { cloudSyncError != nil },
                set: { if !$0 { cloudSyncError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(cloudSyncError ?? "Unknown cloud sync error")
            }
    }

    @ViewBuilder private var dashboardPageContent: some View {
        switch page {
        case .overview: overviewContent
        case .trends: trendsContent
        case .explore:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    exploreSection(
                        title: "Sleep & Dosing",
                        pages: [.timing, .dosePatterns, .sleepNaps, .coverage]
                    )
                    exploreSection(
                        title: "Context & Daytime",
                        pages: [.context, .work, .daytime]
                    )
                    exploreSection(
                        title: "Clinical & Full Measures",
                        pages: [.physician, .additional, .intervals, .opportunity, .medications]
                    )
                }.padding()
            }.accessibilityIdentifier("dashboard-explore-list")
        case .timing, .intervals, .opportunity, .medications, .coverage:
            DashboardReplayView(model: model)
        case .sleepNaps: SleepNapsDashboardView(model: model)
        case .dosePatterns: ScrollView { DosePatternDashboardView(model: model).padding() }
        case .work: DashboardWorkBlockView(model: model)
        case .context: ContextMorningOutcomesView(model: model)
        case .daytime: DashboardDaytimeRoute(model: model)
        case .physician: ScrollView { PhysicianDashboardReviewLink(model: model).padding() }
        case .data: reviewData
        case .additional: DashboardAdditionalMeasuresView(model: model, core: core)
        }
    }

    private var reportingDetails: some View {
        DisclosureGroup("Reporting period details") {
            Text(model.rangeDescription)
            Text("Summaries cover the whole reporting period. Comparison filters apply in Explore.")
            Text("Sleep source: " + model.sleepSource.rawValue)
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func exploreSection(title: String, pages: [DashboardPage]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)
            VStack(spacing: 8) {
                ForEach(pages) { destination in
                    Button { selectedPage.wrappedValue = destination } label: {
                        HStack(spacing: 12) {
                            Image(systemName: exploreIcon(for: destination))
                                .font(.body)
                                .foregroundStyle(palette.timing)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(destination.title)
                                    .font(.subheadline.weight(.semibold))
                                    .multilineTextAlignment(.leading)
                                Text(exploreSubtitle(for: destination))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(destination.accessibilityID)
                }
            }
        }
    }

    private func exploreIcon(for destination: DashboardPage) -> String {
        switch destination {
        case .timing: return "play.circle"
        case .dosePatterns: return "chart.dots.scatter"
        case .sleepNaps: return "powersleep"
        case .coverage: return "checkmark.shield"
        case .context: return "sun.horizon"
        case .work: return "briefcase"
        case .daytime: return "sun.max"
        case .physician: return "stethoscope"
        case .additional: return "list.bullet.clipboard"
        case .intervals: return "timer"
        case .opportunity: return "bed.double"
        case .medications: return "pills"
        default: return "chart.bar"
        }
    }

    private func exploreSubtitle(for destination: DashboardPage) -> String {
        switch destination {
        case .timing: return "Inspect individual nights and exact event timelines"
        case .dosePatterns: return "Compare Dose 1–2 spacing against Apple Health sleep"
        case .sleepNaps: return "Review daytime naps alongside overnight sleep"
        case .coverage: return "Inspect bounded Apple Health sleep evidence"
        case .context: return "Morning check-in outcomes and night types"
        case .work: return "Work shift blocks vs. sleep timing"
        case .daytime: return "Daytime sleepiness and energy logs"
        case .physician: return "Prepare and export a clinical visit report"
        case .additional: return "Full recorded metrics, period deltas & raw answers"
        case .intervals: return "Focused interval breakdown across nights"
        case .opportunity: return "Time in bed and sleep opportunity windows"
        case .medications: return "Medication records and dose logging history"
        default: return ""
        }
    }

    private var overviewContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                DashboardHeroKPIGrid(model: model, core: core)
                DashboardAppleHealthCard(model: model)
                DashboardWHOOPReadyCard(model: model)
                DashboardIntervalExplorer(model: model, snapshots: model.replayDisplaySnapshots, focusedTiming: true)
                homeLink("Review records", detail: "Nights, Apple Health matches & saved entries", icon: "list.bullet.rectangle", page: .data)
                homeLink("Explore patterns", detail: "Session replay, naps, work blocks & full measures", icon: "chart.xyaxis.line", page: .explore)
                homeLink("Prepare a visit", detail: "Review and share a physician report", icon: "doc.text", page: .physician)
                reportingDetails
                if let updated = model.lastRefresh {
                    Text("Updated " + updated.formatted(date: .omitted, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(16).padding(.bottom, 24)
        }.background(Color(.systemGroupedBackground))
            .accessibilityIdentifier("dashboard-overview")
    }

    private func homeLink(_ title: String, detail: String, icon: String, page destination: DashboardPage) -> some View {
        Button { selectedPage.wrappedValue = destination } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).frame(width: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
            }.padding(16).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain).accessibilityIdentifier("dashboard-home-" + destination.rawValue)
    }

    private var trendsContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if !model.whoopNights.isEmpty || WHOOPService.shared.isConnected {
                    HStack {
                        Text("Sleep source")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Sleep source", selection: $model.sleepSource) {
                            ForEach(DashboardSleepSource.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        .frame(maxWidth: 230)
                    }
                }
                DashboardAppleHealthSleepTrendCard(model: model)
                DashboardAppleHealthBiometricsTrendCard(model: model)
                DashboardTrendChartsCard(model: model)
                DashboardWakeComparisonCard(model: model)
                reportingDetails
            }.padding().padding(.bottom, 24)
        }.accessibilityIdentifier("dashboard-trends")
    }

    private var reviewData: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DashboardRecentNightsCard(nights: model.trendNights, onResolveDuplicateGroup: { resolvingDuplicateGroup = $0 })
                Text("Sources & coverage").font(.title2.bold())
                Text("This inventory covers the whole selected reporting range. Night-level comparison filters do not remove records from this inventory.")
                    .font(.callout).foregroundStyle(.secondary)
                DashboardDataQualityCard(model: model)
                DashboardIntegrationsCard(states: model.integrationStates)
                NavigationLink("Review provider-to-session matches") { ProviderSessionAssociationView(model: model) }
                    .accessibilityIdentifier("dashboard-provider-match-open")
                #if DOSETAP_IPHONE_ONLY
                DisclosureGroup("Storage & recovery") {
                    Text(AppPrivacySummaryCopy.recoveryNotice)
                }
                #else
                DisclosureGroup("Storage & iPad access") {
                    Text(cloudSync.cloudSyncAvailableInBuild
                        ? "This validation build has experimental cloud sync. Complete cross-device record coverage and conflict handling remain under review."
                        : "DoseTap records are stored locally. Automatic DoseTap iCloud sync is disabled. Use the explicit nearby transfer in Settings to update an iPad review snapshot.")
                    Text("Apple Health syncing, device backups, and files saved to iCloud Drive are separate. An exported file is a review snapshot, not a live dashboard or full-app restore.")
                }
                #endif
                DisclosureGroup("Colors & missing data") { Text(palette.legend) }
                DashboardCapturedMetricsCard(categories: model.metricsCatalog)
            }.padding().padding(.bottom, 90)
        }.accessibilityIdentifier("dashboard-data-review")
    }
}
