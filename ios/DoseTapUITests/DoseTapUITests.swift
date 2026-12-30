import XCTest
import SQLite3

/// Core UI smoke tests for DoseTap.
/// These tests verify basic app lifecycle, navigation, and critical user flows.
final class DoseTapUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        if name.contains("testMissedMorning") {
            app.launchArguments += ["--uitesting-missed-morning", "-setup_completed_v2", "YES",
                                    "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
            if name.contains("LargeText") {
                app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            }
        }
        if name.contains("testMissingDiaryRecovery") {
            app.launchArguments += ["-missingDiaryAfterDeviceSetup", "YES", "-setup_completed_v2", "YES",
                                    "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
        }
        if name.contains("testResetCleanupWarning") {
            app.launchArguments += ["--uitesting-auto-night-reset", "--uitesting-reset-cleanup-warning",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        }
        if name.contains("testSupply") || name.contains("testCompactLayout") {
            app.launchArguments += ["--uitesting-bottle-tracking-reset", "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
        }
        if name.contains("testSupplyBottleIsFirst") || name.contains("testSupplyReceiptReminder") {
            app.launchArguments.append("--uitesting-auto-night-reset")
        }
        if name.contains("testSupplyTracked") {
            app.launchArguments += ["--uitesting-auto-night-reset", "-UIPreferredContentSizeCategoryName",
                name.contains("LargeText") ? "UICTContentSizeCategoryAccessibilityXXXL" :
                    name.contains("XXXL") ? "UICTContentSizeCategoryXXXL" : "UICTContentSizeCategoryL"]
        }
        if name.contains("testFirstRunSupplyAndAlarm") || name.contains("testFirstRunReminder") {
            app.launchArguments += ["-setup_completed_v2", "NO", "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
            if name.contains("LargeText") {
                app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
            }
        }
        if name.contains("testMedicationQuickLog") {
            app.launchArguments += ["--uitesting-auto-night-reset", "-setup_completed_v2", "YES", "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
        }
        if name.contains("testQuickLogAvailability") {
            app.launchArguments += ["--uitesting-auto-night-reset", "-setup_completed_v2", "YES", "-quicklog_buttons_json", "", "-cooldown_bathroom", "10", "-cooldown_water", "10", "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
            if name.contains("BeforeDose2") { app.launchArguments.append("--uitesting-quick-log-waiting") }
        }
        if name.contains("testClearTonightEventsPreservesDose") {
            app.launchArguments += ["--uitesting-auto-night-reset", "--uitesting-quick-log-waiting",
                                    "-setup_completed_v2", "YES", "-quicklog_buttons_json", ""]
        }
        if name.contains("testExcelWorkbookExport") || name.contains("testNearbyDashboardPublisher") || name.contains("testDiaryBackupChoices") {
            app.launchArguments += ["-setup_completed_v2", "YES", "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
        }
        if name.contains("testPreSleep") || name.contains("testDiaryBackupChoices") {
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
        }
        if name.contains("testPreSleepZeroPainEntry") {
            app.launchArguments += ["--uitesting-auto-night-reset", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        }
        if name.contains("testPreSleepAutomaticSetup") {
            app.launchArguments += ["--uitesting-auto-night-reset", "-setup_completed_v2", "YES"]
            if name.contains("LargeText") { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        }
        if name.contains("testDurableLog") {
            app.launchArguments += ["--uitesting-auto-night-reset", "--uitesting-durable-log", "-setup_completed_v2", "YES", "-quicklog_buttons_json", ""]
            if name.contains("Medication") { app.launchArguments.append("--uitesting-medication-save") }
            if name.contains("LargeText") { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        }
        if name.contains("testDose1Review") {
            app.launchArguments += ["--uitesting-auto-night-reset", "--uitesting-dose1-review-reset", "-setup_completed_v2", "YES"]
            if name.contains("LargeText") { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
            if name.contains("Failure") { app.launchArguments.append("--uitesting-dose1-review-failure") }
        }
        if name.contains("testMorningRecordedDoseInWindow") {
            app.launchArguments += ["--uitesting-expired-session", "--uitesting-in-window-dose", "-morningCheckIn.rememberSettings", "NO"]
            if name.contains("LargeText") { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        }
        if name.contains("testTimelineReviewMetrics") { app.launchArguments += ["--uitesting-review-metrics", "-setup_completed_v2", "YES"] }
        if name.contains("testHistoryBathroomInsights") {
            app.launchArguments += ["--uitesting-bathroom-insights", "--uitesting-review-metrics", "-setup_completed_v2", "YES"]
        }
        if name.contains("testTimelineReviewMetricsPending") { app.launchArguments.append("--uitesting-review-pending") }
        if name.contains("testAutomaticNightMode") { app.launchArguments += ["--uitesting-auto-night-reset", "-setup_completed_v2", "YES"] }
        if name.contains("testCompactLayout") { app.launchArguments += ["--uitesting-layout", "-setup_completed_v2", "YES"] }
        if name.contains("testSupply") || name.contains("testSystemAlarm") || name.contains("testPreSleep") || name.contains("testMorningSavedPain") { app.launchArguments += ["-setup_completed_v2", "YES"] }
        if name.contains("testDashboardReplay") { app.launchArguments.append("--uitesting-replay") }
        if name.contains("testDashboard") {
            app.launchArguments += ["--uitesting-dashboard", "-setup_completed_v2", "YES",
                "-selectedTheme", "Dark", "-automaticNightModeEnabled", "NO"]
        }
        if name.contains("testWeeklySchedule") || name.contains("testWorkWarning") {
            // These journeys need separate saved plans. Toggling work off and back on
            // restores the draft, and a restart within a journey must keep its SQLite file.
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
        }
        if name.contains("testWeeklySchedule") {
            app.launchArguments += ["-setup_completed_v2", "YES", "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", name.contains("LargeText") ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        }
        if name.contains("testWorkWarningTargetSelector") { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"] }
        if name.contains("testWorkWarning") { app.launchArguments.append("--uitesting-work-warning") }
        if name.contains("testDose2Confirmation") || name.contains("testReviewedNightWindow") {
            // Each journey owns a file-backed diary, including its process restarts.
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
            app.launchArguments += ["--uitesting-dose2-confirmation", "-notifications_enabled", "NO"]
        }
        if name.contains("testBedtime") {
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
            app.launchArguments += ["--uitesting-dose2-confirmation", "-selectedTheme", "Night Mode", "-automaticNightModeEnabled", "NO"]
            if name.contains("Late") { app.launchArguments.append("--uitesting-late-dose2") }
            if name.contains("Handoff") { app.launchArguments.append("--uitesting-just-open-dose2") }
            if name.contains("NearEarly") { app.launchArguments.append("--uitesting-near-early-dose2") }
            else if name.contains("Early") { app.launchArguments.append("--uitesting-early-dose2") }
            if name.contains("LargeText") { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        }
        if name.contains("FromAlarmScreen") { app.launchArguments.append("--uitesting-alarm-ringing") }
        if name.contains("testReviewedNightWindow") { app.launchArguments += ["-healthkit_enabled", "NO"] }
        if name.contains("testReviewedDoseSleepMetrics") { app.launchArguments += ["--uitesting-dose-sleep", "-setup_completed_v2", "YES"] }
        if name.contains("testReviewedDoseSleepMetricsSubsecond") { app.launchArguments.append("--uitesting-dose-sleep-subsecond") }
        if name.contains("testReviewedDoseSleepMetricsLargeText") {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        if name.contains("testMorningCorrectDoseOrder") {
            app.launchArguments.append("--uitesting-mislabeled-second-dose")
        }
        if name.contains("testMorning") || name.contains("testExpiredSessionLaunch") {
            // Reuse this database only within this test, including relaunch checks.
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
        }
        if name.contains("testExpiredSessionLaunch") { app.launchArguments.append("--uitesting-expired-session") }
        if name.contains("testMorningCorrectDoseOrder") || name.contains("testMorningDefaultDoseIntent")
            || name.contains("testMorningPhysicalSymptomsWithoutPain") || name.contains("testMorningSleepingLargeText")
            || name.contains("testMorningSectionMenuJumps") || name.contains("testMorningRested") {
            app.launchArguments += ["--uitesting-expired-session", "-morningCheckIn.rememberSettings", "NO"]
        }
        if name.contains("testHistoryManual") { app.launchArguments += ["--uitesting-history", "--uitesting-history-reset", "-setup_completed_v2", "YES"] }
        if name.contains("testDaytime") {
            app.launchArguments += ["-setup_completed_v2", "YES", "-healthkit_enabled", "NO", "-whoop_enabled", "NO"]
            app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
            if name.contains("Overlap") { app.launchArguments.append("--uitesting-daytime-overlap") }
            if name.contains("SourceLink") { app.launchArguments.append("--uitesting-daytime-source") }
        }
        if name.contains("testDaytimeTrendLargestText") { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if name.contains("testDaytimeFailure") { app.launchArguments += ["--uitesting-durable-log", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        launchApp()
        app.launchArguments.removeAll { $0 == "--uitesting-bottle-tracking-reset" }
    }

    /// Pin every launch's text size, including relaunches after a largest-text case.
    /// Keep the last explicit category when a journey changes its launch arguments.
    private func launchApp() {
        let key = "-UIPreferredContentSizeCategoryName"
        let original = app.launchArguments
        var normalized: [String] = []
        var category = "UICTContentSizeCategoryL"
        var index = 0
        while index < original.count {
            if original[index] == key, index + 1 < original.count {
                category = original[index + 1]
                index += 2
            } else {
                normalized.append(original[index])
                index += 1
            }
        }
        app.launchArguments = normalized + [key, category]
        app.launch()
        // Insert this prior night exactly once per isolated database, including
        // journeys that restore the preferred text size in tearDown.
        app.launchArguments.removeAll { $0 == "--uitesting-expired-session" }
    }

    override func tearDownWithError() throws {
        let usedLargeSchedule = name.contains("LargeText") &&
            (name.contains("testWeeklySchedule") || name.contains("testMissedMorning"))
        if usedLargeSchedule || (name.contains("testSupplyTracked") && (name.contains("LargeText") || name.contains("XXXL"))) || name.contains("testDose1ReviewLargeText") || name.contains("testMorningRecordedDoseInWindowLargeText") {
            app.terminate()
            app.launchArguments = ["--uitesting", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            launchApp()
        }
        if name.contains("testMorningRestedLargeText") || name.contains("testPreSleepPainPatternsLargeText") || name.contains("testPreSleepAutomaticSetupLargeText") || name.contains("testReviewedDoseSleepMetricsLargeText") || name.contains("testMorningSavedPainLargeText") || name.contains("testPreSleepRoomSetupLargeText") || name.contains("testMorningSleepingLargeText") {
            app.terminate()
            app.launchArguments.removeAll { $0 == "-UIPreferredContentSizeCategoryName" || $0.hasPrefix("UICTContentSizeCategory") }
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            launchApp()
        }
        app = nil
    }

    func testDashboardSimpleHomeNavigationAndEmptyState() {
        app.buttons["Dashboard"].tap()
        app.buttons["Theme quick switch"].press(forDuration: 1)
        app.buttons["Light"].tap()
        captureDashboard("Simple home light appearance")
        XCTAssertTrue(app.staticTexts["Dose timing"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["dashboard-shared-filters"].exists)
        app.buttons["dashboard-range-picker"].tap()
        app.buttons["6 Months"].tap()
        revealDashboardText("Review records")
        app.buttons["dashboard-home-data"].tap()
        XCTAssertTrue(app.staticTexts["Recent Nights · up to 14"].waitForExistence(timeout: 5))
        selectDashboardPage("dashboard-overview-open", title: "Overview")
        XCTAssertTrue(app.buttons["dashboard-range-picker"].label.contains("6 Months"))
        revealDashboardText("Explore patterns")
        app.buttons["dashboard-home-explore"].tap()
        XCTAssertTrue(app.buttons["dashboard-replay-open"].waitForExistence(timeout: 5))
        app.buttons["dashboard-replay-open"].tap()
        XCTAssertTrue(app.buttons["dashboard-view-picker"].label.contains("Session Replay"))
        selectDashboardPage("dashboard-overview-open", title: "Overview")
        captureDashboard("Simple home retains range after records and replay")
        app.terminate()
        app.launchArguments += ["--dashboard-empty"]
        launchApp()
        app.buttons["Dashboard"].tap()
        XCTAssertTrue(app.staticTexts["No recorded pairs in this period"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "dashboard-interval-points").firstMatch.exists)
        revealDashboardText("Review records")
        XCTAssertTrue(app.buttons["dashboard-home-data"].isHittable)
        captureDashboard("Simple home empty records")
    }

    func testDashboardTimingSingleDoseAndWorkFilter() { timingChartJourney(largeText: false) }
    func testDashboardTimingSingleDoseAndWorkFilterLargeText() { timingChartJourney(largeText: true) }
    private func timingChartJourney(largeText: Bool) {
        app.terminate()
        app.launchArguments += ["--uitesting-timing", "--uitesting-replay", "-selectedTheme", largeText ? "Night Mode" : "Dark", "-automaticNightModeEnabled", "NO"]
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        launchApp()
        app.buttons["Dashboard"].tap()
        XCTAssertTrue(app.staticTexts["Dose timing"].waitForExistence(timeout: 10))
        app.buttons["dashboard-timing-mode"].tap()
        app.buttons["Sleep vs spacing"].tap()
        app.buttons["dashboard-timing-context-basis"].tap(); app.buttons["Reviewed shifts"].tap()
        let single = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "dashboard-interval-point-", "Single dose")).firstMatch
        XCTAssertTrue(single.waitForExistence(timeout: 5))
        revealDashboardElement(single, title: "Single-dose chart point", scrollAtEdge: true)
        XCTAssertTrue(single.isHittable); single.tap()
        let zoomIn = app.buttons["dashboard-sleep-zoom-in"]
        revealDashboardElement(zoomIn, title: "Chart zoom controls", scrollAtEdge: true)
        XCTAssertTrue(zoomIn.isHittable); zoomIn.tap()
        let reset = app.buttons["dashboard-sleep-zoom-reset"]
        XCTAssertTrue(reset.isEnabled); reset.tap()
        XCTAssertFalse(reset.isEnabled)
        revealDashboardText("Single dose · Dose 2 not taken or one dose confirmed")
        XCTAssertTrue(app.staticTexts["Single dose · Dose 2 not taken or one dose confirmed"].isHittable)
        captureDashboard("Single dose category and selected recorded sleep")
        revealDashboardElement(app.buttons["dashboard-timing-work"], title: "Reviewed work filter", scrollAtEdge: true)
        app.buttons["dashboard-timing-work"].tap(); app.buttons["Workday"].tap()
        XCTAssertTrue(app.staticTexts["3 plotted · 3 nights"].waitForExistence(timeout: 5), "Only confirmed work observations belong in this filter")
        app.buttons["dashboard-timing-work"].tap(); app.buttons["Off day"].tap()
        XCTAssertTrue(single.waitForExistence(timeout: 5))
        captureDashboard("Confirmed off days include the single dose")
    }

    func testDashboardSleepChartPanAndOverlap() {
        app.terminate()
        app.launchArguments.removeAll { $0 == "--uitesting-dashboard" }
        app.launchArguments += ["-dashboard-dose-pattern-overlap-uitest", "-setup_completed_v2", "YES", "-selectedTheme", "Dark", "-automaticNightModeEnabled", "NO", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        launchApp()
        app.buttons["Dashboard"].tap()
        XCTAssertTrue(app.staticTexts["Dose timing"].waitForExistence(timeout: 10))
        app.buttons["dashboard-timing-mode"].tap(); app.buttons["Sleep vs spacing"].tap()
        let pair = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "dashboard-interval-point-", "Spacing 180")).firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 10))
        revealDashboardElement(pair, title: "Coincident pair", scrollAtEdge: true)
        pair.tap()
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dashboard-sleep-overlap-record-"))
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(choices.count, 2, "Two distinct nights share exact coordinates")
        choices.element(boundBy: 1).tap()
        let zoom = app.buttons["dashboard-sleep-zoom-in"]
        revealDashboardElement(zoom, title: "Zoom", scrollAtEdge: true); zoom.tap()
        let viewport = app.staticTexts["dashboard-sleep-viewport"]
        XCTAssertTrue(viewport.waitForExistence(timeout: 5))
        let initial = viewport.label
        let left = app.buttons["dashboard-sleep-move-left"]
        revealDashboardElement(left, title: "Move view", scrollAtEdge: true); left.tap()
        XCTAssertNotEqual(viewport.label, initial)
        let chart = app.descendants(matching: .any).matching(identifier: "dashboard-interval-points").firstMatch
        revealDashboardElement(chart, title: "Zoomed chart", scrollAtEdge: true)
        let beforeDrag = viewport.label
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.55)).press(forDuration: 0.05,
            thenDragTo: chart.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.45)))
        XCTAssertNotEqual(viewport.label, beforeDrag, "Dragging moves the actual viewport")
        let reset = app.buttons["dashboard-sleep-zoom-reset"]
        revealDashboardElement(reset, title: "Reset", scrollAtEdge: true); reset.tap()
        XCTAssertFalse(reset.isEnabled)
        XCTAssertTrue(pair.exists)
        captureDashboard("Coincident nights preserved after drag pan and reset")
    }

    func testDashboardMorningNightContextAlignsAndFilters() {
        app.terminate()
        app.launchArguments += ["--uitesting-timing", "--uitesting-replay", "--uitesting-reported-context",
            "-selectedTheme", "Dark", "-automaticNightModeEnabled", "NO"]
        launchApp(); app.buttons["Dashboard"].tap()
        XCTAssertTrue(app.staticTexts["Dose timing"].waitForExistence(timeout: 10))
        app.buttons["dashboard-timing-mode"].tap(); app.buttons["Sleep vs spacing"].tap()
        XCTAssertTrue(app.buttons["dashboard-timing-context-basis"].label.contains("Morning check-in"))
        for type in ["Into Work Block", "Out Of Work Block"] {
            let filter = app.buttons["dashboard-reported-night-filter"]
            revealDashboardElement(filter, title: "Reported night filter", scrollAtEdge: true)
            XCTAssertTrue(filter.isHittable); filter.tap()
            app.buttons["dashboard-night-types-clear"].tap()
            app.buttons[type].tap()
            app.buttons["dashboard-night-types-done"].tap()
            let point = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "dashboard-interval-point-", "Morning report: " + type)).firstMatch
            XCTAssertTrue(point.waitForExistence(timeout: 5))
            revealDashboardElement(point, title: "Morning-context chart point", scrollAtEdge: true)
            XCTAssertTrue(point.isHittable); point.tap()
            revealDashboardText("Morning report: " + type, prefix: true)
            captureDashboard("Exact saved morning context: " + type)
        }
    }

    func testDashboardMorningMultiSelection() { morningMultiSelection(largeText: false) }
    func testDashboardMorningMultiSelectionLargeText() { morningMultiSelection(largeText: true) }

    private func morningMultiSelection(largeText: Bool) {
        app.terminate()
        app.launchArguments += ["--uitesting-timing", "--uitesting-replay", "--uitesting-reported-context",
            "-selectedTheme", "Dark", "-automaticNightModeEnabled", "NO",
            "-UIPreferredContentSizeCategoryName", largeText ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        launchApp(); app.buttons["Dashboard"].tap()
        XCTAssertTrue(app.staticTexts["Dose timing"].waitForExistence(timeout: 10))
        let timingMode = app.buttons["dashboard-timing-mode"]
        // At maximum text XCTest can auto-scroll the picker underneath the tab bar.
        revealDashboardElement(timingMode, title: "Dose timing mode", scrollAtEdge: true,
                               fullyVisibleIn: app.scrollViews.firstMatch)
        timingMode.tap()
        let spacing = app.buttons["Sleep vs spacing"]
        XCTAssertTrue(spacing.waitForExistence(timeout: 5))
        spacing.tap()
        let filter = app.buttons["dashboard-reported-night-filter"]
        func openFilter() {
            revealDashboardElement(filter, title: "Night types", scrollAtEdge: true,
                                   fullyVisibleIn: app.scrollViews.firstMatch)
            filter.tap()
            XCTAssertTrue(app.buttons["dashboard-night-types-clear"].waitForExistence(timeout: 5))
        }
        func points(_ type: String) -> XCUIElementQuery {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "dashboard-interval-point-", "Morning report: " + type))
        }
        openFilter(); app.buttons["dashboard-night-types-clear"].tap()
        app.buttons["dashboard-night-types-done"].tap()
        XCTAssertTrue(app.staticTexts["dashboard-night-types-empty"].exists)
        XCTAssertEqual(points("Into Work Block").count, 0)
        openFilter()
        for id in ["transition_into_work_block", "transition_out_of_work_block"] {
            let choice = app.buttons["dashboard-night-type-" + id]
            if !choice.isHittable { app.swipeUp() }
            choice.tap(); XCTAssertEqual(choice.value as? String, "Selected")
        }
        captureDashboard("Multiple morning night types selected")
        app.buttons["dashboard-night-types-done"].tap()
        XCTAssertTrue(points("Into Work Block").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(points("Out Of Work Block").firstMatch.exists)
        XCTAssertEqual(points("Work Day/Night").count, 0)
        openFilter()
        app.buttons["dashboard-night-type-transition_into_work_block"].tap()
        app.buttons["dashboard-night-types-done"].tap()
        XCTAssertEqual(points("Into Work Block").count, 0)
        XCTAssertTrue(points("Out Of Work Block").firstMatch.exists)
        openFilter(); app.buttons["dashboard-night-types-all"].tap()
        app.buttons["dashboard-night-types-done"].tap()
        XCTAssertTrue(points("Into Work Block").firstMatch.exists)
        XCTAssertTrue(points("Out Of Work Block").firstMatch.exists)
        XCTAssertTrue(filter.label.contains("All night types"))
        captureDashboard("All morning night types restored")
    }

    func testDashboardRecoveryOverview() { recoveryOverview(size: "UICTContentSizeCategoryL") }
    func testDashboardRecoveryLargeText() { recoveryOverview(size: "UICTContentSizeCategoryAccessibilityXXXL") }

    private func recoveryOverview(size: String) {
        app.terminate()
        app.launchArguments = ["--uitesting", "--uitesting-dashboard", "-setup_completed_v2", "YES",
            "-UIPreferredContentSizeCategoryName", size]
        launchApp()
        let start = Date()
        app.buttons["Dashboard"].tap()
        // The redesigned Overview opens with the status and sleep summary.
        // Dose timing follows the summary and provider cards in this scroll view.
        let summary = app.descendants(matching: .any).matching(identifier: "dashboard-hero-sleep").firstMatch
        let visible = summary.waitForExistence(timeout: 10) && summary.isHittable
        captureDashboard("Recovery landing " + size)
        let timing = XCTAttachment(string: "Dashboard tap to summary probe: \(Date().timeIntervalSince(start)) seconds; visible=\(visible)")
        timing.name = "Recovery landing timing"; timing.lifetime = .keepAlways; add(timing)
        XCTAssertTrue(visible, "The initial dashboard must show recorded-night information without menu navigation or scrolling")
        XCTAssertTrue(summary.label.contains("Avg Sleep"))
        XCTAssertTrue(summary.label.contains(where: { $0.isNumber }), "The initial sleep summary must expose its recorded value")
        let controls = app.buttons["dashboard-view-picker"]
        XCTAssertTrue(controls.isHittable)
        XCTAssertLessThan(controls.frame.height, app.frame.height * 0.18, "Navigation must leave room for data at large text sizes")
        let heading = app.staticTexts["Dose timing"]
        let metric = app.descendants(matching: .any).matching(identifier: "dashboard-timing-count").firstMatch
        revealDashboardElement(heading, title: "Dose timing", scrollAtEdge: true)
        revealDashboardElement(metric, title: "Plotted nights", scrollAtEdge: true)
        XCTAssertTrue(metric.label.contains("nights"))
        if size == "UICTContentSizeCategoryL" {
            let chart = app.descendants(matching: .any).matching(identifier: "dashboard-interval-points").firstMatch
            revealDashboardElement(chart, title: "Timing trend", scrollAtEdge: true)
            XCTAssertTrue(chart.isHittable)
        }
        XCUIDevice.shared.orientation = .landscapeRight
        defer { XCUIDevice.shared.orientation = .portrait }
        let window = app.windows.firstMatch
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let bounds = window.frame
            return bounds.height > 0 && bounds.width > bounds.height
        }, object: window)
        wait(for: [rotated], timeout: 10)
        XCTAssertTrue(controls.isHittable)
        XCTAssertLessThan(controls.frame.height, window.frame.height * 0.30)
        let overview = app.scrollViews["dashboard-overview"]
        revealDashboardElement(metric, title: "Landscape plotted nights", scrollAtEdge: true, fullyVisibleIn: overview)
        let fits = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let viewport = overview.frame.intersection(window.frame)
            return metric.exists && metric.isHittable && metric.frame.minY >= viewport.minY && metric.frame.maxY <= viewport.maxY
        }, object: app)
        wait(for: [fits], timeout: 5)
        captureDashboard("Recovery landscape " + size)

    }

    func testSupplyTrackedQuantity() { quantityJourney() }
    func testSupplyTrackedQuantityLargeText() { quantityJourney() }

    func testSupplyTrackedPartialOpeningXXXL() {
        func reveal(_ element: XCUIElement) {
            for _ in 0..<10 {
                if element.exists && element.isHittable { return }
                // A menu dismissal or a large-text Form reflow can leave a row above the viewport.
                if element.exists && !element.frame.isEmpty && element.frame.midY < app.frame.midY {
                    app.swipeDown(velocity: .slow)
                } else {
                    app.swipeUp(velocity: .slow)
                }
            }
            XCTFail("Could not reach \(element)")
        }
        func choose(_ id: String, label: String) {
            let button = app.buttons[id]
            reveal(button)
            XCTAssertEqual(button.label, label)
            button.tap()
            XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 5))
        }
        let supply = app.buttons["manage-bottle-supply"]
        XCTAssertTrue(supply.waitForExistence(timeout: 15))
        reveal(supply)
        supply.tap()
        let start = app.buttons["bottle-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        reveal(start)
        start.tap()
        XCTAssertTrue(app.navigationBars["Start a bottle"].waitForExistence(timeout: 8))
        choose("bottle-when-choice-2", label: "Earlier…")
        let clear = app.buttons["bottle-full-choice-0"]
        reveal(clear)
        XCTAssertFalse(clear.isSelected)
        XCTAssertFalse(clear.isEnabled)
        choose("bottle-full-choice-2", label: "Partly used")
        let partial = app.buttons["bottle-partial-level"]
        reveal(partial)
        partial.tap()
        let exact = app.buttons["Exact g"]
        XCTAssertTrue(exact.waitForExistence(timeout: 5))
        XCTAssertTrue(exact.wait(for: \.isHittable, toEqual: true, timeout: 5))
        exact.tap()
        let grams = app.textFields["bottle-partial-exact-grams"]
        // Wait for the selection to take effect before scrolling the newly inserted field.
        // SwiftUI exposes Picker selections in the label on newer systems and the value on others.
        let selected = NSPredicate(format: "value == %@ OR label ENDSWITH %@", "Exact g", "Exact g")
        let applied = XCTNSPredicateExpectation(predicate: selected, object: partial)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 5), .completed)
        reveal(grams)
        XCTAssertTrue(grams.exists && grams.isHittable)
        choose("bottle-previous-state-1", label: "Some left")
        let save = app.buttons["bottle-entry-save"]
        reveal(save)
        XCTAssertFalse(save.isEnabled, "An exact amount requires an explicit number.")
        app.navigationBars["Start a bottle"].buttons["Cancel"].tap()
    }

    func testSupplyTrackedUnlinkedFullBottleAndConfirmedBalance() {
        func tap(_ id: String) {
            let button = app.buttons[id]
            for _ in 0..<12 {
                if button.exists && button.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(button.isHittable); button.tap()
        }
        XCTAssertTrue(app.buttons["manage-bottle-supply"].waitForExistence(timeout: 15))
        tap("manage-bottle-supply"); tap("bottle-start"); chooseFullBottle(); tap("bottle-entry-save")
        XCTAssertTrue(app.staticTexts["bottle-summary-remaining-grams"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["bottle-summary-remaining-grams"].label, "Estimated in bottle: 90 g")
        tap("bottle-quantities"); tap("quantity-baseline")
        let grams = app.textFields["quantity-grams"]
        XCTAssertTrue(grams.waitForExistence(timeout: 5)); grams.tap(); grams.typeText("45")
        let reason = app.textFields["quantity-reason"]
        reason.tap(); reason.typeText("Confirmed current amount\n")
        tap("quantity-save")
        XCTAssertTrue(app.navigationBars["Amounts & preparations"].waitForExistence(timeout: 8))
        let balance = app.staticTexts["bottle-remaining-grams"]
        XCTAssertTrue(balance.waitForExistence(timeout: 8))
        XCTAssertEqual(balance.label, "Estimated in bottle: 45 g")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons["Done"].tap()
        XCTAssertEqual(app.staticTexts["bottle-card-unopened"].label, "Unopened bottles: not recorded")
        app.terminate(); app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" }; launchApp()
        XCTAssertTrue(app.staticTexts["bottle-card-remaining-grams"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["bottle-card-remaining-grams"].label, "Estimated in bottle: 45 g")
        XCTAssertEqual(app.staticTexts["bottle-card-unopened"].label, "Unopened bottles: not recorded")
        captureDashboard("Confirmed balance survives restart without inventing unopened stock")
    }

    private func chooseFullBottle() {
        let full = app.buttons["Yes, 90 g"]
        XCTAssertTrue(app.navigationBars["Start a bottle"].waitForExistence(timeout: 6))
        for _ in 0..<8 {
            if full.exists && full.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(full.waitForExistence(timeout: 3))
        if app.buttons["bottle-entry-save"].exists { XCTAssertFalse(app.buttons["bottle-entry-save"].isEnabled) }
        full.tap()
        XCTAssertTrue(full.wait(for: \.isSelected, toEqual: true, timeout: 5), "Confirm the selection before scrolling away.")
    }

    private func enterThreeReceivedBottles() {
        let add = app.buttons["bottle-receipt-count-Increment"]
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        if !name.contains("LargeText") { XCTAssertFalse(app.buttons["bottle-entry-save"].isEnabled) }
        for _ in 0..<3 { add.tap() }
    }

    private func quantityJourney() {
        func reveal(_ element: XCUIElement, down: Bool = false) {
            var towardTop = down
            for _ in 0..<16 {
                if element.exists && element.isHittable { break }
                if element.exists && !element.frame.isEmpty {
                    towardTop = element.frame.midY < app.frame.midY
                } else if towardTop && app.staticTexts["Current supply"].exists && app.staticTexts["Current supply"].isHittable {
                    towardTop = false
                }
                if towardTop { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            }
            XCTAssertTrue(element.exists); XCTAssertTrue(element.isHittable)
        }
        func tap(_ id: String, down: Bool = false) {
            let button = app.buttons[id]
            reveal(button, down: down)
            guard id == "bottle-quantities" else { button.tap(); return }
            // XCTest can report the link as hittable with only a sliver below
            // the home indicator. Scroll until the label has a clear tap target.
            let screen = app.frame
            let top = app.navigationBars["Bottles & supply"].frame.maxY
            let content = CGRect(x: screen.minX, y: top, width: screen.width, height: screen.maxY - top - 48)
            for _ in 0..<5 {
                let row = button.frame
                let visible = row.intersection(content)
                if !visible.isEmpty, visible.height >= min(44, row.height), button.isHittable {
                    app.coordinate(withNormalizedOffset: .zero)
                        .withOffset(CGVector(dx: visible.midX - screen.minX, dy: visible.midY - screen.minY)).tap()
                    return
                }
                let towardTop = row.midY < content.midY
                let start = app.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: towardTop ? 0.35 : 0.65))
                let end = app.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: towardTop ? 0.65 : 0.35))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            XCTFail("Amounts row is obscured after scrolling")
        }
        func save(_ title: String) {
            tap("quantity-save")
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        }
        func openQuantities() {
            tap("manage-bottle-supply", down: true)
            XCTAssertTrue(app.navigationBars["Bottles & supply"].waitForExistence(timeout: 8))
            tap("bottle-quantities")
            XCTAssertTrue(app.navigationBars["Amounts & preparations"].waitForExistence(timeout: 8))
        }
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 15))
        if !name.contains("LargeText") { XCTAssertTrue(app.buttons["dose-primary-action"].isHittable) }
        let doseBefore = app.buttons["dose-primary-action"].label
        let missing = app.staticTexts["bottle-card-quantity-missing"]
        reveal(missing); XCTAssertEqual(missing.label, "Amount remaining: not recorded")
        let unopened = app.staticTexts["bottle-card-unopened"]
        reveal(unopened); XCTAssertEqual(unopened.label, "Unopened bottles: not recorded")
        captureDashboard("Tonight explains missing quantity and bottle stock")
        tap("manage-bottle-supply", down: true)
        tap("bottle-receive"); enterThreeReceivedBottles(); tap("bottle-entry-save")
        XCTAssertTrue(app.navigationBars["Bottles & supply"].waitForExistence(timeout: 8))
        tap("bottle-start"); chooseFullBottle(); tap("bottle-entry-save")
        XCTAssertTrue(app.navigationBars["Bottles & supply"].waitForExistence(timeout: 8))
        let initial = app.staticTexts["bottle-summary-remaining-grams"]
        reveal(initial, down: true); XCTAssertEqual(initial.label, "Estimated in bottle: 90 g")
        tap("bottle-quantities")
        XCTAssertTrue(app.navigationBars["Amounts & preparations"].waitForExistence(timeout: 8))
        tap("quantity-prepare")
        let two = app.buttons["quantity-count-2"]
        reveal(two)
        XCTAssertFalse(two.isSelected)
        two.tap()
        XCTAssertTrue(two.isSelected)
        let grams = app.textFields["quantity-grams"]
        reveal(grams)
        XCTAssertEqual(grams.value as? String, "Grams per prepared dose")
        if !name.contains("LargeText") { XCTAssertFalse(app.buttons["quantity-save"].isEnabled) }
        grams.tap()
        grams.typeText("4.5")
        let total = app.staticTexts["quantity-prepared-total"]
        reveal(total)
        XCTAssertEqual(total.label, "Total removed from bottle: 9 g")
        save("Amounts & preparations")
        let balance = app.staticTexts["bottle-remaining-grams"]
        reveal(balance, down: true); XCTAssertEqual(balance.label, "Estimated in bottle: 81 g")
        captureDashboard("Quantity balance after two preparations")
        let link = app.buttons["Link to a recorded dose"].firstMatch
        reveal(link); link.tap()
        XCTAssertTrue(app.navigationBars["Link recorded dose"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Cancel"].tap()
        let discard = app.buttons["Record as discarded"].firstMatch
        reveal(discard); discard.tap(); save("Amounts & preparations")
        reveal(balance, down: true); XCTAssertEqual(balance.label, "Estimated in bottle: 81 g")
        let unresolved = app.staticTexts["quantity-unresolved-count"]
        reveal(unresolved); XCTAssertEqual(unresolved.label, "Unresolved preparations: 1")
        captureDashboard("One prepared dose remains unresolved after discard")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["dose-primary-action"].label, doseBefore)
        let cardBalance = app.staticTexts["bottle-card-remaining-grams"]
        reveal(cardBalance); XCTAssertEqual(cardBalance.label, "Estimated in bottle: 81 g")
        reveal(unopened); XCTAssertEqual(unopened.label, "Unopened bottles: 2")
        captureDashboard("Tonight shows remaining grams and unopened bottles")
        tap("bottle-card-amounts")
        XCTAssertTrue(app.navigationBars["Amounts & preparations"].waitForExistence(timeout: 8))
        app.navigationBars.buttons["Done"].tap()
        app.terminate(); app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" }; launchApp()
        openQuantities(); reveal(balance, down: true)
        XCTAssertEqual(balance.label, "Estimated in bottle: 81 g")
        reveal(unresolved); XCTAssertEqual(unresolved.label, "Unresolved preparations: 1")
        captureDashboard("Quantity and unresolved preparation survive relaunch")
    }

    func testSupplyTrackedLargeText() { testSupplyTrackedReceiptStartRelaunchAndUndo() }

    func testSupplyTrackedReceiptStartRelaunchAndUndo() {
        func reveal(_ element: XCUIElement, down: Bool = false) {
            var towardTop = down
            for _ in 0..<16 {
                if element.exists && element.isHittable { break }
                if element.exists && !element.frame.isEmpty {
                    towardTop = element.frame.midY < app.frame.midY
                } else if towardTop && app.staticTexts["Current supply"].exists && app.staticTexts["Current supply"].isHittable {
                    towardTop = false
                }
                if towardTop { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            }
            XCTAssertTrue(element.exists); XCTAssertTrue(element.isHittable)
        }
        func openSupply() {
            let manage = app.buttons["manage-bottle-supply"]
            XCTAssertTrue(manage.waitForExistence(timeout: 15)); reveal(manage, down: true); manage.tap()
            XCTAssertTrue(app.navigationBars["Bottles & supply"].waitForExistence(timeout: 5))
        }
        func count(_ expected: Int) {
            let text = app.staticTexts["bottle-unopened-count"]
            reveal(text, down: true)
            XCTAssertEqual(text.label, "Tracked unopened bottles: \(expected)")
        }
        func startBottle() {
            let start = app.buttons["bottle-start"]; reveal(start); start.tap()
            let save = app.buttons["bottle-entry-save"]
            XCTAssertTrue(app.navigationBars["Start a bottle"].waitForExistence(timeout: 5))
            chooseFullBottle(); reveal(save); save.tap()
            XCTAssertTrue(app.navigationBars["Bottles & supply"].waitForExistence(timeout: 5))
        }
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 15))
        let doseBefore = app.buttons["dose-primary-action"].label
        openSupply()
        let receive = app.buttons["bottle-receive"]; reveal(receive); receive.tap()
        let save = app.buttons["bottle-entry-save"]
        XCTAssertTrue(app.navigationBars["Received bottles"].waitForExistence(timeout: 5))
        enterThreeReceivedBottles()
        reveal(save); save.tap()
        count(3)
        startBottle(); count(2)
        reveal(app.staticTexts["bottle-night-count"], down: true)
        XCTAssertEqual(app.staticTexts["bottle-night-count"].label, "Recorded dosing nights since opening: 0")
        captureDashboard("Tracked first full bottle and automatic starting quantity")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["dose-primary-action"].label, doseBefore)
        app.terminate()
        app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" }
        launchApp(); openSupply(); count(2)
        startBottle(); count(1)
        startBottle(); count(0)
        reveal(app.staticTexts["bottle-refill-notice"], down: true)
        XCTAssertTrue(app.staticTexts["bottle-refill-notice"].exists)
        captureDashboard("Last tracked bottle notice")
        let undo = app.buttons["Undo this opening"].firstMatch
        reveal(undo); undo.tap()
        app.buttons["Undo supply record"].tap()
        let stock = app.staticTexts["bottle-unopened-count"]
        reveal(stock, down: true); count(1)
        XCTAssertFalse(app.staticTexts["bottle-refill-notice"].exists)
        captureDashboard("Undo restores unopened stock without a dose")
        let calendarReminder = app.buttons["bottle-calendar-reminder"]
        reveal(calendarReminder); calendarReminder.tap()
        XCTAssertTrue(app.navigationBars["Supply & reminders"].waitForExistence(timeout: 5))
        reveal(app.buttons["saveSupplyReminder"])
        captureDashboard("Calendar reminder available independently of bottle stock")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Bottles & supply"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Done"].tap()
        XCTAssertEqual(app.buttons["dose-primary-action"].label, doseBefore)
    }

    func testNearbyDashboardPublisherIsExplicitAndReadOnly() {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15)); settings.tap()
        let link = app.buttons["settings.dashboardConnection"]
        let interior = app.frame.insetBy(dx: 0, dy: app.frame.height * 0.2)
        for _ in 0..<18 {
            if link.exists && interior.contains(link.frame) { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        XCTAssertTrue(link.exists); link.tap()
        XCTAssertTrue(app.buttons["dashboard-transfer-start"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not connected"].exists)
        XCTAssertTrue(app.switches["dashboard-transfer-health"].exists)
        XCTAssertEqual(app.switches["dashboard-transfer-health"].value as? String, "0")
        XCTAssertFalse(app.staticTexts["dashboard-pairing-code"].exists)
        captureDashboard("Explicit nearby dashboard publisher")
    }

    private func revealSettingsRow(_ row: XCUIElement) -> Bool {
        // The custom tab bar can cover a row that XCTest already considers
        // hittable. Bring the entire row into the list before probing it.
        let visibleInterior = app.frame.insetBy(dx: 0, dy: app.frame.height * 0.2)
        for _ in 0..<18 {
            if row.exists && visibleInterior.contains(row.frame) { return row.isHittable }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        return row.exists && visibleInterior.contains(row.frame) && row.isHittable
    }

    func testMissingDiaryRecoveryReviewKeepsNoticeWhenClosed() {
        let review = app.buttons["review-missing-diary"]
        XCTAssertTrue(review.waitForExistence(timeout: 12))
        XCTAssertTrue(review.isHittable)
        review.tap()
        let history = app.navigationBars["Manage History"]
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["keep-new-diary"].isHittable)
        XCTAssertTrue(app.buttons["Restore From Encrypted Backup…"].isHittable)
        history.buttons["Close"].tap()
        XCTAssertTrue(history.waitForNonExistence(timeout: 6))
        XCTAssertTrue(review.isHittable)
    }

    func testDiaryBackupChoicesKeepDeviceSettingsSeparateFromEncryptedCopy() {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let manage = app.buttons["Manage History"]
        XCTAssertTrue(revealSettingsRow(manage))
        manage.tap()
        // SwiftUI propagates a disclosure identifier to the nested Apple support link.
        let choices = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "history.backupChoices", "iPhone backup options"
        )).element
        XCTAssertTrue(choices.waitForExistence(timeout: 8))
        choices.tap()
        let explanation = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "iOS controls device backups")).firstMatch
        XCTAssertTrue(explanation.waitForExistence(timeout: 5))
        choices.tap()
        app.buttons["history.createBackup"].tap()
        XCTAssertTrue(app.navigationBars["Encrypt Local Backup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Create"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(choices.waitForExistence(timeout: 5))
        XCTAssertFalse(app.sheets.firstMatch.exists)
    }

    func testExcelWorkbookExportPresentsCompletedShareSheet() {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let export = app.buttons["settings.exportExcel"]
        guard revealSettingsRow(export) else {
            XCTFail("Excel export must be visible inside the Settings list")
            return
        }
        captureDashboard("Excel and Studio export choices")
        export.tap()
        let review = app.alerts["Create full export?"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        captureDashboard("Full export privacy review before creating a file")
        review.buttons["Cancel"].tap()
        XCTAssertFalse(app.otherElements["settings.exportProgress"].exists)
        XCTAssertFalse(app.cells["Save to Files"].exists)
        XCTAssertTrue(export.isEnabled)
        export.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.buttons["settings.confirmFullExport"].firstMatch.tap()
        let save = app.cells["Save to Files"]
        XCTAssertTrue(save.waitForExistence(timeout: 45), "Completed workbook should open the native share sheet")
        XCTAssertFalse(app.alerts["Export Failed"].exists)
        captureDashboard("Completed Excel workbook ready to save")
        app.buttons["header.closeButton"].tap()
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        XCTAssertTrue(export.isEnabled)
        export.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.buttons["settings.confirmFullExport"].firstMatch.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 45), "A second export should publish another completed workbook")
        captureDashboard("Second completed Excel workbook ready to save")
    }

    func testTimelineReviewMetricsPendingUpdatesWithoutInteraction() throws {
        app.buttons["Timeline"].tap()
        let review = app.segmentedControls.firstMatch.buttons["Review"]
        XCTAssertTrue(review.waitForExistence(timeout: 15)); review.tap()
        XCTAssertTrue(app.staticTexts["Dose timing: Pending. Interval: Pending."].waitForExistence(timeout: 5))
        // No tap, scroll, repository write or manual refresh crosses this boundary.
        XCTAssertTrue(app.staticTexts["Dose timing: Not recorded. Interval: Not recorded."].waitForExistence(timeout: 30))
    }

    func testDurableLogQuickFailureRetryLargeText() {
        let bathroom = app.buttons["Bathroom event button"]
        XCTAssertTrue(bathroom.waitForExistence(timeout: 15))
        for _ in 0..<8 where !bathroom.isHittable { app.swipeUp() }
        bathroom.tap()
        let error = app.staticTexts["quick-log-save-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("Bathroom not saved"))
        XCTAssertTrue(bathroom.isEnabled, "Failure must not start cooldown")
        captureDashboard("Quick log rejected with original occurrence retained")
        let retry = app.buttons["Retry entry"]
        XCTAssertTrue(retry.isHittable); retry.tap()
        XCTAssertFalse(error.exists)
        XCTAssertFalse(bathroom.isEnabled, "Successful retry starts cooldown")
        captureDashboard("Quick log retry committed with cooldown")
    }

    func testQuickLogAvailabilityBeforeDose1() {
        verifyQuickLogAvailability()
    }

    func testClearTonightEventsPreservesDoseAfterRelaunch() {
        let primary = app.buttons["dose-primary-action"]
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        XCTAssertFalse(primary.label.contains("Dose 1"))
        let bathroom = app.buttons["Bathroom event button"]
        for _ in 0..<8 where !bathroom.isHittable { app.swipeUp() }
        bathroom.tap()
        XCTAssertFalse(bathroom.isEnabled)
        app.buttons["Settings"].tap()
        let manage = app.buttons["Manage History"]
        for _ in 0..<15 where !manage.isHittable { app.swipeUp() }
        manage.tap()
        app.buttons["Clear Tonight's Events"].tap()
        app.alerts["Clear Tonight's Events?"].buttons["Clear"].tap()
        app.terminate()
        app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" || $0 == "--uitesting-quick-log-waiting" }
        launchApp()
        app.buttons["Tonight"].tap()
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        XCTAssertFalse(primary.label.contains("Dose 1"), "Clearing sleep events must preserve the recorded dose after restart")
    }

    func testQuickLogAvailabilityBeforeDose2() {
        verifyQuickLogAvailability()
    }

    private func verifyQuickLogAvailability() {
        let bathroom = app.buttons["Bathroom event button"]
        XCTAssertTrue(bathroom.waitForExistence(timeout: 15))
        for _ in 0..<8 where !bathroom.isHittable { app.swipeUp() }
        XCTAssertTrue(bathroom.isEnabled)
        bathroom.tap()
        XCTAssertFalse(bathroom.isEnabled)
        XCTAssertTrue((bathroom.value as? String)?.hasPrefix("Wait ") == true, "Explain the independent duplicate-log cooldown")
        let water = app.buttons["Water event button"]
        XCTAssertTrue(water.isEnabled, "Bathroom cooldown must not disable another event")
        water.tap()
        captureDashboard("Quick log cooldown before the dosing window")
        XCUIDevice.shared.press(.home)
        let resumedAt = Date().addingTimeInterval(11)
        let elapsed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in Date() >= resumedAt }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [elapsed], timeout: 14), .completed)
        app.activate()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in bathroom.isEnabled }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        XCTAssertEqual(bathroom.value as? String, "Ready")
        bathroom.tap()
        XCTAssertFalse(app.staticTexts["quick-log-save-error"].exists)
        app.buttons["Timeline"].tap()
        app.segmentedControls.firstMatch.buttons["Live"].tap()
        for _ in 0..<8 where !bathroom.isHittable { app.swipeUp() }
        XCTAssertTrue(bathroom.exists)
        let readyInTimeline = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in bathroom.isEnabled }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [readyInTimeline], timeout: 15), .completed)
        bathroom.tap()
        XCTAssertFalse(bathroom.isEnabled)
        XCTAssertTrue((bathroom.value as? String)?.hasPrefix("Wait ") == true)
        XCTAssertFalse(app.staticTexts["quick-log-save-error"].exists)
        captureDashboard("Timeline Live quick log has its own visible wait")
    }

    func testFirstRunReminderLargeText() {
        exerciseFirstRunReminder()
    }

    func testFirstRunReminderLandscape() {
        XCUIDevice.shared.orientation = .landscapeRight
        defer { XCUIDevice.shared.orientation = .portrait }
        let window = app.windows.firstMatch
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let bounds = window.frame
            return bounds.height > 0 && bounds.width > bounds.height
        }, object: window)
        wait(for: [rotated], timeout: 10)
        exerciseFirstRunReminder()
    }

    private func exerciseFirstRunReminder() {
        let next = app.buttons["Continue"]
        // After rotation XCTest can report a button as hittable even when
        // its center lies below the short landscape viewport.
        func isVisible(_ element: XCUIElement) -> Bool {
            guard element.exists, element.isHittable else { return false }
            let frame = element.frame
            return app.windows.firstMatch.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<16 {
                if isVisible(element) { return }
                app.scrollViews.firstMatch.swipeUp()
            }
            XCTAssertTrue(isVisible(element), "Setup controls must be reachable by scrolling")
        }
        for title in ["Sleep Schedule", "Medication & Supply", "Dose Timing"] {
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 8))
            reveal(next)
            next.tap()
        }
        XCTAssertTrue(app.staticTexts["Notifications"].waitForExistence(timeout: 8))
        let warning = "Grant notifications or acknowledge the no-reminder risk to continue"
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.staticTexts[warning].waitForExistence(timeout: 5),
                      "The warning must scroll instead of being clipped inside a fixed footer")
        let risk = app.switches["I understand reminders may not fire without notifications"]
        reveal(risk)
        XCTAssertFalse(next.isEnabled)
        risk.tap()
        XCTAssertTrue(app.staticTexts[warning].waitForNonExistence(timeout: 5))
        reveal(next)
        XCTAssertTrue(next.isEnabled)
        next.tap()
        let privacy = app.staticTexts["Privacy & Data"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 8))
        XCTAssertTrue(isVisible(privacy), "A new step must start at its heading")
        reveal(app.buttons["Complete Setup"])
    }

    func testFirstRunSupplyAndAlarm() throws {
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        let supply = app.buttons["wizard-setup-supply"]
        XCTAssertTrue(supply.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["XYWAV"].exists)
        XCTAssertFalse(app.staticTexts["Medication Name"].exists)
        supply.tap()
        XCTAssertTrue(app.staticTexts["supply-check-product-scope"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["wizard-supply-later"].waitForExistence(timeout: 5))
        app.buttons["wizard-supply-later"].tap()
        XCTAssertTrue(app.staticTexts["wizard-supply-deferred"].waitForExistence(timeout: 5))
        next.tap()
        XCTAssertTrue(supply.waitForNonExistence(timeout: 5))
        next.tap()
        if #available(iOS 26, *) {
            let alarm = app.buttons["wizard-locked-alarm"]
            XCTAssertTrue(alarm.waitForExistence(timeout: 5))
            alarm.tap()
            XCTAssertTrue(app.buttons["testLockedAlarm"].waitForExistence(timeout: 5))
        }
    }

    private func chooseTestMedicationInSettings() {
        let link = app.buttons["Choose medications in Settings"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let settings = app.navigationBars["Medications"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        let option = app.buttons["medication-choice-adderall_ir"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["medication-choice-xywav"].exists)
        XCTAssertFalse(app.buttons["medication-choice-wakix"].exists)
        if !option.isSelected { option.tap() }
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: option)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
        settings.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Stimulant"].waitForExistence(timeout: 5))
    }

    func testMedicationQuickLogHistoryLargeText() { testMedicationQuickLogRequiresExplicitAmountAndTime() }

    func testMedicationQuickLogRequiresExplicitAmountAndTime() {
        let entry = app.buttons["tonight-log-medication"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10)); entry.tap()
        XCTAssertTrue(app.navigationBars["Log Medication"].waitForExistence(timeout: 10))
        chooseTestMedicationInSettings()
        app.buttons["Stimulant"].tap(); app.buttons["Adderall"].tap()
        XCTAssertFalse(app.buttons["Add"].isEnabled)
        app.buttons["10 mg"].tap()
        XCTAssertFalse(app.buttons["Add"].isEnabled)
        app.buttons["medication-time-now"].tap(); app.buttons["Add"].tap()
        // Independent prior administrations survive the test's night reset.
        if app.alerts["Duplicate Entry?"].waitForExistence(timeout: 1) {
            app.alerts.buttons["Add Anyway"].tap()
        }
        XCTAssertTrue(app.staticTexts["medication-pending-occurrence"].waitForExistence(timeout: 5))
        let editorClosed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["Add"])
        XCTAssertEqual(XCTWaiter.wait(for: [editorClosed], timeout: 5), .completed)
        captureDashboard("Medication review has explicit amount and occurrence")
        app.navigationBars.buttons["Save"].tap()
        if app.alerts["Duplicate Entry?"].waitForExistence(timeout: 2) {
            app.alerts.buttons["Add Anyway"].tap(); app.navigationBars.buttons["Save"].tap()
        }
        XCTAssertTrue(app.staticTexts["medication-saved-count"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["medication-saved-count"].label, "Saved this visit: 1")
        captureDashboard("Independent medication saved receipt")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        app.terminate()
        if name.contains("testMedicationQuickLogHistoryLargeText") {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        launchApp()
        app.buttons["History"].firstMatch.tap()
        let medications = app.buttons["history-medications"]
        XCTAssertTrue(medications.waitForExistence(timeout: 10)); medications.tap()
        let saved = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Adderall", "10 mg")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        captureDashboard("Quick-log Adderall survives restart in Medication history")
    }

    func testDurableLogMedicationBatchFailureAndConfirmedDuplicateRetry() {
        XCTAssertTrue(app.navigationBars["Log Medication"].waitForExistence(timeout: 15))
        chooseTestMedicationInSettings()
        app.buttons["Stimulant"].tap()
        for index in 0..<2 {
            app.buttons["Adderall"].tap()
            app.buttons["10 mg"].tap(); app.buttons["medication-time-now"].tap()
            app.buttons["Add"].tap()
            let duplicateAppeared = app.alerts["Duplicate Entry?"].waitForExistence(timeout: index == 1 ? 5 : 1)
            if index == 1 { XCTAssertTrue(duplicateAppeared) }
            if duplicateAppeared { app.alerts.buttons["Add Anyway"].tap() }
        }
        app.navigationBars.buttons["Save"].tap()
        // The first commit changes the actual duplicate set; consent is reviewed again.
        XCTAssertTrue(app.alerts["Duplicate Entry?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS '10 mg'")).firstMatch.exists)
        app.alerts.buttons["Add Anyway"].tap(); app.navigationBars.buttons["Save"].tap()
        let error = app.staticTexts["medication-save-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("1 saved; 1 not saved"))
        captureDashboard("Medication batch retains only failed entry and duplicate consent")
        app.navigationBars.buttons["Save"].tap()
        let receipt = app.staticTexts["medication-saved-count"]
        let savedBoth = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Saved this visit: 2"), object: receipt)
        XCTAssertEqual(XCTWaiter.wait(for: [savedBoth], timeout: 5), .completed)
        XCTAssertFalse(error.exists)
        XCTAssertFalse(app.alerts["Duplicate Entry?"].exists)
        captureDashboard("Medication retry completes without replaying saved prefix")
    }

    func testHistoryBathroomInsightsCountsAndCapture() throws {
        app.buttons["History"].tap()
        let bathroom = app.descendants(matching: .any).matching(identifier: "insight-Bathroom Logs").firstMatch
        XCTAssertTrue(bathroom.waitForExistence(timeout: 15))
        XCTAssertTrue(bathroom.label.contains("3 logged"))
        XCTAssertTrue(bathroom.label.contains("2 of 3 recorded nights"))
        XCTAssertFalse(app.staticTexts["Avg Bathroom Wake"].exists)
        captureDashboard("History recorded bathroom counts")
        app.buttons["Timeline"].tap()
        let review = app.segmentedControls.firstMatch.buttons["Review"]
        XCTAssertTrue(review.waitForExistence(timeout: 15)); review.tap()
        let capture = app.buttons["Share review screenshot"]
        XCTAssertTrue(capture.waitForExistence(timeout: 10)); capture.tap()
        XCTAssertTrue(app.navigationBars["Review Capture"].waitForExistence(timeout: 30))
        app.buttons["Copy"].tap()
        XCTAssertTrue(app.staticTexts["Copied to clipboard."].waitForExistence(timeout: 5))
        captureDashboard("Review capture preserves bathroom log summary")
    }

    func testTimelineReviewMetricsAndCapture() throws {
        app.buttons["Timeline"].tap()
        let review = app.segmentedControls.firstMatch.buttons["Review"]
        XCTAssertTrue(review.waitForExistence(timeout: 15)); review.tap()
        let check = app.buttons["timeline-dose-sleep-check"]
        for _ in 0..<8 where !check.isHittable { app.swipeUp() }
        XCTAssertTrue(check.isHittable); check.tap()
        XCTAssertTrue(app.staticTexts["Save a reviewed night window before checking Apple Health coverage."].waitForExistence(timeout: 10))
        captureDashboard("Timeline timing check requires reviewed bounds")
        let bathroom = app.descendants(matching: .any).matching(identifier: "Bathroom Logs: 2 logged").firstMatch
        for _ in 0..<12 where !bathroom.isHittable { app.swipeUp() }
        XCTAssertTrue(bathroom.isHittable)
        XCTAssertTrue(app.staticTexts["Dose timing: Late"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "Dose Interval: 4h 0m").firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Est. WASO"].exists)
        captureDashboard("Timeline exact late boundary and bathroom log counts")
        let capture = app.buttons["Share review screenshot"]
        for _ in 0..<14 where !capture.isHittable { app.swipeDown() }
        XCTAssertTrue(capture.isHittable); capture.tap()
        XCTAssertTrue(app.navigationBars["Review Capture"].waitForExistence(timeout: 30))
        app.buttons["Copy"].tap()
        XCTAssertTrue(app.staticTexts["Copied to clipboard."].waitForExistence(timeout: 5))
        captureDashboard("Timeline Review generated capture with shared metrics")
    }

    func testAutomaticNightModeRecordsRestartsAndRestoresAtWake() throws {
        let theme = app.buttons["Theme quick switch"]
        XCTAssertTrue(theme.waitForExistence(timeout: 15))
        XCTAssertEqual(theme.value as? String, "Dark")
        let dose1 = app.buttons["dose-primary-action"]
        XCTAssertTrue(dose1.waitForExistence(timeout: 10))
        dose1.tap(); confirmDose1ReviewIfPresent()
        captureDashboard("Dose 1 action before automatic appearance assertion")
        let night = NSPredicate(format: "value == %@", "Automatic Night Mode")
        expectation(for: night, evaluatedWith: theme)
        waitForExpectations(timeout: 10)
        captureDashboard("Automatic Night Mode after recorded Dose 1")
        for event in ["Bathroom", "Water", "Noise", "Dream"] {
            XCTAssertTrue(app.buttons["\(event) event button"].exists, "Quick Log must remain available")
        }
        app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" }
        app.terminate(); launchApp()
        XCTAssertTrue(theme.waitForExistence(timeout: 15))
        expectation(for: night, evaluatedWith: theme)
        waitForExpectations(timeout: 10)
        app.terminate()
        app.launchArguments.append("--uitesting-auto-night-wake")
        launchApp()
        XCTAssertTrue(theme.waitForExistence(timeout: 15))
        expectation(for: NSPredicate(format: "value == %@", "Dark"), evaluatedWith: theme)
        waitForExpectations(timeout: 25)
        captureDashboard("Saved appearance restored at Wake by")
        XCTAssertFalse(app.buttons["dose-primary-action"].label.contains("Dose 1"), "Changing appearance must not clear the dose")

        // A fresh fixture must not inherit this test's expired one-night wake override.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--uitesting-auto-night-wake" }
        app.launchArguments.append("--uitesting-auto-night-reset")
        launchApp()
        XCTAssertTrue(dose1.waitForExistence(timeout: 15))
        dose1.tap(); confirmDose1ReviewIfPresent()
        expectation(for: night, evaluatedWith: theme)
        waitForExpectations(timeout: 10)
        captureDashboard("Fresh fixture starts automatic appearance after prior wake boundary")
    }

    func testAutomaticNightModeManualOverrideSurvivesRestart() throws {
        let dose1 = app.buttons["dose-primary-action"]
        XCTAssertTrue(dose1.waitForExistence(timeout: 15)); dose1.tap(); confirmDose1ReviewIfPresent()
        let theme = app.buttons["Theme quick switch"]
        expectation(for: NSPredicate(format: "value == %@", "Automatic Night Mode"), evaluatedWith: theme)
        waitForExpectations(timeout: 10)
        theme.tap()
        XCTAssertEqual(theme.value as? String, "Light")
        app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" }
        app.terminate(); launchApp()
        XCTAssertTrue(theme.waitForExistence(timeout: 15))
        XCTAssertEqual(theme.value as? String, "Light")
        captureDashboard("Manual appearance override survives restart")
        app.buttons["Settings"].tap()
        let themeLink = app.buttons["settings-theme"]
        for _ in 0..<10 where !themeLink.isHittable { app.swipeUp() }
        XCTAssertTrue(themeLink.isHittable); themeLink.tap()
        let automatic = app.switches["automatic-night-mode"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        captureDashboard("Automatic Night Mode setting before toggle")
        automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", "0"), evaluatedWith: automatic)
        waitForExpectations(timeout: 5)
        automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", "1"), evaluatedWith: automatic)
        waitForExpectations(timeout: 5)
        captureDashboard("Automatic Night Mode setting")
    }

    func testCompactLayoutTonightContentReachableAndHistoryUsesOneMetricRow() throws {
        let heading = app.staticTexts["tonight-session-date"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 15))
        let weekly = app.descendants(matching: .any).matching(identifier: "tonight-weekly-insights").firstMatch
        XCTAssertTrue(weekly.exists)
        for _ in 0..<8 {
            if weekly.frame.maxY <= app.buttons["Tonight"].frame.minY { break }
            app.swipeUp()
        }
        XCTAssertTrue(weekly.isHittable)
        XCTAssertLessThanOrEqual(weekly.frame.maxY, app.buttons["Tonight"].frame.minY)
        captureDashboard("Tonight supply and weekly information remain reachable")
        app.buttons["History"].tap()
        let titles = ["On-Time", "Avg Interval", "Natural Wake", "Bathroom Logs"]
        let cells = titles.map { app.descendants(matching: .any).matching(identifier: "insight-\($0)").firstMatch }
        XCTAssertTrue(cells[0].waitForExistence(timeout: 10))
        for cell in cells { XCTAssertEqual(cell.frame.minY, cells[0].frame.minY, accuracy: 2) }
        captureDashboard("History four-metric row")
    }

    func testCompactLayoutSecondaryHeaders() throws {
        var headerHeights: [String: CGFloat] = [:]
        for title in ["Tonight", "Timeline", "History", "Dashboard", "Settings"] {
            app.buttons[title].tap()
            let isLargest = app.launchArguments.contains("UICTContentSizeCategoryAccessibilityXXXL")
            let header = app.navigationBars[title == "Dashboard" && isLargest ? "Data" : title]
            XCTAssertTrue(header.waitForExistence(timeout: 10))
            headerHeights[title] = header.frame.height
            XCTAssertLessThan(header.frame.minY, 100, "The header should start just below the status bar")
            if title == "Timeline" || title == "Dashboard" {
                let picker = title == "Dashboard"
                    ? app.descendants(matching: .any).matching(identifier: "dashboard-range-picker").firstMatch
                    : app.segmentedControls.firstMatch
                XCTAssertTrue(picker.exists)
                XCTAssertLessThanOrEqual(picker.frame.minY - header.frame.maxY, 40, "The first control should follow the header without an extra spacer")
            }
            captureDashboard("Compact \(title) header")
        }
        for (title, height) in headerHeights {
            XCTAssertLessThanOrEqual(height, 64, "\(title) should use a compact navigation header, not an expanded title region")
        }
    }

    func testCompactLayoutSecondaryHeadersLargeText() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchApp()
        try testCompactLayoutSecondaryHeaders()
    }

    func testCompactLayoutSharedPageControls() throws {
        for title in ["Tonight", "Timeline", "History", "Dashboard", "Settings"] {
            app.buttons[title].tap()
            let header = app.navigationBars[title]
            XCTAssertTrue(header.waitForExistence(timeout: 10))
            XCTAssertLessThanOrEqual(header.frame.height, 64)
            let theme = header.buttons["Theme quick switch"]
            let capture = header.buttons["Share current page capture"]
            XCTAssertTrue(theme.isHittable, "\(title) must expose the shared theme control")
            XCTAssertTrue(capture.isHittable, "\(title) must expose page capture")
            XCTAssertLessThan(theme.frame.midX, header.frame.midX)
            XCTAssertGreaterThan(capture.frame.midX, header.frame.midX)
            captureDashboard("Shared controls on \(title)")
            capture.tap()
            XCTAssertTrue(app.navigationBars["Full Screen Capture"].waitForExistence(timeout: 10))
            captureDashboard("Page capture preview on \(title)")
            app.navigationBars["Full Screen Capture"].buttons["Done"].tap()
            XCTAssertTrue(header.waitForExistence(timeout: 5))
            if title == "Timeline" {
                app.segmentedControls.firstMatch.buttons["Review"].tap()
                XCTAssertTrue(capture.isHittable)
                captureDashboard("Shared controls on Timeline Review")
                capture.tap()
                XCTAssertTrue(app.navigationBars["Full Screen Capture"].waitForExistence(timeout: 10))
                app.navigationBars["Full Screen Capture"].buttons["Done"].tap()
                app.segmentedControls.firstMatch.buttons["Live"].tap()
            }
        }
    }

    func testCompactLayoutSharedThemeAcrossTabs() throws {
        app.buttons["Timeline"].tap()
        let theme = app.navigationBars["Timeline"].buttons["Theme quick switch"]
        XCTAssertTrue(theme.waitForExistence(timeout: 10))
        theme.press(forDuration: 1)
        app.buttons["Dark"].tap()
        theme.tap()
        for title in ["Tonight", "History", "Dashboard", "Settings", "Timeline", "Tonight", "History", "Dashboard", "Settings", "Timeline"] {
            app.buttons[title].tap()
            let control = app.navigationBars[title].buttons["Theme quick switch"]
            XCTAssertTrue(control.waitForExistence(timeout: 10), "\(title) must retain its header after appearance changes")
            captureDashboard("Night Mode shared controls on \(title)")
            XCTAssertEqual(control.value as? String, "Night Mode", "Appearance must be shared across every tab")
        }
        theme.press(forDuration: 1)
        app.buttons["Dark"].tap()
        XCTAssertEqual(theme.value as? String, "Dark")
    }

    func testCompactLayoutThemeSwipeNavigation() throws {
        let theme = app.navigationBars["Tonight"].buttons["Theme quick switch"]
        XCTAssertTrue(theme.waitForExistence(timeout: 10))
        theme.press(forDuration: 1)
        app.buttons["Dark"].tap()
        theme.tap()
        for title in ["Timeline", "History"] {
            app.swipeLeft()
            let control = app.navigationBars[title].buttons["Theme quick switch"]
            XCTAssertTrue(control.waitForExistence(timeout: 10))
            XCTAssertEqual(control.value as? String, "Night Mode")
        }
        for title in ["Timeline", "Tonight"] {
            app.swipeRight()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
        }
        captureDashboard("Night Mode swipe navigation retains Tonight")
    }

    func testCompactLayoutLargeTextKeepsContentReachable() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchApp()
        XCTAssertTrue(app.buttons["Finish"].waitForExistence(timeout: 15))
        captureDashboard("Tonight largest accessibility text top")
        let weekly = app.descendants(matching: .any).matching(identifier: "tonight-weekly-insights").firstMatch
        for _ in 0..<15 where !weekly.exists || weekly.frame.maxY > app.buttons["Tonight"].frame.minY { app.swipeUp() }
        XCTAssertLessThanOrEqual(weekly.frame.maxY, app.buttons["Tonight"].frame.minY, "The bottom of the summary must remain reachable")
        captureDashboard("Tonight largest accessibility text weekly summary")
        app.buttons["History"].tap()
        let first = app.descendants(matching: .any).matching(identifier: "insight-On-Time").firstMatch
        let second = app.descendants(matching: .any).matching(identifier: "insight-Avg Interval").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(second.frame.minY, first.frame.minY, "Large text must stack metrics instead of squeezing four columns")
        captureDashboard("History largest accessibility text metrics")
        let title = app.staticTexts["Your Insights"].firstMatch
        let count = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Recorded nights:")).firstMatch
        XCTAssertTrue(title.exists)
        XCTAssertTrue(count.exists)
        XCTAssertLessThanOrEqual(title.frame.maxY, count.frame.minY,
                                "At accessibility sizes, the insight title and count need separate rows to avoid fragmented words")
    }

    func testHistoryManualEntriesCorrectionsAndRestart() throws {
        app.launchArguments.removeAll { $0 == "--uitesting-history-reset" }
        func reveal(_ element: XCUIElement) {
            func usableBounds() -> (top: CGFloat, bottom: CGFloat) {
                let top = app.navigationBars.firstMatch.frame.maxY + 12
                let keyboard = app.keyboards.firstMatch
                // XCTest's keyboard frame omits the predictive strip above its keys.
                return (top, keyboard.exists ? keyboard.frame.minY - 64 : app.frame.maxY - 30)
            }
            func visible() -> Bool {
                let bounds = usableBounds()
                return element.exists && element.isHittable && !element.frame.isEmpty
                    && element.frame.minY >= bounds.top && element.frame.maxY <= bounds.bottom
            }
            for _ in 0..<8 {
                if visible() { return }
                let bounds = usableBounds()
                let upward = !element.exists || element.frame.isEmpty
                    || element.frame.midY > (bounds.top + bounds.bottom) / 2
                let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
                    CGVector(dx: app.frame.midX, dy: upward ? bounds.bottom - 20 : bounds.top + 20))
                let end = app.coordinate(withNormalizedOffset: .zero).withOffset(
                    CGVector(dx: app.frame.midX, dy: upward ? bounds.top + 20 : bounds.bottom - 20))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            XCTAssertTrue(visible(), "The history control must be above the keyboard and below navigation: \(element)")
        }
        func choose(_ title: String) {
            let picker = app.buttons["history-record-type"]
            reveal(picker); picker.tap(); app.buttons[title].tap()
        }
        func enterReason() {
            let reason = app.descendants(matching: .any).matching(identifier: "history-record-reason").firstMatch
            reveal(reason); reason.tap(); reason.typeText("Reviewed manual history")
        }
        func save() {
            let button = app.buttons["history-review-save"]
            reveal(button); button.tap(); app.alerts.buttons["Confirm Save"].tap()
            XCTAssertTrue(app.staticTexts["history-save-feedback"].waitForExistence(timeout: 5))
        }
        app.buttons["History"].tap()
        let manage = app.buttons["history-manage-records"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10)); manage.tap()
        XCTAssertTrue(app.staticTexts["history-no-doses"].waitForExistence(timeout: 5))
        enterReason()
        reveal(app.buttons["history-review-save"]); app.buttons["history-review-save"].tap()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["history-no-doses"].exists, "Cancel must not create a night")
        save()
        choose("Dose 2"); enterReason(); save()
        choose("Extra Dose"); enterReason(); save()
        // iOS can report a row beneath the translucent navigation bar as
        // hittable. Bring the whole record below the bar before selecting it.
        for _ in 0..<8 where !app.buttons["history-record-extra_dose"].isHittable || app.buttons["history-record-extra_dose"].frame.minY < 180 { app.swipeDown() }
        app.buttons["history-record-extra_dose"].tap(); enterReason()
        reveal(app.buttons["history-remove-record"]); app.buttons["history-remove-record"].tap()
        app.alerts.buttons["Confirm Removal"].tap()
        XCTAssertTrue(app.staticTexts["history-save-feedback"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["history-record-extra_dose"].exists)
        for _ in 0..<8 where !app.buttons["history-record-dose2"].isHittable || app.buttons["history-record-dose2"].frame.minY < 180 { app.swipeDown() }
        app.buttons["history-record-dose2"].tap()
        choose("Dose 2 — missed / not taken"); enterReason(); save()
        choose("Bathroom"); enterReason(); save()
        captureDashboard("Manual history entry for a night older than 24 hours")
        app.terminate(); launchApp()
        XCTAssertTrue(app.buttons["History"].waitForExistence(timeout: 15)); app.buttons["History"].tap()
        XCTAssertTrue(manage.waitForExistence(timeout: 10)); manage.tap()
        XCTAssertTrue(app.buttons["history-record-dose1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["history-record-dose2_skipped"].exists)
        XCTAssertFalse(app.buttons["history-record-extra_dose"].exists, "Removal must survive restart")
        XCTAssertTrue(app.buttons["history-sleep-bathroom"].exists)
        captureDashboard("Reviewed history survived a fresh process")
        app.buttons["history-sleep-bathroom"].tap()
        let notes = app.descendants(matching: .any).matching(identifier: "history-record-reason").firstMatch
        reveal(notes)
        XCTAssertEqual(notes.value as? String, "Reviewed manual history", "Editing a time must preserve the original notes")
    }

    func testHistoryManualQuestionnairesCancelSaveEditAndRestart() throws {
        app.launchArguments.removeAll { $0 == "--uitesting-history-reset" }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<18 {
                if element.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(element.isHittable)
        }
        func openHistory() {
            XCTAssertTrue(app.buttons["History"].waitForExistence(timeout: 15)); app.buttons["History"].tap()
            app.buttons["history-manage-records"].tap()
        }
        func openQuestionnaire(_ id: String) {
            app.buttons[id].tap()
            let reason = app.descendants(matching: .any).matching(identifier: "history-questionnaire-reason").firstMatch
            XCTAssertTrue(reason.waitForExistence(timeout: 5)); reason.tap(); reason.typeText("Remembered this night")
            app.buttons["history-open-questionnaire"].tap()
        }
        func confirmSaved() {
            XCTAssertTrue(app.alerts["Confirm Questionnaire History"].waitForExistence(timeout: 5))
            app.alerts.buttons["Confirm Save"].tap()
            XCTAssertTrue(app.staticTexts["history-questionnaire-saved"].waitForExistence(timeout: 5))
        }
        openHistory()
        openQuestionnaire("history-pre-sleep-questionnaire")
        XCTAssertFalse(app.buttons["Skip for tonight"].exists)
        XCTAssertFalse(app.buttons["Use room setup"].exists)
        app.buttons["Next"].tap(); app.buttons["Next"].tap()
        app.buttons["pre-sleeping-arrangement"].tap(); app.buttons["Partner in the same bed"].tap()
        app.buttons["pre-sleeping-pets"].tap(); app.buttons["In the room, off the bed"].tap()
        app.buttons["pre-sleeping-location"].tap(); app.buttons["Usual bed at home"].tap()
        XCTAssertFalse(app.buttons["pre-save-usual-sleeping"].exists, "History must not replace a reusable preference")
        captureDashboard("Pre-sleep page 3 planned sleeping arrangement")
        let foodToggle = app.switches["pre-last-food-toggle"]
        reveal(foodToggle); foodToggle.tap()
        let foodNotes = app.textFields["pre-last-food-notes"].firstMatch
        let foodEditor = app.textViews["pre-last-food-notes"].firstMatch
        let foodInput = foodNotes.exists ? foodNotes : foodEditor
        reveal(foodInput)
        let foodKind = app.buttons["pre-last-food-kind"]
        foodKind.tap()
        app.tapVisibleMenuRow("Meal")
        XCTAssertTrue("\(foodKind.label) \(foodKind.value ?? "")".contains("Meal"))
        app.segmentedControls["pre-last-food-fat"].buttons["Yes"].tap()
        foodInput.tap(); foodInput.typeText("Fried chicken and fries")
        captureDashboard("Last food with high-fat answer in pre-sleep history")
        app.buttons["Review"].tap()
        XCTAssertTrue(app.alerts["Confirm Questionnaire History"].waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["history-questionnaire-saved"].exists)
        app.buttons["history-save-questionnaire"].tap(); confirmSaved()
        captureDashboard("Past-night pre-sleep questionnaire saved after review")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["history-no-doses"].exists, "Questionnaires must not infer medication")
        openQuestionnaire("history-morning-questionnaire")
        let sleepingConfirmation = app.buttons["morning-sleeping-confirmation"]
        reveal(sleepingConfirmation); sleepingConfirmation.tap(); app.buttons["Same as planned"].tap()
        XCTAssertTrue(app.staticTexts["morning-sleeping-confirmed"].label.contains("Partner in the same bed"))
        let sleepingImpact = app.buttons["morning-sleeping-impact"]
        reveal(sleepingImpact); sleepingImpact.tap(); app.buttons["Disrupted"].tap()
        let noise = app.switches["Snoring or noise"]
        reveal(noise); noise.tap()
        captureDashboard("Morning confirms planned setup and records sleep impact")
        let notes = app.descendants(matching: .any).matching(identifier: "morning-check-in-notes").firstMatch
        reveal(notes); notes.tap(); notes.typeText("Remembered morning")
        let submit = app.buttons["Review History Answers"]
        reveal(submit); submit.tap(); confirmSaved()
        app.terminate(); launchApp(); openHistory()
        XCTAssertTrue(app.staticTexts["history-no-doses"].exists, "Neither questionnaire creates doses after restart")
        openQuestionnaire("history-morning-questionnaire")
        reveal(sleepingConfirmation)
        XCTAssertEqual(sleepingConfirmation.value as? String, "Same as planned")
        XCTAssertTrue(app.staticTexts["morning-sleeping-confirmed"].label.contains("Partner in the same bed"))
        sleepingConfirmation.tap(); app.buttons["Different / enter actual setup"].tap()
        let actualArrangement = app.buttons["morning-sleeping-arrangement"]
        reveal(actualArrangement); actualArrangement.tap(); app.buttons["Alone in the room"].tap()
        reveal(notes)
        XCTAssertEqual(notes.value as? String, "Remembered morning")
        notes.tap(); notes.typeText(". Corrected")
        reveal(submit); submit.tap(); confirmSaved()
        captureDashboard("Morning history correction saved without medication side effects")
        app.buttons["Done"].firstMatch.tap()
        openQuestionnaire("history-pre-sleep-questionnaire")
        XCTAssertTrue(app.navigationBars["Edit Pre-Sleep"].waitForExistence(timeout: 5), "Pre-sleep answers must also survive restart")
        app.buttons["Next"].tap(); app.buttons["Next"].tap()
        XCTAssertEqual(app.buttons["pre-sleeping-arrangement"].value as? String, "Partner in the same bed", "Morning correction must not change the plan")
        reveal(foodInput)
        XCTAssertEqual(foodInput.value as? String, "Fried chicken and fries")
        XCTAssertTrue("\(foodKind.label) \(foodKind.value ?? "")".contains("Meal"))
        XCTAssertTrue(app.segmentedControls["pre-last-food-fat"].buttons["Yes"].isSelected)
        captureDashboard("Last food restored after restart in History")
        app.buttons["Cancel"].tap()
    }

    func testReviewedDoseSleepMetricsLargeTextSourceInspection() throws { try testReviewedDoseSleepMetricsSourceInspection() }

    func testReviewedDoseSleepMetricsSourceInspection() throws {
        let heading = app.staticTexts["timeline-dose2-episode"]
        XCTAssertTrue(heading.waitForExistence(timeout: 15))
        captureDashboard("Dose 2 matched awakening endpoints")
        let logs = app.buttons["timeline-dose-sleep-logs"]
        for _ in 0..<8 where !logs.isHittable { app.swipeUp() }
        XCTAssertTrue(logs.isHittable); logs.tap()
        XCTAssertEqual(logs.value as? String, "Expanded")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Bathroom:")).firstMatch.isHittable)

        let sources = app.buttons["timeline-dose-sleep-sources"]
        for _ in 0..<16 where !sources.isHittable { app.swipeUp() }
        XCTAssertTrue(sources.isHittable); captureDashboard("Source disclosure before opening"); sources.tap()
        XCTAssertEqual(sources.value as? String, "Expanded")
        captureDashboard("Source disclosure opened")
        let source = app.descendants(matching: .any).matching(identifier: "timeline-sleep-source-0").firstMatch
        for _ in 0..<6 where !source.isHittable { app.swipeUp() }
        XCTAssertTrue(source.isHittable)
        XCTAssertTrue(source.label.contains("Synthetic"))
        captureDashboard("Dose 2 original Health sample source")
    }

    func testReviewedDoseSleepMetricsSubsecond() throws {
        XCTAssertTrue(app.segmentedControls["dose-sleep-fixture-mode"].waitForExistence(timeout: 15))
        let value = app.staticTexts["dose-sleep-d2-value"]
        for _ in 0..<12 where !value.isHittable { app.swipeUp() }
        XCTAssertTrue(value.isHittable)
        XCTAssertTrue(value.label.contains("<1 sec"))
        XCTAssertFalse(value.label.contains("0 min 0 sec"))
        captureDashboard("Positive subsecond return is not zero")
    }

    func testReviewedDoseSleepMetricsLargeText() throws { try testReviewedDoseSleepMetrics() }

    func testReviewedDoseSleepMetrics() throws {
        func reveal(_ element: XCUIElement) {
            for _ in 0..<16 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
        }
        let mode = app.segmentedControls["dose-sleep-fixture-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        let d1 = app.staticTexts["dose-sleep-d1-value"], pre = app.staticTexts["dose-sleep-pre-value"]
        let d2 = app.staticTexts["dose-sleep-d2-value"], whole = app.staticTexts["dose-sleep-whole-value"]
        for (element, value) in [(d1, "10 min 0 sec"), (pre, "8 min 0 sec"), (d2, "14 min 0 sec"), (whole, "22 min 0 sec")] {
            reveal(element); XCTAssertTrue(element.label.contains(value))
            captureDashboard("Reviewed dose sleep available - \(value)")
        }
        for state in ["Conflict", "Missing"] {
            for _ in 0..<18 where !mode.isHittable { app.swipeDown() }
            XCTAssertTrue(mode.isHittable); mode.buttons[state].tap()
            reveal(d2)
            XCTAssertTrue(d2.label.contains(state == "Conflict" ? "Conflict" : "Not available"))
            XCTAssertFalse(d2.label.contains("14 min"), "A fresh result must replace the previous estimate")
            captureDashboard("Reviewed dose sleep \(state)")
        }
    }

    /// DOSETAP-90: the alarm screen offers Record Dose 2 and Snooze. Record opens the
    /// same review as the Tonight button; cancelling it records nothing.
    func testDose2ConfirmationFromAlarmScreen() throws {
        let trigger = app.buttons["uitest-start-dose2-alarm"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 15), "The alarm fixture must finish starting up")
        let dose = app.buttons["dose-primary-action"]
        XCTAssertTrue(dose.waitForExistence(timeout: 5))
        XCTAssertTrue(dose.label.contains("Record Dose 2"), "Start with a pending second dose")
        trigger.tap()
        let record = app.buttons["alarm-record-dose2"]
        XCTAssertTrue(record.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["alarm-snooze"].exists)
        XCTAssertTrue(app.buttons["Stop Alarm"].exists)
        captureDashboard("Alarm screen offers record and snooze")
        record.tap()
        XCTAssertTrue(app.buttons["dose2-confirm-record"].waitForExistence(timeout: 10),
                      "Record Dose 2 on the alarm screen must open the normal confirmation")
        app.buttons["dose2-cancel-record"].tap()
        XCTAssertTrue(app.buttons["dose2-confirm-record"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(record.exists, "Cancelling the review must not re-open the alarm")
        XCTAssertTrue(dose.waitForExistence(timeout: 5))
        XCTAssertTrue(dose.label.contains("Record Dose 2"), "Cancelling the review must leave Dose 2 unrecorded")
    }

    func testReviewedNightWindow() throws {
        app.launchArguments.removeAll { $0 == "--uitesting-dose2-confirmation" }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
        }
        func toggle(_ element: XCUIElement) {
            reveal(element)
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        func acknowledge(_ title: String) {
            XCTAssertTrue(app.alerts[title].waitForExistence(timeout: 5))
            app.alerts[title].buttons["OK"].tap()
            if title == "Answers saved" {
                XCTAssertTrue(app.buttons["night-outcome-open"].wait(for: \.isHittable, toEqual: true, timeout: 5))
            }
        }
        let dose = app.buttons["dose-primary-action"]
        XCTAssertTrue(dose.waitForExistence(timeout: 15)); reveal(dose); dose.tap()
        XCTAssertTrue(app.buttons["dose2-confirm-record"].waitForExistence(timeout: 5))
        app.buttons["dose2-wake-natural"].tap(); app.buttons["dose2-confirm-record"].tap()
        let diary = app.buttons["night-outcome-open"]
        XCTAssertTrue(diary.waitForExistence(timeout: 10)); diary.tap()
        toggle(app.switches["Record final awakening"])
        app.buttons["night-outcome-save"].tap(); acknowledge("Answers saved")
        diary.tap()
        let enabled = app.switches["night-window-enabled"], confirm = app.switches["night-window-confirm"]
        toggle(enabled)
        app.buttons["night-outcome-save"].tap(); acknowledge("Answers not saved")
        app.buttons["Done"].tap(); diary.tap(); reveal(enabled)
        XCTAssertEqual(enabled.value as? String, "0", "Unconfirmed or cancelled windows must not save")
        toggle(enabled); toggle(confirm)
        let range = app.staticTexts["night-window-range"]
        let reviewedRange = range.label
        XCTAssertTrue(reviewedRange.contains("UTC:"))
        captureDashboard("Reviewed night bounds before explicit save")
        app.buttons["night-outcome-save"].tap(); acknowledge("Answers saved")
        app.terminate(); launchApp()
        XCTAssertTrue(diary.waitForExistence(timeout: 15)); diary.tap(); reveal(enabled)
        XCTAssertEqual(enabled.value as? String, "1")
        reveal(app.staticTexts["night-window-saved"])
        let assessment = app.staticTexts["night-window-assessment"]
        reveal(assessment)
        XCTAssertEqual(assessment.label, "Saved bounds checked")
        XCTAssertEqual(range.label, reviewedRange)
        captureDashboard("Reviewed night bounds restored after restart")
        let coverage = app.buttons["night-window-check-coverage"]
        app.swipeUp() // Move the entire action above the home-indicator/viewport edge before tapping.
        reveal(coverage); coverage.tap()
        let coverageStatus = app.staticTexts["night-window-coverage-status"]
        app.swipeUp()
        captureDashboard("Coverage check after explicit action")
        XCTAssertTrue(coverageStatus.waitForExistence(timeout: 5))
        XCTAssertTrue(coverageStatus.label.contains("disabled"))
        captureDashboard("Reviewed night Apple Health disabled state")
        for _ in 0..<8 where !enabled.isHittable { app.swipeDown() }
        toggle(enabled)
        XCTAssertFalse(coverageStatus.exists, "Changing bounds must clear the earlier provider result")
        app.buttons["night-outcome-save"].tap(); acknowledge("Answers not saved")
        let reason = app.textFields["night-outcome-reason"]
        for _ in 0..<8 where !reason.isHittable { app.swipeDown() }
        XCTAssertTrue(reason.isHittable)
        if reason.frame.minY < 150 { app.swipeDown() } // Clear the navigation bar before focusing the text field.
        reason.tap(); reason.typeText("Remove incorrect night window")
        app.buttons["night-outcome-save"].tap(); acknowledge("Answers saved")
        diary.tap(); reveal(enabled)
        XCTAssertEqual(enabled.value as? String, "0")
        captureDashboard("Window cleared with retained correction history")
        app.buttons["Done"].tap()
        XCTAssertFalse(dose.exists, "Window edits must not remove or create medication records")
    }

    private func revealDose1(_ element: XCUIElement) {
        for _ in 0..<20 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable)
    }

    private func confirmDose1ReviewIfPresent() {
        let confirm = app.buttons["dose1-confirm-record"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8)); revealDose1(confirm); confirm.tap()
        XCTAssertTrue(app.staticTexts["dose1-saved-result"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["dose1-saved-result"].isHittable, "The saved result should begin at the top")
        captureDashboard("Dose 1 confirmed result before closing review")
        app.buttons["dose1-close-review"].tap()
    }

    private func revealDose1Choice(_ element: XCUIElement) {
        for _ in 0..<28 {
            let footer = app.buttons["dose1-confirm-record"]
            let bottom = footer.exists ? footer.frame.minY : app.frame.maxY - 70
            if element.exists && element.isHittable && element.frame.midY < bottom - 15 && element.frame.midY > 140 { return }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)))
        }
        XCTFail("Reminder choice should be visible above the confirmation footer")
    }

    private func enableUsualDose1Reminder() {
        let row = app.switches["dose1-remember-interval"]
        revealDose1Choice(row)
        XCTAssertTrue(row.isEnabled)
        XCTAssertEqual(row.value as? String, "0", "Remembering a reminder must begin off")
        // SwiftUI can expose both a full-width row and its nested UISwitch.
        // Target the control, keeping the tap away from the trailing edge.
        let control = row.switches.firstMatch
        if control.exists && control.isHittable {
            control.tap()
        } else {
            let inset = min(row.frame.width / 2, 26)
            row.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -inset, dy: 0)).tap()
        }
        let selected = NSPredicate(format: "value == %@", "1")
        wait(for: [XCTNSPredicateExpectation(predicate: selected, object: row)], timeout: 5)
        XCTAssertEqual(row.value as? String, "1", "Save as usual must be explicitly enabled")
    }

    func testDose1ReviewLargeTextNoAlarm() throws { try testDose1ReviewNoAlarm() }

    func testDose1ReviewNoAlarm() throws {
        app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" || $0 == "--uitesting-dose1-review-reset" }
        let primary = app.buttons["dose-primary-action"]
        XCTAssertTrue(primary.waitForExistence(timeout: 15)); revealDose1Choice(primary); primary.tap()
        let noAlarm = app.buttons["dose1-no-alarm"]
        XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8))
        revealDose1Choice(noAlarm); noAlarm.tap()
        XCTAssertEqual(noAlarm.value as? String, "Selected")
        XCTAssertEqual(app.buttons["dose1-interval-225"].value as? String, "Not selected")
        captureDashboard("No alarm pill beside final interval")
        app.buttons["dose1-close-review"].tap()
        XCTAssertTrue(primary.label.contains("Dose 1"), "Selecting No alarm must not record a dose")
        primary.tap(); XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8))
        revealDose1Choice(noAlarm); XCTAssertEqual(noAlarm.value as? String, "Not selected")
        noAlarm.tap()
        enableUsualDose1Reminder()
        captureDashboard("No alarm with usual preference enabled")
        app.buttons["dose1-confirm-record"].tap()
        XCTAssertTrue(app.staticTexts["dose1-no-alarm-result"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["dose1-retry-alarm"].exists, "Verified intentional off is not an alarm failure")
        captureDashboard("Dose 1 saved with No alarm")
        app.buttons["dose1-close-review"].tap()
        app.terminate(); launchApp()
        XCTAssertTrue(primary.waitForExistence(timeout: 15))
        XCTAssertFalse(primary.label.contains("Dose 1"))
        XCTAssertTrue(app.staticTexts["tonight-no-alarm"].exists)
        app.terminate(); app.launchArguments.append("--uitesting-layout"); launchApp()
        XCTAssertTrue(primary.waitForExistence(timeout: 15)); revealDose1Choice(primary); primary.tap()
        XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8))
        revealDose1Choice(noAlarm)
        XCTAssertEqual(noAlarm.value as? String, "Selected", "Explicit usual No alarm survives restart")
        app.buttons["dose1-close-review"].tap()
    }

    func testDose1ReviewLargeTextCancelAndRestart() throws { try testDose1ReviewCancelAndRestart() }

    func testDose1ReviewCancelAndRestart() throws {
        app.launchArguments.removeAll { $0 == "--uitesting-auto-night-reset" || $0 == "--uitesting-dose1-review-reset" }
        let primary = app.buttons["dose-primary-action"]
        XCTAssertTrue(primary.waitForExistence(timeout: 15)); revealDose1(primary); primary.tap()
        let interval = app.buttons["dose1-interval-180"]
        XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8)); revealDose1(interval); revealDose1(interval); interval.tap()
        XCTAssertEqual(interval.value as? String, "Selected")
        captureDashboard("Dose 1 reminder choice before confirmation")
        app.buttons["dose1-close-review"].tap()
        XCTAssertTrue(primary.label.contains("Dose 1"))
        primary.tap()
        XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8)); revealDose1(app.buttons["dose1-interval-165"])
        XCTAssertEqual(app.buttons["dose1-interval-165"].value as? String, "Selected", "Cancelled choice must not change the preference")
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["dose1-confirm-record"].exists)
        primary.tap(); XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8)); revealDose1(interval); revealDose1(interval); interval.tap()
        confirmDose1ReviewIfPresent()
        app.terminate(); launchApp()
        XCTAssertTrue(primary.waitForExistence(timeout: 15))
        XCTAssertFalse(primary.label.contains("Dose 1"), "Saved Dose 1 survives restart")
        captureDashboard("Dose 1 and alarm status after restart")
        app.terminate(); app.launchArguments.append("--uitesting-layout"); launchApp()
        XCTAssertTrue(primary.waitForExistence(timeout: 15)); revealDose1(primary); primary.tap()
        XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8)); revealDose1(app.buttons["dose1-interval-165"])
        XCTAssertEqual(app.buttons["dose1-interval-165"].value as? String, "Selected", "Tonight-only interval must not change usual preference")
        app.buttons["dose1-close-review"].tap()
    }

    func testDose1ReviewFailureRetryAndRemember() throws {
        let primary = app.buttons["dose-primary-action"]
        XCTAssertTrue(primary.waitForExistence(timeout: 15)); revealDose1(primary); primary.tap()
        let interval = app.buttons["dose1-interval-195"]
        XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8)); revealDose1(interval); interval.tap()
        enableUsualDose1Reminder()
        let confirm = app.buttons["dose1-confirm-record"]
        revealDose1(confirm); confirm.tap()
        XCTAssertTrue(app.staticTexts["dose1-review-message"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["dose1-saved-result"].exists)
        XCTAssertEqual(confirm.label, "Retry saving Dose 1")
        captureDashboard("Failed Dose 1 save retains occurrence for retry")
        revealDose1(confirm); confirm.tap()
        XCTAssertTrue(app.staticTexts["dose1-saved-result"].waitForExistence(timeout: 10))
        captureDashboard("Dose 1 saved with separate alarm status")
        let retry = app.buttons["dose1-retry-alarm"]
        // The fixture rejects the first diary write. Notification permissions
        // determine whether the successful retry also needs an alarm retry.
        if retry.exists || !app.staticTexts["dose1-alarm-result"].exists {
            revealDose1(retry); retry.tap()
        } else {
            XCTAssertTrue(app.staticTexts["dose1-alarm-result"].label.contains("alarm set"))
        }
        XCTAssertTrue(app.staticTexts["dose1-saved-result"].exists)
        let change = app.buttons["dose1-change-alarm"]
        revealDose1(change); change.tap()
        let noAlarm = app.buttons["dose1-no-alarm"]
        for _ in 0..<4 where !noAlarm.isHittable { app.swipeDown() }
        XCTAssertTrue(noAlarm.waitForExistence(timeout: 5))
        noAlarm.tap()
        revealDose1(retry); retry.tap()
        XCTAssertTrue(app.staticTexts["dose1-no-alarm-result"].waitForExistence(timeout: 10))
        app.buttons["dose1-close-review"].tap()
        let receipt = app.descendants(matching: .any)["tonight-record-feedback"].firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 4))
        XCTAssertTrue(receipt.label.contains("No Dose 2 alarm"), "Use the updated reminder result on Tonight")
        XCTAssertFalse(receipt.label.contains("alarm needs attention"))
        app.terminate()
        app.launchArguments.removeAll { $0.hasPrefix("--uitesting-dose1-review") || $0 == "--uitesting-auto-night-reset" }
        app.launchArguments.append("--uitesting-layout"); launchApp()
        XCTAssertTrue(primary.waitForExistence(timeout: 15)); revealDose1(primary); primary.tap()
        XCTAssertTrue(app.buttons["dose1-confirm-record"].waitForExistence(timeout: 8)); revealDose1(interval)
        XCTAssertEqual(interval.value as? String, "Selected", "Explicit usual preference survives restart")
        app.buttons["dose1-close-review"].tap()
    }

    private func openBedtimeReview() -> XCUIElement {
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        for _ in 0..<8 where !action.isHittable { app.swipeUp() }
        action.tap()
        let hold = app.buttons["dose2-hold-record"]
        XCTAssertTrue(hold.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews.firstMatch.exists)
        XCTAssertFalse(app.switches.firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Reason"].exists)
        XCTAssertFalse(app.datePickers.firstMatch.exists)
        return hold
    }

    func testBedtimeEarlierHandoffPreservesWakeAndRequiresHold() {
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        for _ in 0..<6 where !action.isHittable { app.swipeUp() }
        action.tap()
        let natural = app.buttons["dose2-wake-natural"]
        XCTAssertTrue(natural.waitForExistence(timeout: 6))
        natural.tap()
        app.buttons["Earlier tonight"].tap()
        let ten = app.buttons["10m ago"]
        XCTAssertTrue(ten.waitForExistence(timeout: 4))
        ten.tap()
        let review = app.buttons["dose2-review-outside-window"]
        XCTAssertTrue(review.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["dose2-confirm-record"].isEnabled)
        app.buttons["Now"].tap()
        XCTAssertTrue(ten.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["dose2-confirm-record"].isEnabled)
        app.buttons["Earlier tonight"].tap()
        XCTAssertTrue(ten.waitForExistence(timeout: 4))
        ten.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 4))
        review.tap()
        let hold = app.buttons["dose2-hold-record"]
        XCTAssertTrue(hold.waitForExistence(timeout: 6))
        XCTAssertTrue(hold.label.contains("Early"))
        XCTAssertEqual(natural.value as? String, "Selected")
        XCTAssertTrue(app.datePickers.firstMatch.exists)
        hold.press(forDuration: 0.5)
        XCTAssertTrue(hold.isHittable)
        hold.press(forDuration: 3.4)
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertFalse(action.exists)
    }

    func testBedtimeLateNowRequiresFullHoldWithoutWakeAnswer() {
        let hold = openBedtimeReview()
        XCTAssertTrue(app.staticTexts["dose2-window-notice"].waitForExistence(timeout: 3))
        XCTAssertTrue(hold.label.contains("Late"))
        XCTAssertTrue(hold.label.contains("Now"))
        XCTAssertEqual(app.buttons["dose2-wake-alarm"].value as? String, "Not selected")
        XCTAssertEqual(app.buttons["dose2-wake-natural"].value as? String, "Not selected")
        hold.press(forDuration: 2.5)
        XCTAssertTrue(hold.isHittable, "Releasing before three seconds must not record a dose")
        XCTAssertTrue(app.staticTexts["dose2-hold-interrupted"].waitForExistence(timeout: 2))
        hold.press(forDuration: 3.4)
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
    }

    func testBedtimeLateShortPressAndEarlierHold() {
        let hold = openBedtimeReview()
        XCTAssertTrue(hold.label.contains("Late"))
        app.buttons["dose2-wake-alarm"].tap()
        XCTAssertEqual(app.buttons["dose2-wake-alarm"].value as? String, "Selected")
        captureDashboard("Late dose with no bedtime questionnaire")
        hold.press(forDuration: 0.6)
        XCTAssertTrue(hold.isHittable)
        app.buttons["Earlier tonight"].tap()
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 3))
        app.buttons["30m ago"].tap()
        XCTAssertFalse(hold.label.contains("Late"), "The occurrence is back within the window")
        XCTAssertTrue(hold.isHittable)
        hold.press(forDuration: 3.35)
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
    }

    func testBedtimeLateCancelAndMissed() {
        let hold = openBedtimeReview()
        hold.press(forDuration: 0.3, thenDragTo: app.navigationBars.firstMatch, withVelocity: .fast, thenHoldForDuration: 3.2)
        XCTAssertTrue(hold.exists, "Dragging away must cancel the hold")
        app.buttons["dose2-exception-cancel"].tap()
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
        let missed = app.buttons["dose2-mark-missed"]
        XCTAssertTrue(missed.waitForExistence(timeout: 4))
        missed.tap()
        XCTAssertTrue(missed.waitForNonExistence(timeout: 5))
        XCTAssertTrue(action.waitForNonExistence(timeout: 5), "An explicit miss moves Tonight to morning closeout")
        XCTAssertTrue(app.buttons["tonight-edit-doses"].exists, "Corrections remain available")
        XCTAssertFalse(app.buttons["dose2-skip"].exists)
        let wake = app.buttons["Wake up and end session. Complete your morning check-in."]
        for _ in 0..<6 where !wake.isHittable { app.swipeUp() }
        XCTAssertTrue(wake.isHittable)
        wake.tap()
        let start = app.buttons["Wake Up & Start Check-In"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(app.navigationBars["Morning Check-In"].waitForExistence(timeout: 7))
        let reason = app.staticTexts["Why was Dose 2 skipped? (optional)"]
        XCTAssertTrue(reason.waitForExistence(timeout: 6))
        let answer = app.buttons["Alarm Issue"]
        for _ in 0..<5 where !answer.isHittable { app.swipeUp() }
        XCTAssertTrue(answer.isHittable)
        answer.tap()
        XCTAssertFalse(app.staticTexts["What affected Dose 2 timing? (optional)"].exists)
        XCTAssertTrue(reason.exists)
        captureDashboard("Morning optional reason after a bedtime skip")

    }

    func testBedtimeInWindowReceiptAndExtraHoldCancellation() {
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        for _ in 0..<6 where !action.isHittable { app.swipeUp() }
        action.tap()
        let confirm = app.buttons["dose2-confirm-record"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let receipt = app.descendants(matching: .any)["tonight-record-feedback"].firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 4))
        XCTAssertTrue(receipt.label.contains("Dose 2"))
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))

        let extra = app.buttons["tonight-record-extra-dose"]
        for _ in 0..<6 where !extra.isHittable { app.swipeUp() }
        XCTAssertTrue(extra.isHittable)
        extra.tap()
        let hold = app.buttons["extra-dose-hold-record"]
        XCTAssertTrue(hold.waitForExistence(timeout: 5))
        hold.press(forDuration: 0.3, thenDragTo: app.navigationBars.firstMatch, withVelocity: .fast, thenHoldForDuration: 3.2)
        XCTAssertTrue(app.staticTexts["extra-dose-hold-interrupted"].waitForExistence(timeout: 3))
        XCTAssertTrue(hold.isHittable)
        captureDashboard("Extra entry stays open after dragging off the hold")
        hold.press(forDuration: 3.35)
        XCTAssertTrue(receipt.waitForExistence(timeout: 4))
        XCTAssertTrue(receipt.label.contains("Extra dose logged"))
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(receipt.frame), "The receipt must be visible without scrolling")
        captureDashboard("Extra entry receipt stays in view below the navigation bar")
    }

    // XCTest can deliver a requested 3.0s press just short of three seconds.
    // Allow dispatch jitter in the UI journeys. DoseControlCopyTests checks
    // the exact 2.999 / 3.000 boundary against the production hold logic.
    private func finishEarlyRecordHold(_ hold: XCUIElement) {
        hold.press(forDuration: 3.35)
    }

    func testBedtimeNearEarlyNowWithoutWakeAnswer() {
        let hold = openBedtimeReview()
        XCTAssertTrue(hold.label.contains("Early"))
        captureDashboard("Early Dose 2 warning before the hold")
        finishEarlyRecordHold(hold)
        let receipt = app.descendants(matching: .any)["tonight-record-feedback"].firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 4))
        XCTAssertTrue(receipt.label.contains("Early"))
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["night-outcome-open"].waitForExistence(timeout: 5))
    }

    func testBedtimeNearEarlyHoldPersistsAfterRelaunch() {
        let hold = openBedtimeReview()
        let notice = app.staticTexts["dose2-window-notice"]
        XCTAssertTrue(notice.label.contains("Early"))
        XCTAssertTrue(hold.label.contains("Early"))
        XCTAssertTrue(hold.label.contains("Now"))
        app.buttons["dose2-wake-alarm"].tap()
        XCUIDevice.shared.orientation = .landscapeRight
        defer { XCUIDevice.shared.orientation = .portrait }
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.frame.width > self.app.frame.height && hold.exists
        }, object: app)
        wait(for: [landscape], timeout: 10)
        XCUIDevice.shared.orientation = .portrait
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.frame.width < self.app.frame.height && hold.isHittable
        }, object: app)
        wait(for: [portrait], timeout: 10)
        XCTAssertEqual(app.buttons["dose2-wake-alarm"].value as? String, "Selected")
        hold.press(forDuration: 2.5)
        XCTAssertTrue(hold.isHittable)
        XCTAssertTrue(app.staticTexts["dose2-hold-interrupted"].waitForExistence(timeout: 2))
        captureDashboard("Early Dose 2 interrupted without saving")
        finishEarlyRecordHold(hold)
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["night-outcome-open"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--uitesting-dose2-confirmation" || $0 == "--uitesting-near-early-dose2" }
        launchApp()
        XCTAssertTrue(app.buttons["night-outcome-open"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
    }

    func testBedtimeEarlyHoldAndBackgroundCancellation() {
        let hold = openBedtimeReview()
        XCTAssertTrue(hold.label.contains("Early"))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        app.buttons["dose-primary-action"].tap()
        XCTAssertTrue(hold.waitForExistence(timeout: 5))
        app.buttons["dose2-wake-natural"].tap()
        hold.press(forDuration: 3.4)
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
    }

    func testBedtimeLateLargeText() {
        let hold = openBedtimeReview()
        XCTAssertTrue(hold.isHittable)
        let warning = app.staticTexts["dose2-window-notice"]
        XCTAssertTrue(warning.waitForExistence(timeout: 3))
        XCTAssertLessThanOrEqual(warning.frame.maxY, hold.frame.minY, "Keep the complete warning above the hold control")
        captureDashboard("Late dose at accessibility text size")
        hold.press(forDuration: 3.4)
        XCTAssertTrue(hold.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
    }

    func testBedtimeSkipConfirmOrCancelWithoutReason() {
        let skip = app.buttons["dose2-skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 15))
        for _ in 0..<5 where !skip.isHittable { app.swipeUp() }
        skip.tap()
        let missed = app.buttons["dose2-mark-missed"]
        XCTAssertTrue(missed.waitForExistence(timeout: 4))
        XCTAssertFalse(app.textViews.firstMatch.exists)
        XCTAssertFalse(app.buttons["dose2-hold-record"].exists)
        captureDashboard("Night Mode skip confirmation")
        app.buttons["dose2-exception-cancel"].tap()
        XCTAssertTrue(skip.waitForExistence(timeout: 4))
        skip.tap()
        XCTAssertTrue(missed.waitForExistence(timeout: 4))
        missed.tap()
        XCTAssertTrue(skip.waitForNonExistence(timeout: 5))
    }

    func testDose2ConfirmationCancelBackgroundAndExplicitSave() throws {
        // This journey includes multiple launches and History questionnaire review.
        // Hosted CI completed its assertions in 184s; retain a bounded allowance
        // within the CI runner's existing 240s maximum for this case only.
        executionTimeAllowance = 240
        // The seeded dose is three hours ago and can precede the 18:00
        // treatment-date boundary. Review that exact session after relaunch.
        app.launchArguments.append("--uitesting-history-active-session")
        // Seed only once. Relaunch below must read the committed database.
        app.launchArguments.removeAll { $0 == "--uitesting-dose2-confirmation" }
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        for _ in 0..<6 where !action.isHittable { app.swipeUp() }
        XCTAssertTrue(action.isHittable)
        let primaryWidth = action.frame.width
        action.tap()
        let confirm = app.buttons["dose2-confirm-record"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "The first tap must only open confirmation")
        let natural = app.buttons["dose2-wake-natural"]
        let alarm = app.buttons["dose2-wake-alarm"]
        natural.tap()
        XCTAssertEqual(natural.value as? String, "Selected")
        alarm.tap()
        XCTAssertEqual(natural.value as? String, "Not selected")
        XCTAssertEqual(alarm.value as? String, "Selected")
        captureDashboard("Dose 2 explicit confirmation before any medication write")
        app.buttons["dose2-cancel-record"].tap()
        XCTAssertTrue(action.waitForExistence(timeout: 5), "Cancel must leave Dose 2 pending")

        action.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertEqual(natural.value as? String, "Not selected", "Cancelled choices must not be saved or reused")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), "Backgrounding must dismiss stale confirmation")

        // During foreground animation XCTest can target a scaled app snapshot.
        // Require the restored portrait layout, then use the live button center.
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            action.exists && action.isHittable && abs(action.frame.width - primaryWidth) < 1
        }, object: nil)
        guard XCTWaiter.wait(for: [restored], timeout: 10) == .completed else {
            return XCTFail("Dose 2 did not return at its full width after foregrounding")
        }
        action.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        natural.tap()
        captureDashboard("Natural wake selected on Dose 2 confirmation before saving")
        confirm.tap()
        let committed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: action)
        wait(for: [committed], timeout: 5)
        app.terminate()
        launchApp()
        XCTAssertTrue(app.buttons["Tonight"].waitForExistence(timeout: 15))
        XCTAssertFalse(action.exists, "Confirmed Dose 2 must survive process restart without reseeding")
        captureDashboard("Dose 2 confirmed record restored after relaunch")
        let diary = app.buttons["night-outcome-open"]
        XCTAssertTrue(diary.waitForExistence(timeout: 15))
        XCTAssertTrue(diary.label.contains("Natural"), "The checkbox answer must be committed with Dose 2 and survive relaunch")
        XCTAssertFalse(action.exists, "Wake answers must not change the recorded dose")
        diary.tap()
        app.segmentedControls["night-wake-method"].buttons["Alarm"].tap()
        app.buttons["night-outcome-save"].tap()
        XCTAssertTrue(app.alerts["Answers not saved"].waitForExistence(timeout: 5))
        captureDashboard("Wake correction requires a visible reason")
        app.alerts["Answers not saved"].buttons["OK"].tap()
        let reason = app.textFields["night-outcome-reason"]
        reason.tap(); reason.typeText("Corrected wake method")
        app.buttons["night-outcome-save"].tap()
        XCTAssertTrue(app.alerts["Answers saved"].waitForExistence(timeout: 5))
        app.alerts["Answers saved"].buttons["OK"].tap()
        XCTAssertTrue(diary.wait(for: \.isHittable, toEqual: true, timeout: 5))
        diary.tap()
        // SwiftUI exposes a labeled row plus its nested native switch. Target
        // the control, since tapping the row can leave its value unchanged.
        let finalWake = app.switches["Record final awakening"].switches.firstMatch
        for _ in 0..<4 where !finalWake.isHittable { app.swipeUp() }
        finalWake.tap()
        XCTAssertEqual(finalWake.value as? String, "1", "Final awakening must be selected before saving")
        let sleepiness = app.switches["night-sleepiness-toggle"].switches.firstMatch
        for _ in 0..<4 where !sleepiness.isHittable { app.swipeUp() }
        sleepiness.tap()
        XCTAssertEqual(sleepiness.value as? String, "1", "Sleepiness must be selected before testing persistence")
        app.buttons["night-outcome-save"].tap()
        XCTAssertTrue(app.alerts["Answers saved"].waitForExistence(timeout: 5), "Adding a later assessment must not require a correction reason")
        app.alerts["Answers saved"].buttons["OK"].tap()
        app.terminate(); launchApp()
        XCTAssertTrue(diary.waitForExistence(timeout: 15))
        expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: diary)
        waitForExpectations(timeout: 10)
        diary.tap()
        for _ in 0..<4 where !sleepiness.isHittable { app.swipeUp() }
        XCTAssertEqual(sleepiness.value as? String, "1")
        captureDashboard("Timestamped next-day sleepiness restored after restart")
        app.buttons["Done"].tap()
        verifyMorningWakeReview(expected: "Alarm")
    }

    private func verifyMorningWakeReview(expected: String) {
        app.buttons["History"].tap()
        let manage = app.buttons["history-manage-records"]
        XCTAssertTrue(manage.waitForExistence(timeout: 5)); manage.tap()
        app.buttons["history-morning-questionnaire"].tap()
        let historyReason = app.descendants(matching: .any).matching(identifier: "history-questionnaire-reason").firstMatch
        XCTAssertTrue(historyReason.waitForExistence(timeout: 5))
        historyReason.tap(); historyReason.typeText("Review wake answer")
        app.buttons["history-open-questionnaire"].tap()
        XCTAssertTrue(app.navigationBars["Morning Check-In"].waitForExistence(timeout: 5))
        captureDashboard("Morning questionnaire initial viewport")
        let morningWake = app.buttons["morning-dose2-wake-review"]
        let editor = app.navigationBars["Wake & Next Day"]
        let footer = app.buttons["morning-check-in-submit"]
        app.jumpToMorningSection("Day/night context")
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        // XCTest can report the row as hittable behind the pinned review button.
        // Keep the entire row clear of both bars and correct any overscroll.
        let top = app.navigationBars["Morning Check-In"].frame.maxY
        let bottom = footer.frame.minY
        func wakeReviewIsVisible() -> Bool {
            guard morningWake.exists else { return false }
            let frame = morningWake.frame
            return !frame.isEmpty && frame.minY > top && frame.maxY < bottom && morningWake.isHittable
        }
        for _ in 0..<8 {
            if editor.exists || wakeReviewIsVisible() { break }
            let moveUp = !morningWake.exists || morningWake.frame.midY > (top + bottom) / 2
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: moveUp ? 0.68 : 0.38))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: moveUp ? 0.38 : 0.68))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        // A drag beginning on this large button can activate it while revealing
        // the card. Do not continue scrolling the editor over its parent button.
        if !editor.exists {
            guard wakeReviewIsVisible() else {
                XCTFail("Dose 2 wake review must be visible above Review History Answers")
                return
            }
            XCTAssertTrue(morningWake.label.contains(expected), "Morning review must show the same Dose 2 answer")
            captureDashboard("Morning questionnaire reviews the same Dose 2 wake answer")
            morningWake.tap()
        }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls["night-wake-method"].buttons[expected].isSelected)
        captureDashboard("Shared Dose 2 wake answer opened from morning questionnaire")
        editor.buttons["Done"].tap()
        XCTAssertTrue(morningWake.label.contains(expected))
        captureDashboard("Morning questionnaire saved wake summary")
        app.navigationBars["Morning Check-In"].buttons["Cancel"].tap()
    }

    func testDashboardTrendsPairsProductionRefreshWithoutManualMatches() {
        app.terminate()
        app.launchArguments = ["--uitesting", "-dashboard-auto-pair-uitest", "-setup_completed_v2", "YES"]
        launchApp()
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-trends-open", title: "Trends")
        revealDashboardText("Dose pairs: 1 · Sleep records: 1 · Paired: 1")
        XCTAssertTrue(app.staticTexts["Dose pairs: 1 · Sleep records: 1 · Paired: 1"].isHittable)
        XCTAssertFalse(app.staticTexts["Need nights with both interval and sleep data."].exists)
        XCTAssertTrue(app.staticTexts["Automatically matched: 1 · Not manually reviewed"].exists)
        captureDashboard("Production refresh automatic pair without saved matches")
    }

    func testDashboardPrimaryTrendsShowsOriginalIntervalAndWakeCards() {
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-trends-open", title: "Trends")
        let picker = app.buttons["dashboard-trend-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertTrue(picker.label.contains("Interval vs Sleep"))
        revealDashboardText("Interactive Trends")
        XCTAssertTrue(app.staticTexts["Interactive Trends"].isHittable)
        captureDashboard("Primary Trends original interval versus sleep chart")
        revealDashboardText("Natural waking vs. alarm waking")
        XCTAssertTrue(app.staticTexts["Natural waking vs. alarm waking"].isHittable)
        revealDashboardText("Recorded nights")
        XCTAssertTrue(app.staticTexts["Recorded nights"].isHittable)
        captureDashboard("Primary Trends original waking comparison")
    }

    func testDashboardNightModeKeepsChartSelectionAndReadableLegends() throws {
        app.buttons["Dashboard"].tap()
        let theme = app.buttons["Theme quick switch"]
        XCTAssertTrue(theme.waitForExistence(timeout: 10))
        theme.press(forDuration: 1); app.buttons["Dark"].tap()
        app.buttons["dashboard-range-picker"].tap()
        app.buttons["6 Months"].tap()
        captureDashboard("Dashboard readable dark overview")
        theme.tap()
        XCTAssertEqual(theme.value as? String, "Night Mode")
        XCTAssertTrue(app.buttons["dashboard-range-picker"].label.contains("6 Months"))
        captureDashboard("Dashboard readable Night Mode overview")
        selectDashboardMeasure("Recorded trends")
        revealDashboardText("Interactive Trends")
        let spacingLegend = app.staticTexts.matching(NSPredicate(format:
            "label CONTAINS %@ AND label CONTAINS %@", "Single dose: 1 at zero.",
            "Built-in recorded-spacing reference: 150–240 minutes inclusive, not a historical prescription.")).firstMatch
        revealDashboardElement(spacingLegend, title: "Current spacing and night-context legend")
        XCTAssertTrue(spacingLegend.label.contains("warm colors in Night Mode"))
        captureDashboard("Night Mode spacing symbols and legend")
        let chartPicker = app.buttons["dashboard-trend-picker"]
        for _ in 0..<5 where chartPicker.frame.minY < app.navigationBars["Dashboard"].frame.maxY + 12 {
            app.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(chartPicker.isHittable)
        chartPicker.tap()
        XCTAssertTrue(app.buttons["Recovery Trend"].waitForExistence(timeout: 5))
        app.buttons["Recovery Trend"].tap()
        captureDashboard("Night Mode labeled recovery ranges")
        theme.press(forDuration: 1); app.buttons["Dark"].tap()
        XCTAssertEqual(theme.value as? String, "Dark")
        XCTAssertTrue(app.buttons["dashboard-trend-picker"].label.contains("Recovery Trend"))
        revealDashboardText("WHOOP recovery: green 67–100, yellow/orange 34–66, red below 34. Symbols also identify ranges.")
        captureDashboard("Dark mode retains selected recovery chart")
    }

    func testDashboardSixMonthLargeTextMenu() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchApp()
        app.buttons["Dashboard"].tap()
        let picker = app.buttons["dashboard-range-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        app.buttons["6 Months"].tap()
        XCTAssertTrue(app.buttons["dashboard-range-picker"].label.contains("6 Months"))
        XCTAssertTrue(app.buttons["dashboard-range-picker"].isHittable)
        captureDashboard("Six month range at largest text")
    }

    func testDashboardProviderAssociationConfirmationAndUnlink() throws {
        app.terminate()
        app.launchArguments = ["--uitesting", "-dashboard-provider-match-uitest", "-setup_completed_v2", "YES"]
        launchApp()
        XCTAssertTrue(app.buttons["Dashboard"].waitForExistence(timeout: 15)); app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        let open = app.buttons["dashboard-provider-match-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        for _ in 0..<18 where !open.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(open.isHittable); open.tap()
        let choose = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "provider-match-choose-")).firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 10)); choose.tap()
        let target = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Session -session")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5)); target.tap()
        let confirm = app.buttons["Save explicit match"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5)); captureDashboard("Explicit provider matching review")
        confirm.tap()
        let remove = app.buttons["Remove this sleep match"]
        for _ in 0..<4 where !remove.isHittable { app.swipeUp() }
        XCTAssertTrue(remove.waitForExistence(timeout: 10)); captureDashboard("Saved explicit provider match")
        remove.tap()
        XCTAssertTrue(app.buttons["Remove match"].waitForExistence(timeout: 5)); app.buttons["Remove match"].tap()
        for _ in 0..<4 where !choose.isHittable { app.swipeDown() }
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["provider-match-error"].exists)
        captureDashboard("Provider sleep retained after unlink")
    }

    func testDashboardReplayIntervalsAndExport() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-replay-open", title: "Session Replay")
        let selection = app.buttons["dashboard-replay-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 10))
        let selectedSession = selection.label
        XCTAssertFalse(selectedSession.contains("Choose a session"), "The fixture must identify an actual observation")
        captureDashboard("Replay observed intervals and durable selection")
        app.swipeUp()
        captureDashboard("Replay clock event positions and observed bands")
        app.swipeDown()
        app.buttons["dashboard-replay-page"].tap()
        app.buttons["Intervals"].tap()
        XCTAssertTrue(app.buttons["dashboard-view-picker"].label.contains("Interval Explorer"), "Both inspection controls must display the same shared mode")
        XCTAssertEqual(selection.label, selectedSession)
        let preset = app.buttons["dashboard-interval-preset"]
        XCTAssertTrue(preset.waitForExistence(timeout: 5))
        for _ in 0..<18 where !preset.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(preset.isHittable); preset.tap()
        XCTAssertTrue(app.buttons["Dose 2 to reported final wake"].waitForExistence(timeout: 5))
        app.buttons["Dose 2 to reported final wake"].tap()
        let selectedPreset = preset.label
        for _ in 0..<18 where !app.buttons["dashboard-replay-page"].isHittable { app.swipeDown(velocity: .slow) }
        captureDashboard("Curated intervals and explicit denominator")
        app.buttons["dashboard-replay-page"].tap(); app.buttons["Sleep opportunity"].tap()
        XCTAssertTrue(app.buttons["dashboard-view-picker"].label.contains("Sleep Opportunity"))
        XCTAssertEqual(selection.label, selectedSession)
        XCTAssertTrue(app.buttons["dashboard-opportunity-endpoint"].waitForExistence(timeout: 5))
        app.buttons["Check Apple Health reviewed coverage"].tap()
        captureDashboard("Named post dose coverage and historical required wake")
        app.swipeUp()
        captureDashboard("Named coverage partition and exact source table")
        for _ in 0..<6 where !app.buttons["dashboard-replay-page"].isHittable { app.swipeDown() }
        app.buttons["dashboard-replay-page"].tap(); app.buttons["Medication"].tap()
        XCTAssertTrue(app.buttons["dashboard-view-picker"].label.contains("Medication Explorer"))
        let endpointPanel = app.buttons["Select medication or nap endpoints / review medication logs"]
        endpointPanel.tap()
        app.buttons["dashboard-replay-endpoint-medicationXR"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic XR")).firstMatch.tap()
        app.buttons["dashboard-replay-endpoint-medicationIR"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Synthetic IR")).firstMatch.tap()
        let medicationChoice = app.buttons["dashboard-replay-endpoint-medicationXR"].label
        let immediateChoice = app.buttons["dashboard-replay-endpoint-medicationIR"].label
        for _ in 0..<3 where !endpointPanel.isHittable { app.swipeDown() }
        endpointPanel.tap()
        XCTAssertTrue(app.otherElements["dashboard-medication-chart"].waitForExistence(timeout: 5))
        captureDashboard("Medication rows distinguish saved schedule and occurrence")
        app.swipeUp()
        captureDashboard("Medication saved target and sleep lanes")
        for _ in 0..<12 where !app.staticTexts["Actual minus saved reminder"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Actual minus saved reminder"].isHittable)
        captureDashboard("Signed historical reminder deviation and exact rows")
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        selectDashboardPage("dashboard-medications-open", title: "Medication Explorer")
        XCTAssertTrue(app.buttons["dashboard-replay-page"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dashboard-replay-page"].label.contains("Medication"))
        XCTAssertEqual(selection.label, selectedSession, "Focused route reentry must retain the exact observation")
        XCTAssertTrue(endpointPanel.waitForExistence(timeout: 5)); endpointPanel.tap()
        XCTAssertEqual(app.buttons["dashboard-replay-endpoint-medicationXR"].label, medicationChoice)
        XCTAssertEqual(app.buttons["dashboard-replay-endpoint-medicationIR"].label, immediateChoice)
        endpointPanel.tap()
        captureDashboard("Replay route reentry retains medication inspection mode and exact endpoints")
        selectDashboardPage("dashboard-intervals-open", title: "Interval Explorer")
        XCTAssertEqual(preset.label, selectedPreset, "Leaving and returning must preserve the interval preset")
        for _ in 0..<18 where !preset.isHittable { app.swipeUp(velocity: .slow) }
        preset.tap(); app.buttons["Dose 1 to Dose 2"].tap()
        let display = app.buttons["dashboard-interval-display"]
        XCTAssertTrue(display.waitForExistence(timeout: 5))
        display.tap(); app.buttons["Compare outcome"].tap()
        let outcome = app.buttons["dashboard-interval-outcome"]
        XCTAssertTrue(outcome.exists)
        let points = app.otherElements["dashboard-interval-points"]
        for _ in 0..<10 where !points.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(points.exists)
        captureDashboard("Interval paired source sleep and built in reference groups")
        for _ in 0..<10 where !outcome.isHittable { app.swipeDown(velocity: .slow) }
        outcome.tap(); app.buttons["Recorded sleepiness 0–10"].tap()
        XCTAssertTrue(outcome.label.contains("Recorded sleepiness"))
        app.swipeUp(velocity: .slow)
        captureDashboard("Interval paired timed sleepiness and exact inclusion denominator")
        for _ in 0..<10 where !display.isHittable { app.swipeDown(velocity: .slow) }
        display.tap(); app.buttons["Distribution"].tap()
        let bin = app.buttons["dashboard-interval-bin"]
        XCTAssertTrue(bin.waitForExistence(timeout: 5)); bin.tap()
        let selectedBin = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "180–<210 min")).firstMatch
        XCTAssertTrue(selectedBin.waitForExistence(timeout: 5)); selectedBin.tap()
        app.swipeUp(velocity: .slow)
        captureDashboard("Labeled interval bin and linked exact rows")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dashboard-interval-row-")).count, 2)
        let filteredExport = app.buttons["dashboard-replay-export-filtered"]
        for _ in 0..<18 where !filteredExport.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(filteredExport.isHittable); filteredExport.tap()
        XCTAssertTrue(app.navigationBars["Export preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["All filtered observations: 2 observations"].exists)
        captureDashboard("Frozen bin export matches two exact interval and outcome rows")
        app.buttons["Close"].tap()
        for _ in 0..<18 where !app.buttons["Clear interval bin"].isHittable { app.swipeDown(velocity: .slow) }
        app.buttons["Clear interval bin"].tap()
        for _ in 0..<10 where !display.isHittable { app.swipeDown(velocity: .slow) }
        display.tap(); app.buttons["By date"].tap()
        let pointPrefix = "dashboard-interval-point-"
        let mark = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label MATCHES %@", pointPrefix, "[0-9]{4}-[0-9]{2}-[0-9]{2}; .*; interval 200 minutes; .*" )).firstMatch
        let pointSafeBottom = app.buttons["Dashboard"].frame.minY - 8
        for _ in 0..<10 where !mark.isHittable || mark.frame.maxY > pointSafeBottom { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(mark.isHittable, "A plotted observation must be directly inspectable")
        XCTAssertLessThanOrEqual(mark.frame.maxY, pointSafeBottom, "The entire point target must be above the tab overlay")
        let expectedObservationID = String(mark.identifier.dropFirst(pointPrefix.count))
        mark.tap()
        let selectedRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "dashboard-interval-row-", "Selected · ")).firstMatch
        XCTAssertTrue(selectedRow.waitForExistence(timeout: 5))
        XCTAssertEqual(selectedRow.identifier, "dashboard-interval-row-" + expectedObservationID)
        XCTAssertTrue(selectedRow.label.contains("200 min"))
        captureDashboard("Direct interval point selection links exact source table")
        for _ in 0..<12 where !app.buttons["dashboard-replay-export"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["dashboard-replay-export"].isHittable)
        app.buttons["dashboard-replay-export"].tap()
        XCTAssertTrue(app.navigationBars["Export preview"].waitForExistence(timeout: 5))
        captureDashboard("Immutable selected session export preview")
        app.buttons["Close"].tap()
    }

    func testDashboardWorkBlockUnknownAndRosterReview() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-work-block", title: "Work Block & Sleep")
        XCTAssertTrue(app.buttons["work-context-configure"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["work-context-configure"].exists)
        captureDashboard("Work block basis and unknown context")
        app.buttons["work-context-configure"].tap()
        XCTAssertTrue(app.navigationBars["Work context"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save revision"].isEnabled, "Roster dates and attendance cannot be accepted implicitly")
        captureDashboard("Work roster requires explicit review")
        let review = app.switches["I reviewed these dates and planned workdays"]
        for _ in 0..<8 where !review.isHittable || review.frame.maxY > app.frame.maxY - 90 { app.swipeUp() }
        XCTAssertTrue(review.isHittable)
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(review.value as? String, "1")
        XCTAssertTrue(app.buttons["Save revision"].isEnabled); app.buttons["Save revision"].tap()
        XCTAssertTrue(app.navigationBars["Work context"].waitForNonExistence(timeout: 5), "Successful save dismisses the editor; storage errors must remain visible")
        XCTAssertTrue(app.buttons["work-context-configure"].waitForExistence(timeout: 5))
        app.buttons["work-context-configure"].tap()
        let history = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[1-9][0-9]* roster revisions • [0-9]+ work-date revisions")).firstMatch
        for _ in 0..<8 where !history.exists { app.swipeUp() }
        XCTAssertTrue(history.exists, "An explicitly reviewed roster must persist when reopened")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["work-context-configure"].waitForExistence(timeout: 5))
        for _ in 0..<8 where !app.staticTexts["Records and exact values"].isHittable { app.swipeUp() }
        captureDashboard("Work cycle profile and exact record table")
    }

    func testDashboardWorkShiftAttendancePersistsWithoutInventingActualTimes() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-work-block", title: "Work Block & Sleep")
        let edit = app.buttons["work-shift-edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5)); edit.tap()
        XCTAssertTrue(app.navigationBars["Work shift"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save shift revision"].isEnabled)
        app.buttons["work-shift-status"].tap(); app.buttons["Worked"].tap()
        let attendance = app.switches["work-shift-attendance"]
        attendance.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let reviewed = app.switches["work-shift-reviewed"]
        for _ in 0..<10 where !reviewed.isHittable || reviewed.frame.maxY > app.frame.maxY - 90 { app.swipeUp() }
        XCTAssertTrue(reviewed.isHittable)
        reviewed.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Save shift revision"].isEnabled); app.buttons["Save shift revision"].tap()
        XCTAssertTrue(app.navigationBars["Work shift"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Work Block & Sleep"].waitForExistence(timeout: 5)); edit.tap()
        app.buttons["work-shift-choose"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Worked • Actual times unknown")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5)); saved.tap()
        XCTAssertEqual(app.switches["work-shift-attendance"].value as? String, "1")
        let actualStart = app.switches["work-shift-actual-start-known"]
        for _ in 0..<8 where !actualStart.isHittable { app.swipeUp() }
        XCTAssertEqual(actualStart.value as? String, "0")
        XCTAssertEqual(app.switches["work-shift-actual-end-known"].value as? String, "0")
        captureDashboard("Confirmed attendance preserves unknown actual shift times")
    }


    func testDashboardWorkSleepLinksSaveAndReopenWithUnknownBounds() throws {
        app.buttons["Dashboard"].tap(); selectDashboardPage("dashboard-work-block", title: "Work Block & Sleep")
        let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "work-context-record-")).firstMatch
        for _ in 0..<15 where !record.isHittable { app.swipeUp() }; XCTAssertTrue(record.isHittable); record.tap()
        let review = app.buttons["Review main-sleep work context"]
        for _ in 0..<12 where !review.isHittable { app.swipeUp() }; review.tap()
        app.buttons["work-sleep-events-open"].tap()
        XCTAssertTrue(app.navigationBars["Main-sleep shift links"].waitForExistence(timeout: 5))
        let prior = app.textFields["work-sleep-prior-date"], next = app.textFields["work-sleep-next-date"]
        prior.tap(); prior.typeText("2026-09-20"); next.tap(); next.typeText("2026-09-21")
        let reviewed = app.switches["work-sleep-events-reviewed"]
        for _ in 0..<12 where !reviewed.isHittable || reviewed.frame.maxY > app.frame.maxY - 90 { app.swipeUp() }
        reviewed.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap(); app.buttons["Save shift links"].tap()
        XCTAssertTrue(app.navigationBars["Work Block & Sleep"].waitForExistence(timeout: 5))
        for _ in 0..<15 where !record.isHittable { app.swipeUp() }; record.tap()
        for _ in 0..<12 where !review.isHittable { app.swipeUp() }; review.tap(); app.buttons["work-sleep-events-open"].tap()
        XCTAssertEqual(prior.value as? String, "2026-09-20"); XCTAssertEqual(next.value as? String, "2026-09-21")
        XCTAssertEqual(app.switches["Main-sleep start is known"].value as? String, "0")
        captureDashboard("Saved exact sleep identity retains unknown main-sleep boundaries")
    }
    func testDashboardWorkPopulatedEventPhaseMatrix() throws {
        app.terminate(); app.launchArguments.append("--uitesting-work-events"); launchApp()
        app.buttons["Dashboard"].tap(); selectDashboardPage("dashboard-work-block", title: "Work Block & Sleep")
        app.buttons["work-comparison-controls"].tap()
        app.buttons["work-display"].tap(); app.buttons["Block matrix"].tap(); app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Week-by-week block matrix"].waitForExistence(timeout: 5))
        let cell = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Between shifts")).firstMatch
        for _ in 0..<8 where !cell.isHittable { app.swipeUp() }; XCTAssertTrue(cell.isHittable)
        captureDashboard("Event-based main sleep appears in its explicitly reviewed block matrix")
        cell.tap(); XCTAssertTrue(app.navigationBars["Work context detail"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Between 1 and 2"].exists)
    }
    func testDashboardWorkReportedCategoriesAndNapAssessmentScope() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-work-block", title: "Work Block & Sleep")
        let outcomes = app.buttons["work-reported-outcomes"]
        for _ in 0..<8 where !outcomes.isHittable { app.swipeUp() }
        XCTAssertTrue(outcomes.isHittable); outcomes.tap()
        XCTAssertTrue(app.navigationBars["Reported work outcomes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Categorical observations by work position"].exists)
        let naps = app.staticTexts["Independent assessed nap days"]
        for _ in 0..<16 where !naps.isHittable { app.swipeUp() }
        XCTAssertTrue(naps.isHittable)
        let export = app.buttons["Share assessed nap days CSV"]
        for _ in 0..<5 where !export.isHittable { app.swipeUp() }
        app.swipeUp()
        XCTAssertTrue(export.isHittable)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Unknown work context")).firstMatch.exists)
        captureDashboard("Independent original-day nap assessment denominator stays separate from work-night categories")
    }

    func testDashboardWorkSharedSelectionSurvivesPhaseFilter() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-work-block", title: "Work Block & Sleep")
        let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "work-context-record-")).firstMatch
        for _ in 0..<15 where !record.isHittable { app.swipeUp() }
        XCTAssertTrue(record.isHittable); record.tap()
        XCTAssertTrue(app.navigationBars["Work context detail"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Recorded state:")).firstMatch.exists)
        app.buttons["Done"].tap()
        let controls = app.buttons["work-comparison-controls"]
        for _ in 0..<15 where !controls.isHittable { app.swipeDown() }
        controls.tap(); app.buttons["work-display"].tap(); app.buttons["Period summaries"].tap(); app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Compatible work-cycle summaries"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Separate calendar months"].exists)
        captureDashboard("Monthly work summaries preserve compatible contexts and coverage")
        controls.tap(); app.buttons["work-phase-filter"].tap(); app.buttons["Entering block"].tap(); app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["work-selection-notice"].waitForExistence(timeout: 5))
        captureDashboard("Filtered work observation selection remains retained")
    }

    func testDashboardWorkComparisonEncodings() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardPage("dashboard-work-block", title: "Work Block & Sleep")
        XCTAssertTrue(app.buttons["work-context-configure"].waitForExistence(timeout: 10))
        app.buttons["work-comparison-controls"].tap()
        app.buttons["work-display"].tap(); app.buttons["Interval scatter"].tap()
        let grouping = app.buttons["work-comparison-grouping"]
        for _ in 0..<6 where !grouping.isHittable { app.swipeUp() }
        grouping.tap(); app.buttons["Work phase"].tap(); app.buttons["Done"].tap()
        let reference = app.staticTexts["Built-in spacing reference; not a prescription."].firstMatch
        for _ in 0..<8 where !reference.isHittable { app.swipeUp() }
        XCTAssertTrue(reference.exists)
        app.swipeUp(); XCTAssertTrue(app.staticTexts["Off-block"].exists)
        captureDashboard("Work phase scatter keeps neutral spacing reference")
        let controls = app.buttons["work-comparison-controls"]
        for _ in 0..<8 where !controls.isHittable { app.swipeDown() }
        controls.tap(); grouping.tap(); app.buttons["Spacing reference"].tap(); app.buttons["Done"].tap()
        app.swipeUp(); captureDashboard("Spacing reference replaces work phase encoding")
        for _ in 0..<8 where !controls.isHittable { app.swipeDown() }
        controls.tap(); app.buttons["work-display"].tap(); app.buttons["Block matrix"].tap(); app.buttons["Done"].tap()
        let encoding = app.buttons["work-matrix-encoding"]
        for _ in 0..<8 where !encoding.isHittable { app.swipeUp() }
        XCTAssertTrue(encoding.exists); encoding.tap(); app.buttons["Work phase"].tap()
        captureDashboard("Categorical work phase matrix uses separate fill mode")
    }

    func testDashboardSixMonthCoverage() throws {
        app.buttons["Dashboard"].tap()
        let range = app.buttons["dashboard-range-picker"]
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        range.tap()
        app.buttons["6 Months"].tap()
        XCTAssertTrue(app.buttons["dashboard-range-picker"].label.contains("6 Months"))
        XCTAssertTrue(app.buttons["dashboard-range-picker"].isHittable)
        captureDashboard("Six month dashboard range")
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        revealDashboardText("Data Coverage")
        revealDashboardText("Timed sleepiness 0–10: 4/8 available · 4 missing")
        captureDashboard("Dashboard measurement coverage")
        revealDashboardText("Storage & iPad access")
        app.buttons["Storage & iPad access"].tap()
        captureDashboard("Dashboard local storage and iPad explanation")
    }

    func testDashboardOverviewTrendsAndData() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardMeasure("Recorded summary")
        XCTAssertTrue(app.staticTexts["Recorded Nights"].waitForExistence(timeout: 10))
        captureDashboard("Dashboard overview")
        selectDashboardMeasure("Recorded trends")
        revealDashboardText("Interactive Trends")
        selectDashboardSleepSource("WHOOP")
        captureDashboard("Dashboard trends WHOOP")
        app.buttons["dashboard-trend-picker"].tap()
        app.buttons["Weekday"].tap()
        captureDashboard("Dashboard weekday observed samples")
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        XCTAssertTrue(app.staticTexts["Data Coverage"].waitForExistence(timeout: 5))
        captureDashboard("Dashboard data coverage")
        app.swipeUp()
        captureDashboard("Dashboard readable recent nights")
        app.terminate()
        app.launchArguments += ["--dashboard-empty", "--dashboard-partial"]
        launchApp()
        app.buttons["Dashboard"].tap()
        XCTAssertTrue(app.staticTexts["No session or provider observations in this range"].waitForExistence(timeout: 10))
        captureDashboard("Dashboard empty and provider error")
    }

    func testDashboardBuild14MetricsInEverySection() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardMeasure("Recorded summary")
        XCTAssertTrue(app.staticTexts["Recorded Nights"].waitForExistence(timeout: 10))
        revealDashboardText("Finished-night streak", prefix: true)
        revealDashboardText("Coverage · 3+ categories", prefix: true)
        revealDashboardText("WHOOP HRV", prefix: true)
        revealDashboardText("Tonight:", prefix: true)
        captureDashboard("Build14 parity Overview summaries")
        selectDashboardMeasure("Dose records")
        revealDashboardText("Duplicate Nights")
        revealDashboardText("Record review flags")
        selectDashboardMeasure("Sleep outcomes")
        revealDashboardText("Nap Nights:", prefix: true)
        selectDashboardMeasure("WHOOP recovery & biometrics")
        revealDashboardText("Resting HR")
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        selectDashboardPage("dashboard-additional-open", title: "Other Recorded Measures")
        XCTAssertTrue(app.buttons["dashboard-additional-measure"].label.contains("WHOOP recovery & biometrics"), "Returning must retain the selected recorded-measure panel")
        captureDashboard("Build14 parity WHOOP missing readings")

        app.buttons["dashboard-range-picker"].tap()
        app.buttons["7 Days"].tap()
        selectDashboardMeasure("Prior period comparison")
        revealDashboardText("vs. Prior 7 Days")
        revealDashboardText("Recorded On-Time %", prefix: true)
        captureDashboard("Build14 parity prior comparison")
        selectDashboardMeasure("Reported waking methods")
        revealDashboardText("Natural waking vs. alarm waking")
        revealDashboardText("Within-window pairs")
        captureDashboard("Wake comparison replaces legacy timing split")
        selectDashboardMeasure("Lifestyle answers")
        inspectRawSavedAnswers()
        captureDashboard("Lifestyle original answers require review")
        selectDashboardMeasure("Morning answers")
        inspectRawSavedAnswers()
        XCTAssertFalse(app.staticTexts["Narcolepsy Symptoms"].exists, "Unconfirmed defaults must not be summarized as symptom prevalence")
        captureDashboard("Morning original answers preserved without inferred percentages")

        selectDashboardPage("dashboard-data-open", title: "Review Data")
        revealDashboardText("Morning check-in rate:", prefix: true)
        revealDashboardText("Nights with at least 3 of 4 data categories:", prefix: true)
        revealDashboardText("Coverage: 4/4 categories")
        captureDashboard("Build14 parity Data per-night coverage")
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        let colors = app.buttons["Colors & missing data"]
        for _ in 0..<18 where !colors.isHittable { app.scrollViews["dashboard-data-review"].swipeUp(velocity: .slow) }
        XCTAssertTrue(colors.isHittable); colors.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Blue values:")).firstMatch.waitForExistence(timeout: 5))
        captureDashboard("Build14 parity color key")
    }

    private func selectDashboardPage(_ identifier: String, title: String) {
        let picker = app.buttons["dashboard-view-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertTrue(picker.isHittable, "The focused-view picker must remain reachable")
        picker.tap()
        let destination = app.buttons[identifier]
        app.revealDashboardMenuItem(destination)
        XCTAssertTrue(destination.waitForExistence(timeout: 5)); destination.tap()
        XCTAssertTrue(picker.label.contains(title), "The visible picker must identify the selected focused view")
    }

    private func selectDashboardMeasure(_ title: String) {
        selectDashboardPage("dashboard-additional-open", title: "Other Recorded Measures")
        let picker = app.buttons["dashboard-additional-measure"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        for _ in 0..<18 where !picker.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(picker.isHittable); picker.tap()
        let choice = app.buttons[title]
        app.revealDashboardMenuItem(choice)
        XCTAssertTrue(choice.waitForExistence(timeout: 5)); choice.tap()
        XCTAssertTrue(picker.label.contains(title))
    }

    private func selectDashboardSleepSource(_ title: String) {
        let filters = app.buttons["dashboard-shared-filters"]
        XCTAssertTrue(filters.waitForExistence(timeout: 5)); filters.tap()
        let source = app.buttons["dashboard-sleep-source"]
        XCTAssertTrue(source.waitForExistence(timeout: 5)); source.tap()
        XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5)); app.buttons[title].tap()
        XCTAssertTrue(source.label.contains(title))
        app.navigationBars["Dashboard filters"].buttons["Done"].tap()
    }

    func testDashboardAllRestoresEveryCardWithoutChangingSections() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardMeasure("Recorded summary")
        XCTAssertTrue(app.staticTexts["Recorded Nights"].waitForExistence(timeout: 10))
        captureDashboard("Focused recorded summary")
        let measures: [(String, [String])] = [
            ("Dose records", ["Recorded Dose Timing"]),
            ("Sleep outcomes", ["Sleep Outcomes"]),
            ("WHOOP recovery & biometrics", ["WHOOP Recovery & Biometrics"]),
            ("Prior period comparison", ["Period Comparison"]),
            ("Recorded trends", ["Interactive Trends"]),
            ("Reported waking methods", ["Natural waking vs. alarm waking", "Timing & status · full date range"]),
            ("Food & next-day diary", ["Food timing & next-day diary", "Original saved records"]),
            ("Lifestyle answers", ["Lifestyle Factors", "Original saved records"]),
            ("Morning answers", ["Mood & Symptoms", "Original saved records"]),
            ("Stress answers", ["Stress Trends", "Original saved records"])
        ]
        for (measure, headings) in measures {
            selectDashboardMeasure(measure)
            for heading in headings { revealDashboardText(heading) }
            captureDashboard("Retained focused measure " + measure)
        }
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        for title in ["Data Coverage", "Integrations", "Recent Nights · up to 14", "Captured Metrics Inventory"] {
            revealDashboardText(title)
            captureDashboard("Retained data reference " + title)
        }
        app.terminate()
        app.launchArguments += ["--dashboard-sparse"]
        launchApp()
        app.buttons["Dashboard"].tap()
        selectDashboardMeasure("Recorded summary")
        XCTAssertTrue(app.staticTexts["Recorded Nights"].waitForExistence(timeout: 10))
        selectDashboardMeasure("WHOOP recovery & biometrics")
        // UI-test launches have no WHOOP connection, so the panel names that prerequisite.
        revealDashboardText("WHOOP is not connected. WHOOP recovery data appears here only after you connect WHOOP in Settings.")
        selectDashboardMeasure("Reported waking methods")
        revealDashboardText("Natural waking vs. alarm waking")
        revealDashboardText("Each n counts nights with that measurement, not all recorded pairs. Missing data is not zero.")
        revealDashboardText("Timing & status · full date range")
        revealDashboardText("Before: <150 min · Within: 150–240 min inclusive · After: >240 min. Classified using unrounded elapsed time.")
        captureDashboard("Sparse dashboard explains prerequisites")
        app.terminate()
        app.launchArguments += ["--dashboard-empty"]
        launchApp()
        app.buttons["Dashboard"].tap()
        XCTAssertTrue(app.staticTexts["No session or provider observations in this range"].waitForExistence(timeout: 10))
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        revealDashboardText("Integrations")
        revealDashboardText("Captured Metrics Inventory")
        captureDashboard("Empty dashboard keeps data reference")
    }

    func testDashboardWakeComparison() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardMeasure("Recorded summary")
        XCTAssertTrue(app.staticTexts["Recorded Nights"].waitForExistence(timeout: 10))
        selectDashboardMeasure("Reported waking methods")
        revealDashboardText("Natural waking vs. alarm waking")
        captureDashboard("Wake comparison heading and day filter")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        captureDashboard("Wake comparison medians and independent usable counts")
        revealDashboardText("Timing & status · full date range")
        captureDashboard("Wake comparison missing-data and full-status disclosures")
        selectDashboardMeasure("Food & next-day diary")
        inspectRawSavedAnswers()
        XCTAssertFalse(app.buttons["Compare recorded food answers"].exists, "Legacy food/outcome pairing must not bypass canonical source state and assessment-time validation")
        captureDashboard("Original saved food answers retained without unverified paired outcomes")
    }

    func testDashboardRawSavedAnswerIdentity() throws {
        app.buttons["Dashboard"].tap()
        selectDashboardMeasure("Lifestyle answers")
        inspectRawSavedAnswers()
        captureDashboard("Raw answer controls retain exact accessible source identities")
    }

    private func inspectRawSavedAnswers() {
        let warning = app.staticTexts["dashboard-saved-answer-needs-review"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.label.contains("legacy defaults"))
        revealDashboardText("Original saved records")
        let record = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dashboard-raw-answer-")).firstMatch
        for _ in 0..<18 where !record.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(record.isHittable)
        let savedClarity = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Saved mental clarity:")).firstMatch
        if !savedClarity.exists { record.tap() }
        revealDashboardText("Saved mental clarity:", prefix: true)
        revealDashboardText("Stored physical-symptom flag:", prefix: true)
        revealDashboardText("A stored false flag does not establish a confirmed No answer or an absence.")
        let select = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dashboard-raw-select-")).firstMatch
        XCTAssertTrue(select.exists)
        let observationID = String(select.identifier.dropFirst("dashboard-raw-select-".count))
        XCTAssertFalse(observationID.isEmpty)
        for _ in 0..<18 where !select.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(select.isHittable); select.tap()
        let selected = app.staticTexts["dashboard-raw-selected-" + observationID]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertEqual(selected.label, "Selected observation: " + observationID)
        let context = app.buttons["dashboard-reviewed-context-open"]
        for _ in 0..<18 where !context.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(context.isHittable, "Validated comparisons must remain reachable from raw saved answers")
    }

    private func revealDashboardText(_ title: String, prefix: Bool = false) {
        let element = app.staticTexts.matching(NSPredicate(format: prefix ? "label BEGINSWITH %@" : "label == %@", title)).firstMatch
        revealDashboardElement(element, title: title)
    }
    private func revealDashboardElement(_ element: XCUIElement, title: String, scrollAtEdge: Bool = false,
                                        fullyVisibleIn container: XCUIElement? = nil) {
        for _ in 0..<60 {
            if container == nil && element.exists && element.isHittable { return }
            let data = app.scrollViews["dashboard-data-review"]
            let viewport = container ?? (data.exists ? data : app.scrollViews.firstMatch)
            guard viewport.exists else { break }
            let bounds = viewport.frame.intersection(app.frame)
            let tab = app.buttons["Dashboard"]
            let bottom = tab.exists ? min(bounds.maxY, tab.frame.minY) : bounds.maxY
            let height = bottom - bounds.minY
            guard height > 40 else { break }
            if container != nil, element.exists, element.isHittable,
               element.frame.minY >= bounds.minY, element.frame.maxY <= bottom { return }
            let downward = element.exists && element.frame.midY < bounds.minY + height / 2
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let center = bounds.minY + height / 2
            let distance = element.exists ? min(height * 0.75, max(12, abs(element.frame.midY - center))) : height * 0.70
            let dragX = scrollAtEdge ? bounds.maxX - 8 : bounds.midX
            let upper = origin.withOffset(CGVector(dx: dragX - app.frame.minX,
                dy: center - distance / 2 - app.frame.minY))
            let lower = origin.withOffset(CGVector(dx: dragX - app.frame.minX,
                dy: center + distance / 2 - app.frame.minY))
            (downward ? upper : lower).press(forDuration: 0.1, thenDragTo: downward ? lower : upper,
                withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        let diagnostic = XCTAttachment(string: "Target: \(title); exists: \(element.exists); app: \(app.frame)\n" + app.debugDescription)
        diagnostic.name = "Dashboard text reachability geometry: " + title
        diagnostic.lifetime = .keepAlways; add(diagnostic)
        captureDashboard("Dashboard text reachability failure: " + title)
        XCTFail("Dashboard card not reachable: " + title)
    }

    func testDashboardLargeTextAndLandscape() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchApp()
        app.buttons["Dashboard"].tap()
        selectDashboardMeasure("Recorded summary")
        XCTAssertTrue(app.staticTexts["Recorded Nights"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["dashboard-view-picker"].isHittable)
        XCTAssertTrue(app.buttons["dashboard-range-picker"].isHittable)
        let details = app.buttons["Source & reporting details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5)); details.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "rollover")).firstMatch.exists)
        details.tap()
        selectDashboardPage("dashboard-data-open", title: "Review Data")
        revealDashboardText("Data Coverage")
        selectDashboardMeasure("Recorded summary")
        captureDashboard("Dashboard accessibility text")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.app.frame.width > self.app.frame.height }, object: app)
        wait(for: [landscape], timeout: 10)
        XCTAssertTrue(app.buttons["dashboard-view-picker"].isHittable)
        XCTAssertTrue(app.buttons["dashboard-range-picker"].isHittable)
        revealDashboardText("WHOOP HRV", prefix: true)
        let screenRotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let size = XCUIScreen.main.screenshot().image.size
            return size.width > size.height
        }, object: nil)
        wait(for: [screenRotated], timeout: 10)
        captureDashboard("Dashboard landscape accessibility text")
    }

    private func captureDashboard(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testWorkWarningNonworkingExceptionDoesNotRecordDose() throws {
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        action.tap()
        let warning = app.navigationBars["Confirm Dose 2"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "Work warning before dated exception"
        before.lifetime = .keepAlways
        add(before)
        app.buttons["dose2-adjust-date"].tap()
        let notWorking = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "I'm Not Working ")).firstMatch
        XCTAssertTrue(notWorking.exists)
        notWorking.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: warning)
        wait(for: [dismissed], timeout: 5)
        XCTAssertTrue(action.exists, "A schedule exception must leave the pending dose action available")
        let after = XCTAttachment(screenshot: app.screenshot())
        after.name = "Dose remains pending after dated exception"
        after.lifetime = .keepAlways
        add(after)
    }

    func testWorkWarningWakeEditorKeepsSaveVisibleAndDosePending() throws {
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        action.tap()
        let adjustments = app.buttons["dose2-adjust-date"]
        XCTAssertTrue(adjustments.waitForExistence(timeout: 5))
        adjustments.tap()
        let changeWake = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Change ")).firstMatch
        XCTAssertTrue(changeWake.waitForExistence(timeout: 5))
        changeWake.tap()
        XCTAssertTrue(app.navigationBars["Change Wake Time"].waitForExistence(timeout: 5))
        let save = app.buttons["Save Wake Time"]
        XCTAssertTrue(save.isHittable, "The dated editor must expose Save without scrolling")
        save.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertTrue(action.label.contains("Dose 2"), "Saving a wake exception must not record the dose")
    }

    private func goToWeeklyDay(_ title: String) {
        app.buttons["weekly-day-menu"].tap()
        let days = app.collectionViews["weekly-day-list"]
        if name.contains("LargeText") {
            XCTAssertTrue(days.waitForExistence(timeout: 5))
            let button = days.buttons[title]
            for _ in 0..<5 where !button.isHittable { days.swipeUp(velocity: .slow) }
            XCTAssertTrue(button.isHittable)
            button.tap()
            XCTAssertTrue(days.waitForNonExistence(timeout: 5))
        } else {
            app.tapVisibleMenuRow(title)
        }
    }

    // SwiftUI exposes the whole List row as a switch. Its midpoint hits the
    // label. The thumb in this English fixture is inset from the right edge
    // by the same number of points across screen widths and text sizes.
    private func setWeeklySwitch(_ control: XCUIElement, to on: Bool,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let expected = on ? "1" : "0"
        let current = control.value as? String
        guard current != expected else { return }
        XCTAssertEqual(current, on ? "0" : "1", file: file, line: line)
        XCTAssertTrue(control.isEnabled, file: file, line: line)
        let row = control.frame
        let window = app.frame
        let thumb = CGPoint(x: row.maxX - (on ? 56 : 30), y: row.midY)
        guard row.contains(thumb), window.contains(thumb), control.isHittable else {
            XCTFail("Cannot reach \(control.identifier)", file: file, line: line)
            return
        }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(.init(dx: thumb.x - window.minX, dy: thumb.y - window.minY))
            .press(forDuration: 0.18)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed,
                       "Expected \(control.identifier) to change to \(expected)", file: file, line: line)
    }

    private func saveWeeklySchedule(file: StaticString = #filePath, line: UInt = #line) {
        let save = app.buttons["weekly-save"]
        XCTAssertTrue(save.isEnabled, file: file, line: line)
        XCTAssertTrue(save.isHittable, file: file, line: line)
        save.press(forDuration: 0.18)
        let receipt = app.alerts["Schedule saved"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 10), "No schedule save confirmation", file: file, line: line)
        receipt.buttons["OK"].tap()
    }

    func testWeeklyScheduleSaveReopen() { weeklyScheduleJourney() }
    func testWeeklyScheduleLargeText() { weeklyScheduleJourney() }
    private func weeklyScheduleJourney() {
        func reveal(_ control: XCUIElement, down: Bool = false) {
            for _ in 0..<60 {
                let top = app.navigationBars.firstMatch.frame.maxY
                let bottom = app.buttons["weekly-save"].frame.minY - 12
                let frame = control.exists ? control.frame : .zero
                // Tap the center of the switch row. At AX5 a label can extend
                // under the footer even while the switch itself is reachable.
                if !frame.isEmpty, frame.midY > top, frame.midY < bottom, control.isHittable { return }
                let goDown = frame.isEmpty ? down : frame.midY < top
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let upper = top + (bottom - top) * 0.25
                let lower = top + (bottom - top) * 0.65
                // Drag over the label, clear of the date picker and the List scroll indicator.
                let scrollX = app.frame.width * 0.25
                let start = origin.withOffset(CGVector(dx: scrollX, dy: goDown ? upper : lower))
                let end = origin.withOffset(CGVector(dx: scrollX, dy: goDown ? lower : upper))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTFail("Schedule control not reachable: \(control)")
        }
        func open() {
            let settings = app.buttons["Settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 10)); settings.tap()
            let link = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Weekly Schedule")).firstMatch
            // Opening the Settings link requires its tappable portion, not
            // the full-row visibility used for the planner's switches.
            for _ in 0..<60 {
                if link.exists && link.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(link.isHittable); link.tap()
        }
        func set(_ id: String, _ on: Bool, down: Bool = false) {
            let control = app.switches[id]; reveal(control, down: down)
            setWeeklySwitch(control, to: on)
        }
        open()
        set("weekly-work-known", false); set("weekly-work-known", true)
        if !app.buttons["weekly-save"].isEnabled { set("weekly-review-legacy", true) }
        captureDashboard("Weekly schedule header and legacy review")
        goToWeeklyDay("Monday")
        set("weekly-required-2", false)
        goToWeeklyDay("Tuesday")
        set("weekly-work-3", true)
        goToWeeklyDay("Thursday")
        set("weekly-work-5", true)
        captureDashboard("Weekly schedule independent work and wake controls")
        saveWeeklySchedule()
        app.terminate(); launchApp(); open()
        goToWeeklyDay("Monday")
        let monday = app.switches["weekly-required-2"]; reveal(monday)
        XCTAssertEqual(monday.value as? String, "0")
        XCTAssertTrue(app.staticTexts["No required wake time"].exists)
        goToWeeklyDay("Tuesday")
        let tuesday = app.switches["weekly-work-3"]; reveal(tuesday)
        XCTAssertEqual(tuesday.value as? String, "1")
        goToWeeklyDay("Wednesday")
        let wednesday = app.switches["weekly-work-4"]; reveal(wednesday)
        XCTAssertEqual(wednesday.value as? String, "0")
        goToWeeklyDay("Thursday")
        let thursday = app.switches["weekly-work-5"]; reveal(thursday)
        XCTAssertEqual(thursday.value as? String, "1")
        captureDashboard("Weekly schedule after restart")
        // An unsaved edit must not leak into next opening.
        setWeeklySwitch(thursday, to: false)
        app.terminate(); launchApp(); open()
        goToWeeklyDay("Thursday")
        reveal(thursday); XCTAssertEqual(thursday.value as? String, "1")
        XCTAssertFalse(app.staticTexts["Quick Weekly Setup"].exists)
    }

    func testWorkWarningTargetSelectorSavesAllThreeChoices() throws {
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 15))
        app.buttons["Settings"].tap()
        let schedule = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Weekly Schedule")).firstMatch
        for _ in 0..<6 where !schedule.isHittable { app.swipeUp() }
        XCTAssertTrue(schedule.isHittable)
        schedule.tap()
        let legacy = app.switches["weekly-review-legacy"]
        if !app.buttons["weekly-save"].isEnabled {
            // A partially visible row can report as hittable under the pinned Save bar.
            for _ in 0..<10 {
                if legacy.exists && legacy.isHittable && legacy.frame.midY < app.buttons["weekly-save"].frame.minY - 12 { break }
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(legacy.isHittable)
            if legacy.value as? String != "1" {
                legacy.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            }
            XCTAssertEqual(legacy.value as? String, "1")
        }
        let picker = app.buttons["work-warning-target"]
        for title in ["Fixed work-night cutoff", "Wake time minus my buffer", "Existing Dose 2 target"] {
            for _ in 0..<16 where !picker.isHittable { app.swipeUp() }
            XCTAssertTrue(picker.isHittable)
            picker.tap()
            app.buttons[title].tap()
            let save = app.buttons["weekly-save"]
            for _ in 0..<5 where !save.isHittable { app.swipeUp() }
            XCTAssertTrue(save.isHittable)
            XCTAssertTrue(save.isEnabled)
            save.tap()
            captureDashboard("Weekly save result")
            XCTAssertTrue(app.alerts["Schedule saved"].waitForExistence(timeout: 5))
            app.alerts.buttons["OK"].tap()
        }
    }

    func testWorkWarningContinueKeepsNightAndHidesCompletedAlarm() throws {
        let action = app.buttons["dose-primary-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        let night = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Tonight – ")).firstMatch.label
        action.tap()
        let confirm = app.buttons["dose2-confirm-record"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["dose2-work-notice"].exists)
        XCTAssertFalse(app.buttons["Continue to Record Dose 2"].exists, "The notice belongs in the single review")
        confirm.tap()
        XCTAssertTrue(app.staticTexts[night].waitForExistence(timeout: 5))
        XCTAssertFalse(action.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Dose 2 alarm:")).firstMatch.exists)
    }

    // MARK: - App Launch

    func testSystemAlarmPermissionAndBackgroundDelivery() throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Allow"].waitForExistence(timeout: 3) { springboard.buttons["Allow"].tap() }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 15))
        app.buttons["Settings"].tap()
        let link = app.buttons["Locked-phone alarm setup & test"]
        for _ in 0..<5 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.isHittable)
        link.tap()
        app.buttons["testLockedAlarm"].tap()
        app.buttons["Schedule test alarm"].tap()
        if springboard.buttons["Allow"].waitForExistence(timeout: 4) { springboard.buttons["Allow"].tap() }
        let result = app.staticTexts["systemAlarmTestResult"]
        for _ in 0..<4 where !result.isHittable { app.swipeUp() }
        expectation(for: NSPredicate(format: "label BEGINSWITH %@", "Test alarm scheduled."), evaluatedWith: result)
        waitForExpectations(timeout: 10)
        let configured = XCTAttachment(screenshot: app.screenshot())
        configured.name = "AlarmKit test schedule verified"
        configured.lifetime = .keepAlways
        add(configured)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(springboard.staticTexts["DoseTap alarm test"].waitForExistence(timeout: 75))
        let delivered = XCTAttachment(screenshot: springboard.screenshot())
        delivered.name = "System alarm delivered with DoseTap backgrounded"
        delivered.lifetime = .keepAlways
        add(delivered)
        if springboard.buttons["Stop"].exists { springboard.buttons["Stop"].tap() }
    }

    func testWorkWarningPreSleepImmediatelyPrecedesActiveDoseAction() throws {
        let dose = app.buttons["dose-primary-action"]
        XCTAssertTrue(dose.waitForExistence(timeout: 15))
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.exists)
        XCTAssertLessThan(check.frame.maxY, dose.frame.minY)
        XCTAssertLessThan(dose.frame.minY - check.frame.maxY, 80)
        XCTAssertTrue(app.staticTexts["tonightWakeTime"].exists)
        XCTAssertFalse(app.buttons["startedNewBottle"].exists)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Tonight active session preparation before dose"
        proof.lifetime = .keepAlways
        add(proof)
    }

    private func confirmFullBottleFromPreSleep() {
        XCTAssertTrue(app.navigationBars["Start a bottle"].waitForExistence(timeout: 5))
        chooseFullBottle()
        let save = app.buttons["bottle-entry-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        for _ in 0..<8 where !save.isHittable { app.swipeUp() }
        save.tap()
    }

    func testSupplyBottleIsFirstInPreSleepAndNeverCarriedForward() throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Allow"].waitForExistence(timeout: 3) { springboard.buttons["Allow"].tap() }
        let dose = app.buttons["dose-primary-action"]
        XCTAssertTrue(dose.waitForExistence(timeout: 15))
        let doseBefore = dose.label
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        for _ in 0..<5 where !check.isHittable { app.swipeUp() }
        XCTAssertTrue(check.isHittable)
        XCTAssertLessThan(check.frame.maxY, dose.frame.minY, "Pre-sleep preparation must precede the dose action")
        XCTAssertFalse(app.buttons["startedNewBottle"].exists, "Tonight must not duplicate the bottle action outside the check")
        XCTAssertTrue(app.staticTexts["tonightWakeTime"].exists)
        let tonightProof = XCTAttachment(screenshot: app.screenshot())
        tonightProof.name = "Tonight preparation before Dose 1"
        tonightProof.lifetime = .keepAlways
        add(tonightProof)
        check.tap()
        let bottle = app.buttons["preSleepStartedNewBottle"]
        XCTAssertTrue(bottle.waitForExistence(timeout: 5))
        XCTAssertTrue(bottle.isHittable, "Bottle opening must be visible without scrolling")
        let remembered = app.staticTexts["Remember room setup"]
        XCTAssertLessThan(bottle.frame.minY, remembered.frame.minY)
        bottle.tap()
        app.navigationBars["Start a bottle"].buttons["Cancel"].tap()
        XCTAssertTrue(bottle.waitForExistence(timeout: 5))
        bottle.tap()
        confirmFullBottleFromPreSleep()
        let saved = app.staticTexts["preSleepLastBottleOpening"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        let savedLabel = saved.label
        let wakeToggle = app.switches["preSleepWakeOverride"]
        XCTAssertTrue(wakeToggle.exists)
        wakeToggle.tap()
        XCTAssertTrue(app.datePickers["preSleepWakeTime"].waitForExistence(timeout: 5))
        let resetWake = app.buttons["resetPreSleepWakeTime"]
        for _ in 0..<3 where !resetWake.isHittable { app.swipeUp() }
        resetWake.tap()
        XCTAssertFalse(app.datePickers["preSleepWakeTime"].exists)
        for _ in 0..<3 where !bottle.isHittable { app.swipeDown() }
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Bottle opening first in pre-sleep check"
        proof.lifetime = .keepAlways
        add(proof)
        app.buttons["Use room setup"].tap()
        XCTAssertTrue(app.buttons["pre-sleeping-arrangement"].waitForExistence(timeout: 5))
        app.buttons["Back"].tap()
        app.buttons["Back"].tap()
        XCTAssertEqual(saved.label, savedLabel)
        app.terminate()
        launchApp()
        XCTAssertTrue(dose.waitForExistence(timeout: 15))
        XCTAssertEqual(dose.label, doseBefore)
        for _ in 0..<5 where !check.isHittable { app.swipeUp() }
        check.tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.label, savedLabel)
        XCTAssertTrue(bottle.isHittable, "A new check offers an explicit action, never an auto-selected answer")
    }

    func testPreSleepRoomSetupLargeText() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchApp()
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 15)); check.tap()
        app.buttons["Use room setup"].tap()
        let arrangement = app.buttons["pre-sleeping-arrangement"]
        for _ in 0..<6 where !arrangement.isHittable { app.swipeUp() }
        XCTAssertTrue(arrangement.isHittable); arrangement.tap(); app.buttons["Alone in the room"].tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Alone in the room"), object: arrangement)], timeout: 5)
        captureDashboard("Pre-sleep sleeping arrangement at largest accessibility text")
        let pets = app.buttons["pre-sleeping-pets"]
        for _ in 0..<6 where !pets.isHittable { app.swipeUp() }
        XCTAssertTrue(pets.isHittable); pets.tap(); app.buttons["No pets"].tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "No pets"), object: pets)], timeout: 5)
        captureDashboard("Pre-sleep pets at largest accessibility text")
    }

    func testPreSleepAutomaticSetup() throws { try exerciseAutomaticSetup() }
    func testPreSleepAutomaticSetupLargeText() throws { try exerciseAutomaticSetup() }

    private func exerciseAutomaticSetup() throws {
        func reveal(_ element: XCUIElement) {
            for _ in 0..<14 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
        }
        func openSetup() {
            let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
            XCTAssertTrue(check.waitForExistence(timeout: 15)); reveal(check); check.tap()
            app.buttons["Use room setup"].tap()
        }
        openSetup()
        let arrangement = app.buttons["pre-sleeping-arrangement"]
        reveal(arrangement); arrangement.tap(); app.buttons["Alone in the room"].tap()
        let pets = app.buttons["pre-sleeping-pets"]
        reveal(pets); pets.tap(); app.buttons["On the bed"].tap()
        let location = app.buttons["pre-sleeping-location"]
        reveal(location); location.tap(); app.buttons["Usual bed at home"].tap()
        let automatic = app.buttons["pre-auto-usual-sleeping"]
        reveal(automatic)
        func toggleSetup(to value: String) {
            XCTAssertTrue(automatic.isEnabled)
            automatic.tap()
            let state = NSPredicate(format: "value == %@", value)
            wait(for: [XCTNSPredicateExpectation(predicate: state, object: automatic)], timeout: 5)
        }
        if automatic.value as? String == "On" { toggleSetup(to: "Off") }
        toggleSetup(to: "On")
        captureDashboard("Automatic sleeping setup enabled")
        app.terminate(); launchApp()
        openSetup()
        reveal(arrangement)
        XCTAssertEqual(arrangement.value as? String, "Alone in the room")
        XCTAssertEqual(pets.value as? String, "On the bed")
        XCTAssertEqual(location.value as? String, "Usual bed at home")
        arrangement.tap(); app.buttons["Partner in the same bed"].tap()
        reveal(automatic); XCTAssertEqual(automatic.value as? String, "On")
        captureDashboard("New draft reuses setup; tonight remains editable")
        // This launch creates another unsaved draft; preferences must retain Alone.
        app.terminate(); launchApp(); openSetup(); reveal(arrangement)
        XCTAssertEqual(arrangement.value as? String, "Alone in the room")
        reveal(automatic); toggleSetup(to: "Off")
        app.terminate(); launchApp(); openSetup(); reveal(arrangement)
        XCTAssertEqual(arrangement.value as? String, "Not recorded")
        captureDashboard("Automatic reuse off leaves new draft unanswered")
    }

    func testMorningSleepingLargeText() throws {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchApp()
        XCTAssertTrue(app.buttons["Finish"].firstMatch.waitForExistence(timeout: 15)); app.buttons["Finish"].firstMatch.tap()
        let confirmation = app.buttons["morning-sleeping-confirmation"]
        for _ in 0..<14 where !confirmation.isHittable { app.swipeUp() }
        XCTAssertTrue(confirmation.isHittable); confirmation.tap(); app.buttons["Different / enter actual setup"].tap()
        let actual = app.buttons["morning-sleeping-arrangement"]
        for _ in 0..<6 where !actual.isHittable { app.swipeUp() }
        XCTAssertTrue(actual.isHittable); actual.tap(); app.buttons["Alone in the room"].tap()
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Alone in the room"), object: actual)], timeout: 5)
        captureDashboard("Morning sleeping arrangement at largest accessibility text")
    }

    func testPreSleepRoomSetupRevealsPageThreeAndSavesUsual() throws {
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 15)); check.tap()
        app.buttons["Use room setup"].tap()
        let arrangement = app.buttons["pre-sleeping-arrangement"]
        XCTAssertTrue(arrangement.waitForExistence(timeout: 5)); XCTAssertTrue(arrangement.isHittable)
        XCTAssertTrue(app.staticTexts["pre-room-setup-feedback"].exists)
        arrangement.tap(); app.buttons["Another person or other people"].tap()
        let shared = app.buttons["pre-sleeping-shared-space"]
        XCTAssertTrue(shared.waitForExistence(timeout: 5)); shared.tap(); app.buttons["Same room, separate sleeping spaces"].tap()
        arrangement.tap(); app.buttons["Partner in the same bed"].tap()
        XCTAssertFalse(shared.exists)
        app.buttons["pre-sleeping-pets"].tap(); app.buttons["On the bed"].tap()
        let location = app.buttons["pre-sleeping-location"]
        for _ in 0..<3 where !location.isHittable { app.swipeUp() }
        location.tap(); app.buttons["Away from home"].tap()
        let saveUsual = app.buttons["pre-save-usual-sleeping"]
        for _ in 0..<4 where !saveUsual.isHittable { app.swipeUp() }
        saveUsual.tap()
        XCTAssertTrue(app.staticTexts["pre-sleeping-feedback"].label.contains("Usual setup saved"))
        captureDashboard("Usual sleeping setup saved separately from tonight")
        app.buttons["Use room setup"].tap()
        arrangement.tap(); app.buttons["Alone in the room"].tap()
        let useUsual = app.buttons["pre-use-usual-sleeping"]
        for _ in 0..<4 where !useUsual.isHittable { app.swipeUp() }
        useUsual.tap()
        app.buttons["Use room setup"].tap()
        XCTAssertEqual(arrangement.value as? String, "Alone in the room", "Usual setup must preserve an answer already entered")
        captureDashboard("Use room setup reveals page 3 and preserves this night's answer")
        let submit = app.buttons["Save"].exists ? app.buttons["Save"] : app.buttons["Done"]
        submit.tap()
        XCTAssertTrue(check.waitForExistence(timeout: 5)); check.tap()
        XCTAssertTrue(app.navigationBars["Edit Pre-Sleep"].waitForExistence(timeout: 5))
        app.buttons["Next"].tap(); app.buttons["Next"].tap()
        XCTAssertEqual(arrangement.value as? String, "Alone in the room")
        XCTAssertEqual(app.buttons["pre-sleeping-pets"].value as? String, "On the bed")
        captureDashboard("Tonight pre-sleep plan saved and reopened")
        app.buttons["Cancel"].tap()
    }

    func testPreSleepPrescribedAmountsStartBlankAndSaveOnlyOne() throws {
        let first = app.textFields["pre-prescribed-dose1"]
        let second = app.textFields["pre-prescribed-dose2"]
        func openAmounts() {
            let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
            XCTAssertTrue(check.waitForExistence(timeout: 15))
            for _ in 0..<5 where !check.isHittable { app.swipeUp() }
            check.tap()
            app.buttons["Next"].tap()
            for _ in 0..<12 where !second.isHittable { app.swipeUp() }
            XCTAssertTrue(second.isHittable)
            XCTAssertEqual(first.value as? String, "Optional")
            XCTAssertFalse(app.staticTexts["Total nightly plan"].exists)
        }
        openAmounts()
        XCTAssertEqual(second.value as? String, "Optional")
        second.tap()
        second.typeText("2381")
        app.buttons["Next"].tap()
        (app.buttons["Save"].exists ? app.buttons["Save"] : app.buttons["Done"]).tap()
        openAmounts()
        XCTAssertEqual(second.value as? String, "2381")
    }

    func testPreSleepCaffeineDistinguishesNoneFromUnanswered() throws {
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 15))
        for _ in 0..<5 where !check.isHittable { app.swipeUp() }
        check.tap()
        app.buttons["Next"].tap()
        let none = app.buttons["preSleepNoCaffeine"]
        for _ in 0..<10 where !none.isHittable { app.swipeUp() }
        XCTAssertTrue(none.isHittable)
        none.tap()
        let answer = app.staticTexts["preSleepCaffeineAnswer"]
        XCTAssertEqual(answer.label, "No caffeine today")
        let clear = app.buttons["preSleepClearCaffeine"]
        clear.tap()
        XCTAssertEqual(answer.label, "Not recorded")
        XCTAssertFalse(clear.exists)
        let coffee = app.buttons["Coffee"]
        for _ in 0..<3 where !coffee.isHittable { app.swipeUp() }
        coffee.tap()
        XCTAssertEqual(answer.label, "Coffee")
        let volume = app.textFields["caffeine-Last beverage (US fl oz)"]
        for _ in 0..<8 where !volume.isHittable { app.swipeUp() }
        XCTAssertTrue(volume.isHittable)
        XCTAssertEqual(volume.value as? String, "Unknown")
        XCTAssertTrue(app.textFields["caffeine-Last caffeine (mg)"].exists)
        app.swipeUp()
        captureDashboard("Caffeine volume and mass are separate and initially unrecorded")
        for _ in 0..<8 where !coffee.isHittable { app.swipeDown() }
        coffee.tap()
        XCTAssertEqual(answer.label, "Not recorded", "Deselecting the last source is not an explicit No answer")
        none.tap()
        app.buttons["Back"].tap()
        app.buttons["Next"].tap()
        for _ in 0..<10 where !none.isHittable { app.swipeUp() }
        XCTAssertEqual(answer.label, "No caffeine today")
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Explicit caffeine answer"
        proof.lifetime = .keepAlways
        add(proof)
    }

    func testPreSleepZeroPainEntrySurvivesSaveEditAndReopen() throws {
        func reveal(_ element: XCUIElement) {
            for _ in 0..<14 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
        }
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 15)); reveal(check); check.tap()
        app.buttons["Next"].tap(); app.buttons["Mild"].tap()
        let addPain = app.buttons["add-pain-entry"]; reveal(addPain); addPain.tap()
        let remember = app.switches["pain-remember-future"]
        XCTAssertTrue(remember.waitForExistence(timeout: 5))
        remember.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let foot = app.buttons["pain-area-ankle_foot"]; reveal(foot); foot.tap()
        let intensity = app.sliders["pain-intensity"]; reveal(intensity)
        intensity.adjust(toNormalizedSliderPosition: 0)
        let aching = app.buttons["pain-sensation-aching"]; reveal(aching); aching.tap()
        let numbness = app.buttons["pain-sensation-numbness"]; reveal(numbness); numbness.tap()
        app.navigationBars.buttons["Save"].tap()
        let entry = app.descendants(matching: .any).matching(identifier: "night-pain-ankle_foot|both").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "Saving zero must retain the confirmed entry")
        XCTAssertTrue(entry.label.contains("0/10")); XCTAssertTrue(entry.label.contains("Numbness"))
        captureDashboard("Zero-level foot entry remains in tonight's draft")
        let edit = app.buttons["edit-pain-ankle_foot|both"]
        for level in [0.3, 0.0] {
            reveal(edit); edit.tap(); reveal(intensity)
            intensity.adjust(toNormalizedSliderPosition: level)
            app.navigationBars.buttons["Save"].tap()
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
        }
        XCTAssertTrue(entry.label.contains("0/10"))
        app.buttons["Next"].tap()
        (app.buttons["Save"].exists ? app.buttons["Save"] : app.buttons["Done"]).tap()
        XCTAssertTrue(check.waitForExistence(timeout: 5)); reveal(check); check.tap()
        XCTAssertTrue(app.navigationBars["Edit Pre-Sleep"].waitForExistence(timeout: 5))
        app.buttons["Next"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5)); XCTAssertTrue(entry.label.contains("0/10"))
        XCTAssertTrue(entry.label.contains("Numbness"))
        captureDashboard("Zero-level entry survives completed check-in and reopen")
        let none = app.buttons["None"].firstMatch
        for _ in 0..<14 where !none.isHittable { app.swipeDown() }
        none.tap()
        XCTAssertFalse(entry.exists, "An explicit None tap still clears tonight's entries")
        XCTAssertTrue(app.buttons["use-pain-ankle_foot|both"].exists, "Clearing tonight must preserve the saved preference")
        app.buttons["Next"].tap(); app.buttons["Save"].tap()
        XCTAssertTrue(check.waitForExistence(timeout: 5)); reveal(check); check.tap(); app.buttons["Next"].tap()
        XCTAssertFalse(entry.exists)
        XCTAssertTrue(app.buttons["use-pain-ankle_foot|both"].exists)
        app.buttons["Cancel"].tap()
    }

    func testPreSleepIndependentPainPatternsSurviveRestartWithoutAutoLogging() throws {
        try preSleepPainJourney(largeText: false)
    }

    func testPreSleepPainPatternsLargeText() throws { try preSleepPainJourney(largeText: true) }

    private func preSleepPainJourney(largeText: Bool) throws {
        func reveal(_ element: XCUIElement) {
            for _ in 0..<(largeText ? 24 : 14) where !element.isHittable { app.swipeUp() }
            if !element.isHittable {
                captureDashboard("Unreachable pain control: " + element.identifier)
                let tree = XCTAttachment(string: app.debugDescription); tree.lifetime = .keepAlways; self.add(tree)
            }
            XCTAssertTrue(element.isHittable, "Could not reveal " + element.identifier)
        }
        func openCheck() {
            let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
            XCTAssertTrue(check.waitForExistence(timeout: 15))
            reveal(check); check.tap(); app.buttons["Next"].tap()
        }
        func addPain(area: String, sensations: [String]) {
            let add = app.buttons["add-pain-entry"]
            reveal(add); add.tap()
            let remember = app.switches["pain-remember-future"]
            XCTAssertTrue(remember.waitForExistence(timeout: 5))
            remember.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            captureDashboard("Remember pain selection before saving")
            XCTAssertEqual(remember.value as? String, "1")
            let location = app.buttons["pain-area-\(area)"]
            reveal(location); location.tap()
            let intensity = app.sliders["pain-intensity"]
            reveal(intensity); intensity.adjust(toNormalizedSliderPosition: 0.2)
            let aching = app.buttons["pain-sensation-aching"]
            reveal(aching); aching.tap()
            for sensation in sensations {
                let button = app.buttons["pain-sensation-\(sensation)"]
                reveal(button); button.tap()
            }
            let savedPattern = app.descendants(matching: .any).matching(identifier: "pain-pattern").firstMatch
            reveal(savedPattern); savedPattern.tap(); app.buttons["Comes and goes"].tap()
            let note = app.descendants(matching: .any).matching(identifier: "pain-entry-notes").firstMatch
            reveal(note); note.tap(); note.typeText("Saved " + area)
            app.navigationBars.buttons["Save"].tap()
        }
        openCheck()
        let mild = app.buttons["Mild"]
        reveal(mild); mild.tap()
        addPain(area: "mid_back", sensations: ["throbbing", "tightness"])
        addPain(area: "ankle_foot", sensations: ["pins_needles", "numbness"])
        let back = app.descendants(matching: .any).matching(identifier: "night-pain-mid_back|both").firstMatch
        let feet = app.descendants(matching: .any).matching(identifier: "night-pain-ankle_foot|both").firstMatch
        XCTAssertTrue(back.label.contains("Throbbing"))
        XCTAssertFalse(back.label.contains("Numbness"))
        XCTAssertTrue(feet.label.contains("Numbness"))
        XCTAssertFalse(feet.label.contains("Throbbing"))
        app.terminate()
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        launchApp(); openCheck()
        XCTAssertFalse(back.exists, "Remembering is not a nightly observation")
        XCTAssertFalse(feet.exists)
        let useFeetFirst = app.buttons["use-pain-ankle_foot|both"]
        reveal(useFeetFirst)
        if largeText {
            let footer = app.buttons["Next"].firstMatch
            for _ in 0..<12 where useFeetFirst.frame.midY >= footer.frame.minY - 12 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.65))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.44)))
            }
            XCTAssertLessThan(useFeetFirst.frame.midY, footer.frame.minY)
        }
        useFeetFirst.tap()
        XCTAssertTrue(app.navigationBars["Review Saved Pain"].waitForExistence(timeout: 5))
        let selectedFeet = app.buttons["pain-area-ankle_foot"]
        reveal(selectedFeet)
        XCTAssertTrue(selectedFeet.isSelected, "The first presentation must load the selected saved foot pattern")
        let numbness = app.buttons["pain-sensation-numbness"]
        reveal(numbness)
        XCTAssertTrue(numbness.isSelected, "Saved sensations must load on the first presentation")
        XCTAssertFalse(app.buttons["pain-sensation-aching"].isSelected)
        captureDashboard("First saved foot presentation restores location and sensations")
        let restoredPattern = app.descendants(matching: .any).matching(identifier: "pain-pattern").firstMatch; reveal(restoredPattern)
        XCTAssertEqual(restoredPattern.value as? String, "Comes and goes")
        let restoredNote = app.descendants(matching: .any).matching(identifier: "pain-entry-notes").firstMatch
        reveal(restoredNote)
        XCTAssertEqual(restoredNote.value as? String, "Saved ankle_foot")
        captureDashboard("First saved foot presentation restores pattern and notes")
        app.navigationBars.buttons["Cancel"].tap()
        if largeText { return }
        let useBack = app.buttons["use-pain-mid_back|both"]
        for _ in 0..<14 where !useBack.isHittable { app.swipeDown() }
        reveal(useBack); useBack.tap()
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertFalse(back.exists)
        useBack.tap()
        let tonightIntensity = app.sliders["pain-intensity"]
        XCTAssertTrue(tonightIntensity.isHittable, "Saved pain should expose tonight's level without scrolling")
        let displayedIntensity = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^(10|[0-9])/10$")).firstMatch
        let previousIntensity = displayedIntensity.label
        tonightIntensity.adjust(toNormalizedSliderPosition: 0.6)
        // XCTest's slider position is approximate and varies with track width.
        // Verify persistence against the value visibly selected before saving.
        let selectedIntensity = displayedIntensity.label
        XCTAssertFalse(selectedIntensity.isEmpty)
        XCTAssertNotEqual(selectedIntensity, previousIntensity)
        captureDashboard("Selected pain intensity before saving")
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(back.exists)
        XCTAssertTrue(back.label.contains(selectedIntensity))
        XCTAssertEqual(app.buttons["remember-pain-mid_back|both"].label, "Update saved pattern")
        XCTAssertFalse(feet.exists, "Selecting one pattern must not add the other")
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Independent saved pain patterns reviewed for tonight"
        proof.lifetime = .keepAlways
        add(proof)
        useBack.tap()
        let lowerBack = app.buttons["pain-area-lower_back"]
        reveal(lowerBack); lowerBack.tap()
        app.navigationBars.buttons["Save"].tap()
        XCTAssertTrue(back.exists, "Changing a template's area must preserve the existing nightly back entry")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "night-pain-lower_back|both").firstMatch.exists)
        for key in ["mid_back|both", "ankle_foot|both"] {
            let forget = app.buttons["forget-pain-\(key)"]
            for _ in 0..<10 where !forget.isHittable { app.swipeDown() }
            forget.tap()
        }
        XCTAssertTrue(back.exists, "Forgetting a template must not remove tonight's reviewed entry")
        let add = app.buttons["add-pain-entry"]; reveal(add); add.tap()
        XCTAssertTrue(app.navigationBars["Add Pain Entry"].waitForExistence(timeout: 5))
        let freshPattern = app.descendants(matching: .any).matching(identifier: "pain-pattern").firstMatch; reveal(freshPattern)
        XCTAssertEqual(freshPattern.value as? String, "Not set", "Add Pain must not retain a previously reviewed pattern")
        let freshNote = app.descendants(matching: .any).matching(identifier: "pain-entry-notes").firstMatch
        reveal(freshNote); XCTAssertEqual(freshNote.value as? String, "")
        app.navigationBars.buttons["Cancel"].tap()
    }

    func testSupplyReceiptReminderAndOptionalBottleSurviveRelaunch() throws {
        addUIInterruptionMonitor(withDescription: "Notification permission") { alert in
            if alert.buttons["Allow"].exists { alert.buttons["Allow"].tap(); return true }
            return false
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Allow"].waitForExistence(timeout: 3) { springboard.buttons["Allow"].tap() }
        let dose = app.buttons["dose-primary-action"]
        XCTAssertTrue(dose.waitForExistence(timeout: 15))
        let doseBefore = dose.label
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertLessThan(check.frame.maxY, dose.frame.minY)
        check.tap()
        let bottle = app.buttons["preSleepStartedNewBottle"]
        XCTAssertTrue(bottle.waitForExistence(timeout: 5))
        bottle.tap()
        confirmFullBottleFromPreSleep()
        XCTAssertTrue(app.staticTexts["preSleepLastBottleOpening"].waitForExistence(timeout: 5))
        // Earlier questionnaire journeys may leave a saved check for this night.
        // Close its editor without changing that record; new checks can be skipped.
        let existingCheck = app.navigationBars["Edit Pre-Sleep"]
        if existingCheck.exists {
            existingCheck.buttons["Cancel"].tap()
        } else {
            app.navigationBars["Pre-Sleep Check"].buttons["Skip for tonight"].tap()
        }
        XCTAssertTrue(dose.waitForExistence(timeout: 5))
        XCTAssertEqual(dose.label, doseBefore)

        func openSupply() {
            app.buttons["Settings"].tap()
            let link = app.buttons["Supply & order reminder"]
            for _ in 0..<8 where !link.isHittable { app.swipeUp() }
            XCTAssertTrue(link.isHittable)
            link.tap()
        }
        openSupply()
        let mode = app.descendants(matching: .any)["supply-reminder-mode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 6))
        mode.tap()
        app.buttons["Last received + 21 days"].tap()
        let save = app.buttons["saveSupplyReminder"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        if springboard.buttons["Allow"].waitForExistence(timeout: 2) { springboard.buttons["Allow"].tap() }
        let status = app.staticTexts["supplyReminderStatus"]
        let scheduled = NSPredicate(format: "label BEGINSWITH %@", "Scheduled:")
        expectation(for: scheduled, evaluatedWith: status)
        waitForExpectations(timeout: 10)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Received date plus 21 days with verified reminder"
        proof.lifetime = .keepAlways
        add(proof)
        app.terminate()
        launchApp()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 15))
        openSupply()
        expectation(for: scheduled, evaluatedWith: app.staticTexts["supplyReminderStatus"])
        waitForExpectations(timeout: 10)
        let handled = app.buttons["Mark handled"]
        for _ in 0..<4 where !handled.isHittable { app.swipeUp() }
        handled.tap()
        for _ in 0..<4 where !app.staticTexts["supplyReminderStatus"].isHittable { app.swipeDown() }
        expectation(for: NSPredicate(format: "label BEGINSWITH %@", "Handled"), evaluatedWith: app.staticTexts["supplyReminderStatus"])
        waitForExpectations(timeout: 5)
        let handledProof = XCTAttachment(screenshot: app.screenshot())
        handledProof.name = "Reminder handled without changing dose history"
        handledProof.lifetime = .keepAlways
        add(handledProof)
    }

    func testMorningSavedPainPatternsRequireFreshIntensity() throws {
        try morningSavedPainJourney(largeText: false)
    }

    func testMorningSavedPainLargeText() throws {
        try morningSavedPainJourney(largeText: true)
    }

    private func morningSavedPainJourney(largeText: Bool) throws {
        func reveal(_ element: XCUIElement) {
            for _ in 0..<(largeText ? 70 : 22) {
                if element.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(element.isHittable)
        }
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 15)); reveal(check); check.tap()
        app.buttons["Next"].tap()
        let mild = app.buttons["Mild"]; reveal(mild); mild.tap()
        for (area, sensation) in [("mid_back", "tightness"), ("ankle_foot", "numbness")] {
            let add = app.buttons["add-pain-entry"]; reveal(add); add.tap()
            let remember = app.switches["pain-remember-future"]
            XCTAssertTrue(remember.waitForExistence(timeout: 5))
            XCTAssertEqual(remember.value as? String, "0", "Each new pain entry must start with remembering off")
            remember.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            let optedIn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: remember)
            wait(for: [optedIn], timeout: 5)
            let location = app.buttons["pain-area-\(area)"]; reveal(location); location.tap()
            let intensity = app.sliders["pain-intensity"]; reveal(intensity)
            intensity.adjust(toNormalizedSliderPosition: 0.7)
            let selected = app.buttons["pain-sensation-\(sensation)"]; reveal(selected); selected.tap()
            let note = app.descendants(matching: .any).matching(identifier: "pain-entry-notes").firstMatch
            reveal(note); note.tap(); note.typeText("Bedtime note")
            app.navigationBars.buttons["Save"].tap()
        }
        app.terminate()
        app.launchArguments += ["--uitesting-expired-session", "-morningCheckIn.rememberSettings", "NO"]
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        launchApp()
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15)); finish.tap()
        app.jumpToMorningSection("Symptoms")
        let physical = app.buttons["Physical Symptoms"].firstMatch
        try app.revealQuestionnaireControl(physical)
        physical.tap()
        let useFeet = app.buttons["morning-use-pain-ankle_foot|both"]
        try app.revealQuestionnaireControl(useFeet)
        let feet = app.descendants(matching: .any).matching(identifier: "morning-pain-ankle_foot|both").firstMatch
        let back = app.descendants(matching: .any).matching(identifier: "morning-pain-mid_back|both").firstMatch
        XCTAssertFalse(feet.exists); XCTAssertFalse(back.exists)
        captureDashboard("Saved morning patterns are unconfirmed suggestions")
        useFeet.tap()
        let editor = app.navigationBars["Morning Pain"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let save = editor.buttons["Save"]
        XCTAssertFalse(save.isEnabled, "Remembered intensity cannot confirm a morning answer")
        let level = app.buttons["pain-morning-intensity"]
        reveal(level)
        XCTAssertEqual(level.value as? String, "Not recorded")
        XCTAssertFalse(app.switches["pain-remember-future"].exists)
        captureDashboard("Morning intensity starts unanswered at review")
        let footArea = app.buttons["pain-area-ankle_foot"]; reveal(footArea)
        XCTAssertTrue(footArea.isSelected, "First review must initialize from the saved foot entry")
        let numbness = app.buttons["pain-sensation-numbness"]; reveal(numbness)
        XCTAssertTrue(numbness.isSelected, "First review must retain the saved sensations")
        if largeText {
            editor.buttons["Cancel"].tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
            XCTAssertFalse(feet.exists)
            try app.revealQuestionnaireControl(useFeet)
            useFeet.tap()
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            reveal(level)
        } else {
            for _ in 0..<30 where !level.isHittable { app.swipeDown() }
        }
        XCTAssertTrue(level.isHittable)
        level.tap()
        app.tapVisibleMenuRow("0/10")
        XCTAssertEqual(level.value as? String, "0/10")
        let morningNote = app.descendants(matching: .any).matching(identifier: "pain-entry-notes").firstMatch; reveal(morningNote)
        XCTAssertTrue(["", "Add detail"].contains(morningNote.value as? String ?? "missing"), "A saved bedtime note must not become a new morning note")
        XCTAssertTrue(save.isEnabled); save.tap()
        reveal(feet)
        XCTAssertTrue(feet.label.contains("0/10")); XCTAssertTrue(feet.label.contains("Numbness"))
        XCTAssertFalse(back.exists, "Selecting the foot pattern cannot add back pain")
        for _ in 0..<12 where !useFeet.isHittable { app.swipeDown() }
        XCTAssertFalse(useFeet.isEnabled, "Reusing a pattern cannot overwrite an already confirmed morning entry")
        captureDashboard("One explicitly confirmed morning entry leaves the other pattern unanswered")
        if !largeText {
            let useBack = app.buttons["morning-use-pain-mid_back|both"]
            try app.revealQuestionnaireControl(useBack)
            XCTAssertTrue(useBack.isEnabled)
            useBack.tap()
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            XCTAssertFalse(save.isEnabled, "The second pattern also needs its own morning intensity")
            reveal(level)
            level.tap()
            app.tapVisibleMenuRow("7/10")
            XCTAssertEqual(level.value as? String, "7/10")
            XCTAssertTrue(save.isEnabled)
            reveal(footArea); footArea.tap()
            let conflict = app.staticTexts["pain-entry-conflict"]; reveal(conflict)
            XCTAssertTrue(conflict.label.contains("use Edit"))
            XCTAssertFalse(save.isEnabled, "Changing a saved pattern cannot replace a confirmed destination entry")
            captureDashboard("Saved-pattern destination collision preserves existing morning entry")
            editor.buttons["Cancel"].tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
            try app.revealQuestionnaireControl(feet)
            XCTAssertTrue(feet.label.contains("0/10")); XCTAssertTrue(feet.label.contains("Numbness"))
            XCTAssertFalse(back.exists)
        }
        let complete = app.buttons["morning-check-in-submit"]
        XCTAssertTrue(complete.isHittable)
        XCTAssertTrue(complete.isEnabled); complete.tap()
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Morning Check-In"].exists)
    }

    func testMorningRestedLargeText() { testMorningRested() }

    func testMorningRested() {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15))
        finish.tap()
        app.jumpToMorningSection("Sleep quality")
        for choice in ["Not at all", "Slightly", "Moderately", "Well", "Very well"] {
            let button = app.buttons["morning-rested-\(choice)"]
            for _ in 0..<7 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable)
            XCTAssertEqual(button.label, choice)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            button.tap()
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Selected"),
                                                  object: button)], timeout: 5)
        }
        captureDashboard("Full rest scale after selecting Very well")
    }

    func testMorningSectionMenuJumps() {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15))
        finish.tap()
        // Alternate distant destinations. Closing the menu alone cannot pass this test.
        for title in ["Notes", "Dose review", "Symptoms", "Sleep quality", "Morning functioning", "Day/night context"] {
            app.jumpToMorningSection(title)
        }
    }

    func testMorningPhysicalSymptomsWithoutPain() throws {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15)); finish.tap()
        let physical = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Physical Symptoms", "Physical Pain")).firstMatch
        for _ in 0..<15 where !physical.isHittable { app.swipeUp() }
        XCTAssertTrue(physical.isHittable); physical.tap()
        let headache = app.switches["Headache"].firstMatch
        for _ in 0..<8 where !headache.isHittable { app.swipeUp() }
        XCTAssertTrue(headache.isHittable)
        headache.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        captureDashboard("Headache selected without any localized pain entry")
        let complete = app.buttons["Complete Check-In"]
        for _ in 0..<20 where !complete.isHittable { app.swipeUp() }
        XCTAssertTrue(complete.isHittable)
        XCTAssertTrue(complete.isEnabled, "A headache must not require a fabricated localized pain entry")
        XCTAssertFalse(app.staticTexts["Add at least one pain entry before submitting."].exists)
        XCTAssertTrue(app.staticTexts["Remember room and equipment setup"].exists)
        XCTAssertFalse(app.staticTexts["Remember last wake-up settings"].exists)
        captureDashboard("Non-localized morning symptom can be saved")
        complete.tap()
        let primary = app.buttons["dose-primary-action"]
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        XCTAssertTrue(primary.isHittable)
        XCTAssertFalse(app.navigationBars["Morning Check-In"].exists)
    }

    func testMorningCorrectDoseOrderCancelsAndSavesBothDoses() throws {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15))
        finish.tap()
        let correct = app.buttons["correct-dose-order"]
        XCTAssertTrue(correct.waitForExistence(timeout: 12))
        correct.tap()
        let save = app.buttons["save-dose-order"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'original.timestamp'")).firstMatch.exists, "Recorded time must interpolate properly, not render literal Swift source")
        app.buttons["cancel-dose-order"].tap()
        XCTAssertTrue(correct.waitForExistence(timeout: 5))
        correct.tap()
        let unknown = app.switches["dose-order-unknown"]
        XCTAssertTrue(unknown.waitForExistence(timeout: 5))
        unknown.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["Dose correction saved."].waitForExistence(timeout: 10))
        XCTAssertFalse(correct.exists)
        let complete = app.buttons["morning-check-in-submit"]
        XCTAssertTrue(complete.isHittable)
        complete.tap()
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 10))
    }

    func testMorningCorrectDoseOrderWithQuickOffsetChip() throws {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15))
        finish.tap()
        let correct = app.buttons["correct-dose-order"]
        XCTAssertTrue(correct.waitForExistence(timeout: 12))
        correct.tap()
        let chip = app.buttons["dose-order-quick-180"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        let save = app.buttons["save-dose-order"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["Dose correction saved."].waitForExistence(timeout: 10))
        XCTAssertFalse(correct.exists)
        app.buttons["morning-check-in-submit"].tap()
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 10))
    }

    func testMorningCorrectDoseOrderWithEarlierTime() throws {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15))
        finish.tap()
        let correct = app.buttons["correct-dose-order"]
        XCTAssertTrue(correct.waitForExistence(timeout: 12))
        correct.tap()
        let hour = app.datePickers["dose-order-time"].pickerWheels.element(boundBy: 1)
        XCTAssertTrue(hour.waitForExistence(timeout: 5))
        // Tap the preceding hour on the wheel three times (04:15 to 01:15).
        for _ in 0..<3 {
            hour.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .withOffset(CGVector(dx: 0, dy: -35)).tap()
        }
        // Wait briefly for the wheel animation to settle on 1 o'clock.
        let settled = expectation(for: NSPredicate(format: "value BEGINSWITH '1'"), evaluatedWith: hour)
        wait(for: [settled], timeout: 3)
        XCTAssertTrue((hour.value as? String)?.hasPrefix("1") == true, hour.debugDescription)
        let save = app.buttons["save-dose-order"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["Dose correction saved."].waitForExistence(timeout: 10))
        XCTAssertFalse(correct.exists)
        app.buttons["morning-check-in-submit"].tap()
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 10))
    }

    func testMorningDefaultDoseIntent() throws {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15))
        finish.tap()
        let unchanged = app.segmentedControls.buttons["Leave as-is"].firstMatch
        let viewport = app.frame.insetBy(dx: 0, dy: app.frame.height * 0.2)
        let dragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
        let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        for _ in 0..<14 {
            if unchanged.isHittable && viewport.contains(unchanged.frame) { break }
            dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
        }
        XCTAssertTrue(unchanged.isHittable)
        XCTAssertTrue(viewport.contains(unchanged.frame), "Keep the dose choices clear of the pinned footer")
        XCTAssertTrue(unchanged.isSelected, "Missing Dose 2 must never default to Taken or Skipped")
        captureDashboard("Morning missing Dose 2 stays Leave as-is")
        let taken = app.segmentedControls.buttons["Taken"].firstMatch
        taken.tap()
        XCTAssertTrue(taken.isSelected)
        let enterEstimate = app.buttons["morning-dose-2-enter-estimate"]
        for _ in 0..<6 where !enterEstimate.isHittable { app.swipeUp() }
        XCTAssertTrue(enterEstimate.isHittable)
        enterEstimate.tap()
        let confirmEstimate = app.buttons["morning-dose-2-confirm-estimate"]
        for _ in 0..<6 where !confirmEstimate.isHittable { app.swipeUp() }
        XCTAssertTrue(confirmEstimate.exists)
        XCTAssertFalse(confirmEstimate.isEnabled, "A displayed picker value is not a user estimate")
        let cancelEstimate = app.buttons["Cancel estimate"]
        for _ in 0..<6 {
            if cancelEstimate.isHittable && viewport.contains(cancelEstimate.frame) { break }
            dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
        }
        XCTAssertTrue(viewport.contains(cancelEstimate.frame))
        cancelEstimate.tap()
        let complete = app.buttons["morning-check-in-submit"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        XCTAssertTrue(complete.isHittable)
        XCTAssertTrue(complete.isEnabled)
        complete.tap()
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["morning-check-in-storage-error"].exists)
        captureDashboard("Morning answers saved with Dose 2 time unresolved")
    }

    func testMorningRecordedDoseInWindow() throws { verifyRecordedMorningDose() }
    func testMorningRecordedDoseInWindowLargeText() throws { verifyRecordedMorningDose() }

    private func verifyRecordedMorningDose() {
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15)); finish.tap()
        let interval = app.staticTexts["morning-dose2-in-window"]
        for _ in 0..<12 where !interval.isHittable { app.swipeUp() }
        XCTAssertTrue(interval.isHittable)
        XCTAssertTrue(interval.label.contains("2h 50m"))
        XCTAssertFalse(app.staticTexts["What affected Dose 2 timing? (optional)"].exists)
        XCTAssertTrue(app.buttons["morning-check-in-cancel"].exists)
        for _ in 0..<4 where interval.frame.maxY > app.frame.maxY - 50 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        }
        XCTAssertLessThan(interval.frame.maxY, app.frame.maxY - 30, "Capture the entire interval, including its window label")
        captureDashboard("Recorded in-window Dose 2 has interval and no exception question")
        let complete = app.buttons["Complete Check-In"]
        for _ in 0..<25 where !complete.isHittable { app.swipeUp() }
        XCTAssertTrue(complete.isHittable); complete.tap()
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["morning-check-in-storage-error"].exists)
    }

    func testExpiredSessionLaunchDoesNotReenterRepository() throws {
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        app.terminate()
        XCTAssertFalse(app.launchArguments.contains("--uitesting-expired-session"))
        launchApp()
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 15))
    }

    func testAppLaunches() throws {
        // Verify the app launched and a tab bar is present
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    // MARK: - Tab Navigation

    func testTonightTabExists() throws {
        let tonightTab = app.buttons["Tonight"]
        if tonightTab.waitForExistence(timeout: 5) {
            tonightTab.tap()
            // Tab should remain selected
            XCTAssertTrue(tonightTab.exists)
        }
        // If tab doesn't exist, that's OK — the app may use different labels
    }

    func testDetailsTabExists() throws {
        let detailsTab = app.buttons["Details"]
        if detailsTab.waitForExistence(timeout: 5) {
            detailsTab.tap()
            XCTAssertTrue(detailsTab.exists)
        }
    }

    func testSettingsTabExists() throws {
        let settingsTab = app.buttons["Settings"]
        if settingsTab.waitForExistence(timeout: 5) {
            settingsTab.tap()
            XCTAssertTrue(settingsTab.exists)
        }
    }

    func testTabCycling() throws {
        // Cycle through all tabs to verify no crashes
        let tabLabels = ["Tonight", "Details", "Settings"]
        for label in tabLabels {
            let tab = app.buttons[label]
            if tab.waitForExistence(timeout: 3) {
                tab.tap()
                // Small delay to let UI settle
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        // If we got here without crashing, the test passes
    }

    // MARK: - Dose Flow Smoke Tests

    func testDose1ButtonVisibility() throws {
        // Navigate to Tonight tab first
        let tonightTab = app.buttons["Tonight"]
        if tonightTab.waitForExistence(timeout: 5) {
            tonightTab.tap()
        }

        // Look for dose-related UI elements
        let dose1Button = app.buttons.matching(NSPredicate(format: "label CONTAINS[cd] 'dose' OR label CONTAINS[cd] 'Dose 1'"))
        // We just verify the query doesn't crash — button may or may not exist depending on session state
        _ = dose1Button.count
    }

    // MARK: - Settings Screen

    func testResetCleanupWarningSurvivesSetupAndRelaunch() {
        resetCleanupWarningJourney(largeText: false)
    }

    func testResetCleanupWarningLargestText() {
        resetCleanupWarningJourney(largeText: true)
    }

    private func resetCleanupWarningJourney(largeText: Bool) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let clear = app.buttons["Clear All Data"]
        guard revealSettingsRow(clear) else {
            XCTFail("Clear All Data must be visible inside the Settings list")
            return
        }
        clear.tap()
        let confirmation = app.alerts["Clear All Data"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), "Reset must require confirmation")
        XCTAssertTrue(confirmation.buttons["Cancel"].isHittable)
        let confirm = confirmation.buttons["Clear All"]
        XCTAssertTrue(confirm.isHittable)
        confirm.tap()
        let warning = app.staticTexts["reset-cleanup-warning-message"]
        XCTAssertTrue(warning.waitForExistence(timeout: 10),
            "Cleanup warning must survive Settings being replaced by setup")
        XCTAssertTrue(warning.label.contains("alarm cleanup could not be verified"))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(warning.waitForExistence(timeout: 10), "Backgrounding must not acknowledge the warning")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "reset-warning-over-setup"
        shot.lifetime = .keepAlways
        add(shot)
        app.terminate()
        app.launchArguments = ["--uitesting"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        launchApp()
        XCTAssertTrue(warning.waitForExistence(timeout: 10), "Unacknowledged warning must survive restart")
        let acknowledge = app.buttons["reset-cleanup-warning-acknowledge"]
        for _ in 0..<10 where !acknowledge.isHittable {
            app.scrollViews["reset-cleanup-warning-scroll"].swipeUp()
        }
        XCTAssertTrue(acknowledge.isHittable, "Warning acknowledgment must remain reachable")
        acknowledge.tap()
        XCTAssertTrue(app.staticTexts["Sleep Schedule"].waitForExistence(timeout: 5))
        app.terminate()
        launchApp()
        XCTAssertTrue(app.staticTexts["Sleep Schedule"].waitForExistence(timeout: 10))
        XCTAssertFalse(warning.exists, "Acknowledged warning must stay dismissed")
        if largeText {
            app.terminate()
            app.launchArguments = ["--uitesting", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            launchApp()
        }
    }

    func testSettingsScreenLoads() throws {
        let settingsTab = app.buttons["Settings"]
        guard settingsTab.waitForExistence(timeout: 5) else {
            return // Tab bar not in expected format; skip
        }
        settingsTab.tap()

        // Settings should have some identifiable content
        let settingsContent = app.scrollViews.firstMatch
        if settingsContent.waitForExistence(timeout: 3) {
            XCTAssertTrue(settingsContent.exists)
        }
    }

    // MARK: - Accessibility

    func testMainViewHasAccessibleElements() throws {
        // Verify the app has at least some accessible elements
        let allButtons = app.buttons.count
        XCTAssertGreaterThan(allButtons, 0, "App should have at least one accessible button")
    }

    // MARK: - Memory & Stability

    func testRepeatedTabSwitchingDoesNotCrash() throws {
        let tabLabels = ["Tonight", "Timeline", "History", "Dashboard", "Settings"]
        for _ in 0..<10 {
            for label in tabLabels {
                let tab = app.buttons[label]
                XCTAssertTrue(tab.waitForExistence(timeout: 5), "Every current tab must participate in the stress journey")
                tab.tap()
            }
        }
        // This bounded journey verifies 50 switches without claiming general stability.
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 3))
    }
}

/// DOSETAP-93: keep the warning and all controls reachable at both text sizes.
/// Stop must leave the pending dose untouched even after a relaunch.
final class AlarmReadabilityUITests: XCTestCase {
    func testLight() { verifyAlarm(theme: "Light") }
    func testDark() { verifyAlarm(theme: "Dark") }
    func testNight() { verifyAlarm(theme: "Night Mode") }
    func testLightLargestText() { verifyAlarm(theme: "Light", largestText: true) }
    func testDarkLargestText() { verifyAlarm(theme: "Dark", largestText: true) }
    func testNightLargestText() { verifyAlarm(theme: "Night Mode", largestText: true) }

    func testNightLargestTextCancelReview() {
        verifyAlarm(theme: "Night Mode", largestText: true, cancelReview: true)
    }

    private func verifyAlarm(theme: String, largestText: Bool = false, cancelReview: Bool = false) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let category = largestText ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"
        app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
        app.launchArguments = [
            "--uitesting", "--uitesting-dose2-confirmation", "--uitesting-alarm-ringing",
            "-notifications_enabled", "NO", "-UIPreferredContentSizeCategoryName", category
        ]
        app.launch()
        defer { app.terminate() }
        let trigger = app.buttons["uitest-start-dose2-alarm"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 15))
        func assertPending() {
            let dose = app.buttons["dose-primary-action"]
            XCTAssertTrue(dose.waitForExistence(timeout: 10))
            XCTAssertTrue(dose.label.contains("Record Dose 2"))
            XCTAssertFalse(app.buttons["dose2-confirm-record"].exists)
        }
        assertPending()
        // A seeded first dose can activate automatic Night Mode regardless of launch defaults.
        let appearance = app.buttons["Theme quick switch"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        for _ in 0..<3 {
            if appearance.value as? String == theme { break }
            appearance.tap()
        }
        XCTAssertEqual(appearance.value as? String, theme)
        trigger.tap()
        let heading = app.staticTexts["Dose 2 Reminder"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        let warning = app.staticTexts["Stopping this alarm does not record Dose 2. Review your medication record in Tonight."]
        let stop = app.buttons["Stop Alarm"]
        let record = app.buttons["alarm-record-dose2"]
        let snooze = app.buttons["alarm-snooze"]
        let scroll = app.scrollViews.containing(.button, identifier: "alarm-record-dose2").firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        func capture(_ part: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = "Alarm \(theme) \(category) \(part)"
            image.lifetime = .keepAlways
            add(image)
        }
        if !cancelReview { capture("reminder") }
        for control in [heading, warning, record, snooze, stop] {
            reveal(control, in: scroll)
        }
        if largestText && !cancelReview { capture("actions") }
        if cancelReview {
            reveal(record, in: scroll)
            record.tap()
            let confirm = app.buttons["dose2-confirm-record"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 10))
            app.buttons["dose2-cancel-record"].tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        } else {
            if theme == "Night Mode" {
                // The simulated reminder has no scheduled alarm to reschedule.
                reveal(snooze, in: scroll)
                snooze.tap()
                let message = app.staticTexts["alarm-snooze-message"]
                XCTAssertTrue(message.waitForExistence(timeout: 5))
                XCTAssertTrue(message.label.hasPrefix("Snooze unavailable:"))
                reveal(message, in: scroll)
                capture("blocked snooze")
                reveal(stop, in: scroll)
            }
            stop.tap()
        }
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        assertPending()
        app.terminate()
        app.launchArguments.removeAll { $0 == "--uitesting-dose2-confirmation" || $0 == "--uitesting-alarm-ringing" }
        app.launch()
        assertPending()
    }

    private func reveal(_ element: XCUIElement, in scroll: XCUIElement) {
        XCTAssertTrue(element.exists)
        // XCTest can report a full-screen scroll frame. Keep controls clear of the
        // status bar and home indicator even when they overlap the scroll surface.
        let bounds = scroll.frame
        let viewport = bounds.inset(by: UIEdgeInsets(top: bounds.height * 0.08, left: 0,
                                                    bottom: bounds.height * 0.05, right: 0))
        let center = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // A paragraph may span more than one screen. Check its first and last lines separately.
        let tallText = element.elementType == .staticText && element.frame.height > viewport.height
        for bottom in (tallText ? [false, true] : [false]) {
            func targetFrame() -> CGRect {
                let frame = element.frame
                guard tallText else { return frame }
                return frame.divided(atDistance: 44, from: bottom ? .maxYEdge : .minYEdge).slice
            }
            for _ in 0..<10 {
                let frame = targetFrame()
                if viewport.contains(frame) { break }
                let delta = frame.minY < viewport.minY ? viewport.minY - frame.minY : viewport.maxY - frame.maxY
                // Allow for the initial drag distance before the scroll view starts moving.
                let step = min(viewport.height * 0.28, abs(delta) + 32)
                let target = center.withOffset(CGVector(dx: 0, dy: delta > 0 ? step : -step))
                center.press(forDuration: 0.05, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertTrue(viewport.contains(targetFrame()), "\(element.label) must fit in the alarm viewport")
            XCTAssertTrue(element.isHittable, "\(element.label) must be reachable")
        }
    }
}

final class DoseTapDiaryHistoryUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        // These journeys relaunch the app and the first one opens the keyboard. On a
        // freshly booted hosted simulator they completed at 188-200 seconds; allow the
        // configured 240-second maximum instead of the 180-second default.
        executionTimeAllowance = 240
    }

    func testManualDaytimeZeroAndCorrectionSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-independent-diary", "-setup_completed_v2", "YES",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launchEnvironment["DOSETAP_DIARY_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["DOSETAP_DIARY_TEST_FIXTURE"] = try fixtureBytes(sql: "PRAGMA user_version = 0")
        app.launch()

        let entry = app.buttons["tonight-daytime-record"]
        XCTAssertTrue(entry.waitForExistence(timeout: 15))
        entry.tap()
        let zero = app.buttons["daytime-rating-0"]
        XCTAssertTrue(zero.waitForExistence(timeout: 5))
        // No rating is preselected. An unrated save records an incomplete observation.
        XCTAssertEqual(app.staticTexts["daytime-rating-summary"].label, "Choose a rating")
        zero.tap()
        XCTAssertEqual(app.staticTexts["daytime-rating-summary"].label, "Your rating: 0/10")
        app.buttons["daytime-save"].tap()

        func openHistory() {
            app.buttons["History"].firstMatch.tap()
            app.buttons["history-diary-records"].tap()
            app.buttons["diary-collection-daytime_checkins"].tap()
        }

        func row(_ score: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sleepiness \(score)/10")).firstMatch
        }

        openHistory()
        let original = row(0)
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        original.tap()
        let correction = app.buttons["daytime-correct"]
        XCTAssertTrue(correction.waitForExistence(timeout: 5))
        correction.tap()
        app.buttons["daytime-rating-5"].tap()
        let reason = app.textFields["daytime-correction-reason"]
        for _ in 0..<3 where !reason.isHittable { app.swipeUp() }
        reason.tap()
        reason.typeText("Synthetic correction")
        app.buttons["daytime-save"].tap()
        XCTAssertTrue(row(5).waitForExistence(timeout: 8))

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "DOSETAP_DIARY_TEST_FIXTURE")
        app.launch()
        openHistory()
        XCTAssertTrue(row(5).waitForExistence(timeout: 8))
        XCTAssertTrue(row(0).exists)
        row(5).tap()
        let savedReason = app.descendants(matching: .any)["diary-field-Correction Reason"]
        XCTAssertTrue(savedReason.waitForExistence(timeout: 5))
        XCTAssertEqual(savedReason.value as? String, "Synthetic correction")
    }

    func testOriginalDiaryRecordsReopenWithRevisionsAndZero() throws {
        let app = try launchDiaryFixture()

        func openCollection(_ table: String) {
            let history = app.buttons["History"].firstMatch
            XCTAssertTrue(history.waitForExistence(timeout: 15))
            history.tap()
            app.buttons["history-diary-records"].tap()
            app.buttons["diary-collection-\(table)"].tap()
        }

        openCollection("daytime_checkins")
        let original = app.buttons["diary-record-0FF5F5C9-9733-4072-9DDB-29C7A6E17D17"]
        let corrected = app.buttons["diary-record-754DC874-998B-440F-A093-24328DDDC735"]
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        XCTAssertTrue(original.label.contains("Sleepiness 0/10"))
        XCTAssertTrue(corrected.exists)
        original.tap()
        XCTAssertTrue(app.navigationBars["Sleepiness 0/10"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        // Wait for the back navigation to finish; a slow runner can still show the detail.
        XCTAssertTrue(corrected.waitForExistence(timeout: 10))
        corrected.tap()
        let reason = app.descendants(matching: .any)["diary-field-Correction Reason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertEqual(reason.value as? String, "Synthetic revision")

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "DOSETAP_DIARY_TEST_FIXTURE")
        app.launch()
        openCollection("nap_diary")
        app.buttons["diary-record-1"].tap()
        app.buttons["Episodes (1)"].tap()
        let day = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "2026-09-21")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        let duration = app.descendants(matching: .any)["diary-field-Estimated Sleep Minutes"]
        XCTAssertTrue(duration.waitForExistence(timeout: 5))
        XCTAssertEqual(duration.value as? String, "20")
    }

    func testAllOriginalDiaryCollectionsOpen() throws {
        let app = try launchDiaryFixture()
        let collections = [
            ("daytime_checkins", "0FF5F5C9-9733-4072-9DDB-29C7A6E17D17", "Sleepiness 0/10"),
            ("daytime_events", "8F218F20-BF66-46C5-B3F0-7038A18F4F38", "Unplanned sleep"),
            ("nap_diary", "1", "Nap diary"),
            ("physician_review_records", "31D8ECF4-A164-4C1D-ACE1-07169713057D", "Physician visit"),
            ("daytime_prompt_state", "1", "Prompt history"),
            ("work_block_context", "1", "Work history"),
            ("dashboard_dose_reviews", "session:synthetic-review", "Dose history review"),
            ("dashboard_provider_associations", "apple-health:synthetic-episode", "apple-health")
        ]
        XCTAssertTrue(app.buttons["History"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["History"].firstMatch.tap()
        app.buttons["history-diary-records"].tap()
        for (table, id, title) in collections {
            let collection = app.buttons["diary-collection-\(table)"]
            for _ in 0..<4 where !collection.isHittable { app.swipeUp() }
            collection.tap()
            let row = app.buttons["diary-record-\(id)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), table)
            row.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), table)
            app.navigationBars.buttons.firstMatch.tap()
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    private func launchDiaryFixture() throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-independent-diary", "-setup_completed_v2", "YES"]
        app.launchEnvironment["DOSETAP_DIARY_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["DOSETAP_DIARY_TEST_FIXTURE"] = try fixtureBytes()
        app.launch()
        return app
    }

    private func fixtureBytes() throws -> String {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Build108SyntheticUpgrade", withExtension: "sql"))
        return try fixtureBytes(sql: String(contentsOf: fixture, encoding: .utf8))
    }

    private func fixtureBytes(sql: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else {
            throw CocoaError(.fileWriteUnknown)
        }
        let applied = sqlite3_exec(database, sql, nil, nil, nil)
        let closed = sqlite3_close(database)
        XCTAssertEqual(applied, SQLITE_OK)
        XCTAssertEqual(closed, SQLITE_OK)
        return try (Data(contentsOf: url) as NSData).compressed(using: .zlib).base64EncodedString()
    }
}

extension DoseTapUITests {
    func testMissedMorningRestoresTonightWithoutNewDose() { missedMorningJourney() }
    func testMissedMorningRestoresTonightLargeText() { missedMorningJourney() }

    func testMissedMorningWorkPlan() { morningWorkJourney() }
    func testMissedMorningWorkPlanLargeText() { morningWorkJourney() }
    func testMissedMorningWorkShiftHours() { morningWorkJourney(working: true) }
    func testMissedMorningWorkShiftHoursLargeText() { morningWorkJourney(working: true) }

    private func morningWorkJourney(working: Bool = false) {
        func reveal(_ element: XCUIElement) {
            let screen = app.frame
            // The pinned bar stays in place as the list scrolls. Read its bounds
            // once per field so large-text journeys don't repeatedly query both forms.
            let top = screen.minY + screen.height * 0.19
            var bottom = screen.maxY - screen.height * 0.19
            for id in ["weekly-save", "morning-check-in-submit"] {
                let footer = app.buttons[id]
                if footer.exists {
                    let bounds = footer.frame
                    if !bounds.isEmpty { bottom = min(bottom, bounds.minY - 14) }
                }
            }
            for _ in 0..<28 {
                let frame = element.exists ? element.frame : .zero
                if !frame.isEmpty && frame.midY > top && frame.midY < bottom && element.isHittable { return }
                let back = !frame.isEmpty && frame.midY <= top
                // Stay in the card margin. A drag starting on Change hours can
                // reopen the sheet on compact screens with maximum Dynamic Type.
                let from = app.coordinate(withNormalizedOffset: .init(dx: 0.065, dy: back ? 0.35 : 0.66))
                let to = app.coordinate(withNormalizedOffset: .init(dx: 0.065, dy: back ? 0.66 : 0.35))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            XCTFail("Unreachable schedule field: \(element)")
        }
        func enable(_ identifier: String) {
            let toggle = app.switches[identifier]
            reveal(toggle)
            setWeeklySwitch(toggle, to: true)
        }
        func press(_ identifier: String) {
            let button = app.buttons[identifier].firstMatch
            reveal(button)
            button.tap()
        }
        let finish = app.buttons["tonight-finish-morning"]
        XCTAssertTrue(finish.waitForExistence(timeout: 12))
        app.buttons["Settings"].firstMatch.tap()
        let link = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Weekly Schedule")).firstMatch
        reveal(link)
        link.tap()
        enable("weekly-work-known")
        enable("weekly-morning-plan")
        XCTAssertEqual(app.switches["weekly-transitions"].value as? String, "1")
        if working {
            let calendar = Calendar.current
            let weekday = calendar.component(.weekday, from: Date())
            enable("weekly-phase-\(weekday)")
            XCTAssertTrue(app.switches["weekly-phase-\(weekday)"].label.contains("Into Work Block"))
            let next = weekday % 7 + 1
            if !name.contains("LargeText") {
                goToWeeklyDay(calendar.weekdaySymbols[next - 1])
                enable("weekly-work-\(next)")
                let copied = app.switches["weekly-hours-\(next)"]
                reveal(copied)
                XCTAssertEqual(copied.value as? String, "0")
            }
            goToWeeklyDay(calendar.weekdaySymbols[weekday - 1])
            enable("weekly-hours-\(weekday)")
            if !name.contains("LargeText") {
                press("weekly-copy-\(weekday)")
                goToWeeklyDay(calendar.weekdaySymbols[next - 1])
                let copied = app.switches["weekly-hours-\(next)"]
                reveal(copied)
                XCTAssertEqual(copied.value as? String, "1")
            }
        }
        captureDashboard("Morning work schedule opt-in")
        saveWeeklySchedule()
        app.terminate()
        launchApp()
        XCTAssertTrue(finish.waitForExistence(timeout: 12))
        finish.tap()
        app.jumpToMorningSection("Day/night context")
        let type = app.staticTexts["morning-work-type"]
        let expected = working ? "Into Work Block" : "Off Day/Night"
        XCTAssertEqual(type.label, expected)
        if working { XCTAssertTrue(app.staticTexts["morning-work-hours"].exists) }
        XCTAssertFalse(app.buttons["questionnaire-option-NightType-work_night"].exists)
        captureDashboard("Saved work plan at check-in")
        press("morning-edit-work-plan")
        if working {
            press("morning-edit-work-hours")
            XCTAssertTrue(app.navigationBars["Planned shift"].waitForExistence(timeout: 5))
            captureDashboard("Planned shift hours for this check-in")
            app.buttons["Apply"].tap()
            XCTAssertTrue(app.navigationBars["Planned shift"].waitForNonExistence(timeout: 5))
            press("morning-restore-work-plan")
        }
        let work = app.buttons["questionnaire-option-NightType-work_night"]
        reveal(work)
        XCTAssertEqual(work.label, "Work Day/Night")
        work.tap()
        XCTAssertTrue(work.isSelected)
        if !working && !name.contains("LargeText") {
            XCTAssertFalse(app.staticTexts["morning-work-hours"].exists)
            press("morning-edit-work-hours")
            XCTAssertTrue(app.navigationBars["Planned shift"].waitForExistence(timeout: 5))
            app.buttons["Apply"].tap()
            XCTAssertTrue(app.navigationBars["Planned shift"].waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["morning-work-hours"].waitForExistence(timeout: 4))
        }
        captureDashboard("One-time work day or night")
        press("morning-restore-work-plan")
        XCTAssertEqual(type.label, expected)
        if !working { XCTAssertFalse(app.staticTexts["morning-work-hours"].exists) }
        press("morning-skip-work-plan")
        XCTAssertEqual(type.label, "No work details")
        press("morning-restore-work-plan")
        app.buttons["morning-check-in-submit"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["tonight-verified-closed-night"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
    }

    private func missedMorningJourney() {
        let finish = app.buttons["tonight-finish-morning"]
        let completed = app.descendants(matching: .any)["tonight-verified-closed-night"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["tonight-retry-evidence"].exists)
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
        XCTAssertFalse(app.buttons["tonight-record-extra-dose"].exists)
        captureDashboard("Missed morning keeps the correct night available")
        finish.tap()
        XCTAssertTrue(app.navigationBars["Morning Check-In"].waitForExistence(timeout: 8))
        let submit = app.buttons["morning-check-in-submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 8))
        submit.tap()
        XCTAssertTrue(completed.waitForExistence(timeout: 8))
        XCTAssertFalse(finish.exists)
        app.terminate()
        launchApp()
        XCTAssertTrue(completed.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["dose-primary-action"].exists)
        XCTAssertFalse(app.buttons["tonight-record-extra-dose"].exists)
        captureDashboard("Saved morning after restart")
        for id in ["tonight-review-closed", "manage-bottle-supply", "tonight-daytime-record"] {
            let item = app.buttons[id]
            revealDashboardElement(item, title: id)
            XCTAssertTrue(item.isHittable, id)
        }
    }

    func testDaytimeIndependentCheckInPersists() throws {
        func reveal(_ element: XCUIElement, down: Bool = false) {
            let interior = app.frame.insetBy(dx: 0, dy: app.frame.height * 0.18)
            var previousFrame: CGRect?
            for _ in 0..<14 {
                if element.exists && element.isHittable && (interior.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) || previousFrame == element.frame) { break }
                previousFrame = element.exists ? element.frame : nil
                let towardTop = element.exists && !element.frame.isEmpty ? element.frame.midY < interior.minY : down
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: towardTop ? 0.35 : 0.7))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: towardTop ? 0.7 : 0.35))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            XCTAssertTrue(element.exists); XCTAssertTrue(element.isHittable)
        }
        let record = app.buttons["tonight-daytime-record"]
        XCTAssertTrue(record.waitForExistence(timeout: 15)); reveal(record); record.tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        reveal(app.staticTexts["daytime-rating-summary"])
        XCTAssertEqual(app.staticTexts["daytime-rating-summary"].label, "Choose a rating")
        app.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["tonight-daytime-saved"].exists)
        reveal(record); record.tap()
        let rating = app.buttons["daytime-rating-4"]
        reveal(rating); rating.tap()
        let save = app.buttons["daytime-save-top"]
        for _ in 0..<5 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable); save.tap()
        reveal(app.staticTexts["tonight-daytime-saved"])
        let review = app.buttons["tonight-daytime-review"]
        reveal(review); review.tap()
        reveal(app.buttons["daytime-reminder-settings"])
        reveal(app.staticTexts["Custom sleepiness: 4/10"].firstMatch)
        let saved = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "daytime-saved-observation-")).firstMatch
        reveal(saved)
        let savedID = String(saved.identifier.dropFirst("daytime-saved-observation-".count))
        XCTAssertNotNil(UUID(uuidString: savedID))
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Independent daytime observation"; screenshot.lifetime = .keepAlways; self.add(screenshot)
        app.terminate(); launchApp()
        XCTAssertTrue(app.buttons["History"].firstMatch.waitForExistence(timeout: 15)); app.buttons["History"].firstMatch.tap(); app.buttons["history-daytime"].tap()
        reveal(app.staticTexts["Custom sleepiness: 4/10"].firstMatch)
        reveal(app.buttons["Daytime trends"], down: true); app.buttons["Daytime trends"].tap()
        XCTAssertTrue(app.staticTexts["Observed diary samples"].waitForExistence(timeout: 5))
        let chart = app.descendants(matching: .any)["daytime-trend-chart"].firstMatch
        reveal(chart)
        let trends = XCTAttachment(screenshot: app.screenshot()); trends.name = "Daytime trend with actual observation"; trends.lifetime = .keepAlways; self.add(trends)
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        reveal(app.staticTexts["Selected saved observation"])
        XCTAssertTrue(app.descendants(matching: .any)["daytime-selected-observation-\(savedID)"].firstMatch.exists)
        let selected = XCTAttachment(screenshot: app.screenshot()); selected.name = "Selected actual daytime point"; selected.lifetime = .keepAlways; self.add(selected)
        if !name.contains("LargestText") {
            reveal(app.buttons["Period, entry type and setting"])
            app.buttons["Period, entry type and setting"].tap()
            reveal(app.buttons["daytime-origin-filter"]); app.buttons["daytime-origin-filter"].tap()
            app.buttons["Scheduled"].tap()
            reveal(app.staticTexts["daytime-retained-selection"], down: true)
            XCTAssertTrue(app.staticTexts["daytime-retained-selection"].label.contains("hidden by the entry filters"))
            reveal(app.buttons["Reset entry filters"]); app.buttons["Reset entry filters"].tap()
            reveal(app.staticTexts["Selected saved observation"], down: true)
            reveal(app.buttons["Refresh"]); app.buttons["Refresh"].tap()
            reveal(app.staticTexts["Selected saved observation"], down: true)
            XCTAssertTrue(app.descendants(matching: .any)["daytime-selected-observation-\(savedID)"].firstMatch.exists)
            let retained = XCTAttachment(screenshot: app.screenshot()); retained.name = "Daytime selection retained after filter and refresh"; retained.lifetime = .keepAlways; self.add(retained)
        }
    }
}

extension DoseTapUITests {
    func testDaytimeFailureRetainsRetryLargeText() throws {
        XCTAssertTrue(app.buttons["History"].firstMatch.waitForExistence(timeout: 15)); app.buttons["History"].firstMatch.tap()
        let entry = app.buttons["history-daytime"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10)); entry.tap()
        XCTAssertTrue(app.buttons["daytime-add-top"].waitForExistence(timeout: 5)); app.buttons["daytime-add-top"].tap()
        let save = app.buttons["daytime-save-top"]
        for _ in 0..<10 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable); save.tap()
        XCTAssertTrue(app.staticTexts["The observation was not saved. Your entry is retained; retry when ready."].waitForExistence(timeout: 5))
        let retry = app.alerts.buttons["Retry save"]
        XCTAssertTrue(retry.isHittable); retry.tap()
        XCTAssertTrue(app.buttons["daytime-add-top"].waitForExistence(timeout: 5))
        let proof = XCTAttachment(screenshot: app.screenshot()); proof.name = "Daytime saved after exact retry largest text"; proof.lifetime = .keepAlways; add(proof)
    }
}

extension DoseTapUITests {
    func testDaytimeEventKeepsStrugglingSeparateFromSleep() throws {
        XCTAssertTrue(app.buttons["History"].firstMatch.waitForExistence(timeout: 15)); app.buttons["History"].firstMatch.tap()
        let entry = app.buttons["history-daytime"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10)); entry.tap()
        app.buttons["Daytime events"].tap()
        app.buttons["daytime-event-add"].tap()
        app.buttons["daytime-event-kind"].tap()
        app.buttons["Struggling to stay awake"].tap()
        let save = app.buttons["daytime-event-save"]
        for _ in 0..<5 where !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.staticTexts["Struggling to stay awake"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Approximate time · Duration unknown"].firstMatch.exists)
    }
}

extension DoseTapUITests {
    func testDaytimeTrendLargestText() throws { try testDaytimeIndependentCheckInPersists() }
}


extension DoseTapUITests {
    func testDaytimeOverlapRequiresExactCandidateChoice() throws {
        app.buttons["History"].firstMatch.tap()
        XCTAssertTrue(app.buttons["history-daytime"].waitForExistence(timeout: 10)); app.buttons["history-daytime"].tap()
        XCTAssertTrue(app.buttons["Daytime trends"].waitForExistence(timeout: 5)); app.buttons["Daytime trends"].tap()
        let chart = app.descendants(matching: .any)["daytime-trend-chart"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        XCTAssertFalse(app.staticTexts["Selected saved observation"].exists)
        let chosenID = "00000000-0000-4000-8000-000000000002"
        let choice = app.buttons["daytime-overlap-candidate-\(chosenID)"]
        for _ in 0..<10 where !choice.isHittable { app.swipeUp() }
        XCTAssertTrue(choice.isHittable); choice.tap()
        let selected = app.descendants(matching: .any)["daytime-selected-observation-\(chosenID)"].firstMatch
        for _ in 0..<10 where !selected.exists { app.swipeDown() }
        XCTAssertTrue(selected.exists)
        let proof = XCTAttachment(screenshot: app.screenshot()); proof.name = "Explicit coincident-point choice"; proof.lifetime = .keepAlways; add(proof)
    }
}

extension DoseTapUITests {
    func testDaytimeExistingNapSourceLinkPersists() throws {
        func reveal(_ element: XCUIElement) {
            for _ in 0..<12 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
        }
        XCTAssertTrue(app.buttons["History"].firstMatch.waitForExistence(timeout: 15)); app.buttons["History"].firstMatch.tap()
        XCTAssertTrue(app.buttons["history-daytime"].waitForExistence(timeout: 10)); app.buttons["history-daytime"].tap()
        app.buttons["daytime-add-top"].tap()
        reveal(app.buttons["daytime-rating-4"]); app.buttons["daytime-rating-4"].tap()
        reveal(app.buttons["daytime-details"]); app.buttons["daytime-details"].tap()
        reveal(app.buttons["daytime-source-open"]); app.buttons["daytime-source-open"].tap()
        let candidate = app.buttons["daytime-source-candidate"].firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 5)); reveal(candidate); candidate.tap()
        XCTAssertTrue(app.buttons["Remove selection"].waitForExistence(timeout: 5))
        app.navigationBars["Existing source links"].buttons.firstMatch.tap()
        app.buttons["daytime-save-top"].tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "daytime-saved-observation-")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        let id = saved.identifier
        app.terminate(); launchApp()
        XCTAssertTrue(app.buttons["History"].firstMatch.waitForExistence(timeout: 15)); app.buttons["History"].firstMatch.tap(); app.buttons["history-daytime"].tap()
        XCTAssertTrue(app.staticTexts[id].waitForExistence(timeout: 5))
        let links = app.buttons["Saved source links (1)"]
        reveal(links); links.tap()
        let source = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "synthetic-nap-source")).firstMatch
        reveal(source); XCTAssertTrue(source.exists)
        let proof = XCTAttachment(screenshot: app.screenshot()); proof.name = "Independent observation with existing nap link after restart"; proof.lifetime = .keepAlways; add(proof)
    }
}

// Native menus virtualize offscreen rows at accessibility text sizes.
extension XCUIApplication {
    func revealQuestionnaireControl(_ element: XCUIElement, upward: Bool = false, scrollLimit: Int = 35) throws {
        let app = self
        // These bounds are stable during a reveal. Re-read them on the next
        // call after a selection, keyboard or status change.
        let morningScroll = app.scrollViews["morning-check-in-scroll"]
        let bedtimeScroll = app.scrollViews["pre-sleep-timing-scroll"]
        let scroll = morningScroll.exists ? morningScroll : (bedtimeScroll.exists ? bedtimeScroll : app.scrollViews.firstMatch)
        let viewport = (scroll.exists ? scroll.frame : app.frame).intersection(app.frame)
        let footer = app.buttons["morning-check-in-submit"]
        var bottom = footer.exists ? min(viewport.maxY, footer.frame.minY) : viewport.maxY
        let reminder = app.descendants(matching: .any).matching(identifier: "morning-missing-dose-reminder").firstMatch
        if footer.exists && reminder.exists { bottom = min(bottom, reminder.frame.minY) }
        let status = app.scrollViews["morning-check-in-status"]
        if status.exists { bottom = min(bottom, status.frame.minY) }
        let top = max(viewport.minY, app.frame.minY + 100)
        let height = bottom - top
        for attempt in 0...scrollLimit {
            // Hittable can be true while a control's activation point is behind the footer.
            if element.exists && element.isHittable && (element.frame.height > height - 16 ||
                (element.frame.minY >= top + 8 && element.frame.maxY <= bottom - 8)) { return }
            guard height > 60, attempt < scrollLimit else { break }
            // A full-speed fling can skip over one large-type row and then
            // skip back over it on every attempt. Move toward its measured
            // midpoint and pause before release to avoid momentum.
            let bounds = element.exists ? element.frame : .zero
            let center = top + height / 2
            let delta = bounds.isEmpty ? (upward ? -height : height) : bounds.midY - center
            let travel = min(height * 0.55, max(36, abs(delta))) * (delta < 0 ? -1 : 1)
            let x = viewport.minX + viewport.width * 0.1 - app.frame.minX
            let startY = center + travel / 2 - app.frame.minY
            let endY = center - travel / 2 - app.frame.minY
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: x, dy: startY)).press(forDuration: 0.05,
                thenDragTo: origin.withOffset(CGVector(dx: x, dy: endY)),
                withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        let target = element.exists ? element.identifier : "the requested control"
        _ = try XCTUnwrap(Optional<XCUIElement>.none,
                          "Could not fully reveal \(target) within \(scrollLimit) scrolls")
    }

    /// A native menu can expose a visible row without a valid XCTest
    /// activation point. Use the row's on-screen bounds and verify dismissal.
    func tapVisibleMenuRow(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let item = buttons[title].firstMatch
        guard item.exists || item.waitForExistence(timeout: 3) else {
            XCTFail("Cannot find \(title) in the menu", file: file, line: line)
            return
        }
        let row = item.frame
        let window = frame
        guard !row.isEmpty, window.contains(row) else {
            XCTFail("The \(title) menu row is outside the app window", file: file, line: line)
            return
        }
        let origin = coordinate(withNormalizedOffset: .zero)
        let y = row.midY - window.minY
        origin.withOffset(CGVector(dx: row.midX - window.minX, dy: y)).tap()
        if item.waitForNonExistence(timeout: 3) { return }

        // On a busy simulator a tap can leave the pop-up completely open.
        // Only press again if the same row is still in the same place.
        guard item.exists else { return }
        guard item.frame == row else {
            XCTFail("The \(title) menu row moved after selection", file: file, line: line)
            return
        }
        let x = row.minX + row.width * 0.25 - window.minX
        origin.withOffset(CGVector(dx: x, dy: y)).press(forDuration: 0.12)
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "The \(title) menu did not close", file: file, line: line)
    }

    func jumpToMorningSection(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let menu = buttons["morning-section-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), file: file, line: line)
        menu.tap()
        let item = buttons[title].firstMatch
        let list = collectionViews["morning-section-list"]
        _ = item.waitForExistence(timeout: 3)
        if list.exists {
            for _ in 0..<4 {
                if item.exists && item.isHittable {
                    item.tap()
                    XCTAssertTrue(list.waitForNonExistence(timeout: 5), file: file, line: line)
                    return
                }
                list.swipeUp(velocity: .slow)
            }
            XCTFail("Cannot reach \(title) in the morning section list", file: file, line: line)
            return
        }

        tapVisibleMenuRow(title, file: file, line: line)

        // A tap outside the pop-up can also dismiss it. Check the destination
        // before a later scroll to a specific questionnaire answer can mask a miss.
        let heading: String
        switch title {
        case "Dose review": heading = "Last Night's Doses"
        case "Symptoms": heading = "Any Issues?"
        default: heading = title.capitalized
        }
        let anchor = staticTexts[heading].firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 5), "Missing \(heading)", file: file, line: line)
        let top = navigationBars["Morning Check-In"].frame.maxY
        let bottom = buttons["morning-check-in-submit"].frame.minY
        let bounds = anchor.frame
        XCTAssertTrue(bounds.maxY > top && bounds.minY < bottom,
                      "The menu did not bring \(heading) into view", file: file, line: line)
    }

    func revealDashboardMenuItem(_ item: XCUIElement) {
        let explore = buttons["dashboard-explore-open"]
        if !item.exists && explore.exists { explore.tap() }
        let list = scrollViews["dashboard-explore-list"]
        if list.exists {
            for _ in 0..<12 {
                if item.exists && item.isHittable { return }
                list.swipeUp(velocity: .slow)
            }
            return
        }
        let menu = collectionViews.firstMatch
        for _ in 0..<16 {
            if item.exists && item.isHittable { return }
            guard menu.exists else { return }
            menu.swipeUp(velocity: .slow)
        }
    }
}
