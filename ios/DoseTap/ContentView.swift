import SwiftUI
import Combine
import DoseCore
import HealthKit
import UIKit
import os.log

// MARK: - Main Tab View with Swipe Navigation
struct ContentView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var settings: UserSettingsManager
    @StateObject private var themeManager = ThemeManager.shared
    @ObservedObject private var urlRouter = URLRouter.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    private let appearanceClock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @State private var sharedPageImage: UIImage?
    @State private var showPageShareSheet = false
    @State private var isPreparingPageShare = false
    @State private var pageShareErrorMessage: String?
    @State private var isSidebarVisible: NavigationSplitViewVisibility = .automatic
    @State private var recordingUsesSplitView: Bool?
    private let tabBarHeight: CGFloat = 64

    // Changing navigation containers destroys the presenting sheet's state.
    // Adapt the contents on rotation, then switch containers after the result.
    private var usesSplitView: Bool {
        if urlRouter.selectedTab == .tonight, let recordingUsesSplitView { return recordingUsesSplitView }
        return horizontalSizeClass == .regular
    }
    private var core: DoseTapCore { container.core }
    private var doseCoordinator: DoseActionCoordinator { container.doseCoordinator }
    private var eventLogger: EventLogger { container.eventLogger }
    private var undoState: UndoStateManager { container.undoState }
    private var sessionRepo: SessionRepository { container.sessionRepository }
    private var alarmService: AlarmService { container.alarmService }
    
    var body: some View {
        Group {
            if usesSplitView {
                iPadBody
            } else {
                compactBody
            }
        }
        .safeAreaInset(edge: .top) { QuickLogSaveStatus(eventLogger: eventLogger, repository: sessionRepo) }
        .environment(\.pageCapture, PageCaptureAction(isPreparing: isPreparingPageShare, perform: shareCurrentPage))
        .environment(\.colorScheme, themeManager.currentTheme.resolvedColorScheme)
        .preferredColorScheme(themeManager.currentTheme.resolvedColorScheme)
        .accentColor(themeManager.currentTheme.accentColor)
        .background(themeManager.currentTheme.backgroundColor.ignoresSafeArea())
        .applyNightModeFilter(themeManager.currentTheme)
        .onAppear {
            refreshNightAppearance()
            themeManager.syncWindowInterfaceStyle()
        }
        .onChange(of: themeManager.currentTheme) { _ in
            themeManager.syncWindowInterfaceStyle()
        }
        .onChange(of: urlRouter.selectedTab) { tab in
            if tab != .tonight { recordingUsesSplitView = nil }
        }
        .onReceive(sessionRepo.sessionDidChange) { _ in refreshNightAppearance() }
        .onReceive(appearanceClock) { _ in
            if scenePhase == .active { refreshNightAppearance() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { refreshNightAppearance() }
        }
        // Observed in its own modifier: reading alarmService through the container
        // did not redraw ContentView when ringing started, so the alarm screen
        // could fail to appear (DOSETAP-90).
        .modifier(AlarmRingingPresenter(
            alarmService: alarmService,
            coordinator: doseCoordinator,
            onDismiss: { urlRouter.consumeAlarmDose2ReviewRequest() }
        ))
        .sheet(isPresented: $showPageShareSheet) {
            Group {
                if let sharedPageImage {
                    CapturePreviewSheet(
                        title: "Full Screen Capture",
                        image: sharedPageImage
                    ) {
                        self.sharedPageImage = nil
                        self.showPageShareSheet = false
                    }
                }
            }
            .nightModePresentation()
        }
        .sheet(isPresented: $urlRouter.showingSupplyReminder) {
            NavigationStack {
                SupplySettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { urlRouter.showingSupplyReminder = false }
                        }
                    }
            }
            .nightModePresentation()
        }
        .sheet(item: $urlRouter.dose1Review) { review in
            Dose1ReviewSheet(review: review, coordinator: doseCoordinator) { _ in refreshNightAppearance() }
                .nightModePresentation()
        }
        .alert("Unable to Share Screen", isPresented: Binding(
            get: { pageShareErrorMessage != nil },
            set: { if !$0 { pageShareErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {
                pageShareErrorMessage = nil
            }
        } message: {
            Text(pageShareErrorMessage ?? "Unknown error.")
        }
    }

    // MARK: - iPad / Regular Width Layout (NavigationSplitView)

    private func refreshNightAppearance() {
        let key = sessionRepo.activeSessionDate
        themeManager.refreshAutomaticNight(
            sessionID: sessionRepo.activeSessionEnd == nil ? sessionRepo.activeSessionId : nil,
            dose1: sessionRepo.dose1Time,
            wakeBy: key.flatMap { SleepPlanStore.shared.wakeByDate(for: $0) },
            wokeUp: sessionRepo.wakeFinalTime != nil || sessionRepo.checkInCompleted,
            now: Date()
        )
    }

    private var iPadBody: some View {
        NavigationSplitView(columnVisibility: $isSidebarVisible) {
            AdaptiveSidebarView(selectedTab: $urlRouter.selectedTab)
        } detail: {
            NavigationStack {
                detailContent(for: urlRouter.selectedTab)
                    .environment(\.isInSplitView, true)
            }
        }
        // Undo Snackbar Overlay (iPad)
        .overlay(alignment: .bottom) {
            UndoOverlayView(stateManager: undoState)
        }
        // URL Action Feedback Banner (iPad)
        .overlay(alignment: .top) {
            URLFeedbackBanner()
                .padding(.top, 50)
        }
    }

    /// Returns the content view for the given tab, suitable for the NavigationSplitView detail column.
    @ViewBuilder
    private func detailContent(for tab: AppTab) -> some View {
        switch tab {
        case .tonight:
            LegacyTonightView(core: core, eventLogger: eventLogger, undoState: undoState, coordinator: doseCoordinator,
                              recordingUsesSplitView: $recordingUsesSplitView)
                .environmentObject(themeManager)
                .environmentObject(undoState)
        case .timeline:
            DetailsView(core: core, eventLogger: eventLogger)
                .environmentObject(themeManager)
                .environmentObject(undoState)
        case .history:
            HistoryView()
                .environmentObject(themeManager)
        case .dashboard:
            DashboardTabView(core: core, eventLogger: eventLogger)
                .environmentObject(themeManager)
        case .settings:
            SettingsView()
                .environmentObject(themeManager)
        }
    }

    // MARK: - Compact Layout (iPhone TabView - unchanged)

    private var compactBody: some View {
        ZStack(alignment: .bottom) {
            // A plain container keeps each navigation controller inside its own
            // page host when appearance changes during a paging transition.
            TabView(selection: $urlRouter.selectedTab) {
                ZStack {
                    Color.clear
                    LegacyTonightView(core: core, eventLogger: eventLogger, undoState: undoState, coordinator: doseCoordinator,
                                      recordingUsesSplitView: $recordingUsesSplitView)
                        .environmentObject(themeManager)
                        .environmentObject(undoState)
                }
                .tag(AppTab.tonight)
                
                ZStack {
                    Color.clear
                    DetailsView(core: core, eventLogger: eventLogger)
                        .environmentObject(themeManager)
                        .environmentObject(undoState)
                }
                .tag(AppTab.timeline)
                
                ZStack {
                    Color.clear
                    HistoryView()
                        .environmentObject(themeManager)
                }
                .tag(AppTab.history)

                ZStack {
                    Color.clear
                    DashboardTabView(core: core, eventLogger: eventLogger)
                        .environmentObject(themeManager)
                }
                .tag(AppTab.dashboard)
                
                ZStack {
                    Color.clear
                    SettingsView()
                        .environmentObject(themeManager)
                }
                .tag(AppTab.settings)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: tabBarHeight)
            }
            
            // Custom Tab Bar
            CustomTabBar(selectedTab: $urlRouter.selectedTab)
                .frame(height: tabBarHeight)
            
            // Undo Snackbar Overlay
            UndoOverlayView(stateManager: undoState)
            
            // URL Action Feedback Banner
            VStack {
                URLFeedbackBanner()
                Spacer()
            }
            .padding(.top, 50)

        }
    }

    // MARK: - Shared Components

    private func shareCurrentPage() {
        guard !isPreparingPageShare else { return }
        isPreparingPageShare = true
        pageShareErrorMessage = nil

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if let image = AppScreenCapture.captureActivePage() {
                sharedPageImage = image
                showPageShareSheet = true
            } else {
                pageShareErrorMessage = "Could not capture the current app screen."
            }
            isPreparingPageShare = false
        }
    }
}

/// Presents the in-app alarm screen whenever AlarmService starts ringing.
private struct AlarmRingingPresenter: ViewModifier {
    @ObservedObject var alarmService: AlarmService
    let coordinator: DoseActionCoordinator
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding(
            get: { alarmService.isAlarmRinging },
            set: { alarmService.isAlarmRinging = $0 }
        ), onDismiss: onDismiss) {
            AlarmRingingView(coordinator: coordinator)
                .nightModePresentation()
        }
    }
}

struct PageCaptureAction {
    var isPreparing: Bool
    var perform: () -> Void
}

private struct PageCaptureKey: EnvironmentKey {
    static let defaultValue: PageCaptureAction? = nil
}

extension EnvironmentValues {
    var pageCapture: PageCaptureAction? {
        get { self[PageCaptureKey.self] }
        set { self[PageCaptureKey.self] = newValue }
    }
}

/// One toolbar contract for all root tabs. Screen-specific actions precede capture.
struct PageToolbar<Actions: View>: ToolbarContent {
    let actions: Actions

    init(@ViewBuilder actions: () -> Actions) {
        self.actions = actions()
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            QuickThemeSwitchButton(compact: true)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            actions
            PageCaptureButton()
        }
    }
}

/// Placed in the owning screen's header so it cannot cover navigation or content.
struct PageCaptureButton: View {
    @Environment(\.pageCapture) private var capture

    var body: some View {
        if let capture {
            Button(action: capture.perform) {
                Group {
                    if capture.isPreparing {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(capture.isPreparing)
            .accessibilityLabel("Share current page capture")
        }
    }
}

enum AppScreenCapture {
    static func captureActivePage() -> UIImage? {
        guard let keyWindow = activeKeyWindow() else {
            return nil
        }

        keyWindow.layoutIfNeeded()

        if let scrollView = bestFullPageScrollView(in: keyWindow),
           let image = captureFullContent(of: scrollView) {
            return image
        }

        return captureVisibleWindow(keyWindow)
    }

    static func bestFullPageScrollView(in rootView: UIView) -> UIScrollView? {
        scrollViews(in: rootView)
            .filter { isFullPageCandidate($0, in: rootView) }
            .max { lhs, rhs in
                let lhsOverflow = lhs.contentSize.height - lhs.bounds.height
                let rhsOverflow = rhs.contentSize.height - rhs.bounds.height
                if lhsOverflow == rhsOverflow {
                    return lhs.contentSize.height < rhs.contentSize.height
                }
                return lhsOverflow < rhsOverflow
            }
    }

    private static func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows
            .first { $0.isKeyWindow }
    }

    private static func scrollViews(in rootView: UIView) -> [UIScrollView] {
        var results: [UIScrollView] = []
        if let scrollView = rootView as? UIScrollView {
            results.append(scrollView)
        }
        for subview in rootView.subviews {
            results.append(contentsOf: scrollViews(in: subview))
        }
        return results
    }

    private static func isFullPageCandidate(_ scrollView: UIScrollView, in rootView: UIView) -> Bool {
        guard !scrollView.isHidden,
              scrollView.alpha > 0.01,
              scrollView.bounds.width > 0,
              scrollView.bounds.height > 0,
              scrollView.contentSize.width > 0,
              scrollView.contentSize.height > scrollView.bounds.height + 8 else {
            return false
        }

        let rectInRoot = scrollView.convert(scrollView.bounds, to: rootView)
        guard rectInRoot.intersects(rootView.bounds),
              rectInRoot.width >= rootView.bounds.width * 0.45 else {
            return false
        }

        let horizontalPagingOnly = scrollView.contentSize.width > scrollView.bounds.width * 1.5
            && scrollView.contentSize.height <= scrollView.bounds.height + 8
        return !horizontalPagingOnly
    }

    private static func captureFullContent(of scrollView: UIScrollView) -> UIImage? {
        let contentSize = scrollView.contentSize
        guard contentSize.width > 0, contentSize.height > 0 else {
            return nil
        }

        let originalOffset = scrollView.contentOffset
        let originalFrame = scrollView.frame
        let originalBounds = scrollView.bounds
        let originalShowsVertical = scrollView.showsVerticalScrollIndicator
        let originalShowsHorizontal = scrollView.showsHorizontalScrollIndicator

        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentOffset = .zero
        scrollView.bounds = CGRect(origin: .zero, size: contentSize)
        scrollView.frame = CGRect(origin: originalFrame.origin, size: contentSize)
        scrollView.layoutIfNeeded()

        defer {
            scrollView.bounds = originalBounds
            scrollView.frame = originalFrame
            scrollView.contentOffset = originalOffset
            scrollView.showsVerticalScrollIndicator = originalShowsVertical
            scrollView.showsHorizontalScrollIndicator = originalShowsHorizontal
            scrollView.layoutIfNeeded()
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        format.opaque = scrollView.isOpaque

        let renderer = UIGraphicsImageRenderer(size: contentSize, format: format)
        var rendered = false
        let image = renderer.image { _ in
            rendered = scrollView.drawHierarchy(in: CGRect(origin: .zero, size: contentSize), afterScreenUpdates: true)
        }
        return rendered ? image : nil
    }

    private static func captureVisibleWindow(_ keyWindow: UIWindow) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        let renderer = UIGraphicsImageRenderer(bounds: keyWindow.bounds, format: format)

        let image = renderer.image { rendererContext in
            if !keyWindow.drawHierarchy(in: keyWindow.bounds, afterScreenUpdates: true) {
                keyWindow.layer.render(in: rendererContext.cgContext)
            }
        }
        return image
    }
}

// MARK: - Custom Tab Bar
struct CustomTabBar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var themeManager = ThemeManager.shared
    @Binding var selectedTab: AppTab
    
    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Button {
                    withAccessibleAnimation(.easeInOut(duration: 0.2)) {
                        selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 20))
                        if !dynamicTypeSize.isAccessibilitySize {
                            Text(tab.label).font(.caption2)
                        }
                    }
                    // Follow the theme accent so Night Mode does not show a blue tab.
                    .foregroundColor(selectedTab == tab ? .accentColor : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityLabel(tab.label)
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .background(
            themeManager.currentTheme.backgroundColor
                .shadow(color: .black.opacity(0.1), radius: 8, y: -4)
        )
    }
}
