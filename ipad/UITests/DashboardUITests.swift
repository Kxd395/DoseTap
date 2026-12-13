import XCTest
import DoseCore

final class DashboardUITests: XCTestCase {
    func testSleepPatternsReadOnlyInspection() throws { try sleepPatternsJourney(largeText: false) }
    func testSleepPatternsLargestText() throws { try sleepPatternsJourney(largeText: true) }
    private func sleepPatternsJourney(largeText: Bool) throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment["DOSETAP_DASHBOARD_UI_FIXTURE"] = try sleepPatternFixture().base64EncodedString()
        app.launch()
        XCTAssertTrue(app.staticTexts["Your nights. Your days."].waitForExistence(timeout: 10))
        selectSidebar("Sleep & dose pattern", app: app)
        let content = app.scrollViews["dashboard-content"]
        for _ in 0..<8 where !app.buttons["companion-sleep-definition"].isHittable { content.swipeUp() }
        XCTAssertTrue(app.buttons["companion-sleep-definition"].isHittable)
        app.buttons["companion-sleep-definition"].tap()
        app.buttons["Observed after Dose 2"].firstMatch.tap()
        XCTAssertTrue(app.buttons["companion-sleep-mode"].exists)
        capture(largeText ? "Sleep patterns largest text" : "Sleep patterns source inspection")
        for _ in 0..<10 where !app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "companion-observation-")).firstMatch.isHittable { content.swipeUp() }
        let observation = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "companion-observation-")).firstMatch
        XCTAssertTrue(observation.isHittable); observation.tap()
        capture(largeText ? "Sleep patterns largest exact record" : "Sleep patterns exact record")
        XCTAssertFalse(app.buttons["Save dose review"].exists)
    }
    func testNativeOverviewMedicationAndConnection() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["DOSETAP_DASHBOARD_UI_FIXTURE"] = try fixture().base64EncodedString()
        app.launch()
        XCTAssertTrue(app.staticTexts["Your nights. Your days."].waitForExistence(timeout: 10))
        try verifyCalendarRanges(app, largeText: false)
        capture("Native iPad review home")
        app.buttons["Dose timing"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Median recorded spacing"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["3h 0m"].firstMatch.exists)
        capture("Native iPad overview")
        app.buttons["Medications"].firstMatch.tap()
        let medicationRow = app.staticTexts["SYNTHETIC medication · 15 mg"]
        XCTAssertTrue(medicationRow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Stored creation (may be import time)")).firstMatch.exists)
        capture("Native iPad medication history")
        let medicationFilter = app.textFields["medication-filter"]
        XCTAssertTrue(medicationFilter.waitForExistence(timeout: 5))
        // Hosted execution has reached this field before keyboard focus settled.
        // Require keyboard presentation before sending text, with bounded taps.
        for _ in 0..<3 {
            medicationFilter.tap()
            if app.keyboards.firstMatch.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(app.keyboards.firstMatch.exists, "Medication filter should accept keyboard input")
        let query = "not-present"
        medicationFilter.typeText(query)
        // On a busy simulator typeText can return while only the first character is visible.
        let typedQuery = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value ==[c] %@", query), object: medicationFilter)
        wait(for: [typedQuery], timeout: 10)
        let emptyCount = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "0 of 1 records")).firstMatch
        XCTAssertTrue(emptyCount.waitForExistence(timeout: 5))
        XCTAssertTrue(medicationRow.waitForNonExistence(timeout: 5))
        app.buttons["Sleep & check-ins"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Recorded sleep quality"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "1 dates with a usable stored rating")).firstMatch.exists)
        capture("Native iPad sleep check-ins")
        app.buttons["Wake & sleepiness"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["4h 0m"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["0 / 10"].firstMatch.exists)
        capture("Native iPad explicit diary outcomes")
        reveal("Timing and reported sleepiness", app: app)
        app.buttons["diary-comparison-picker"].tap()
        app.buttons["Elapsed to final wake"].tap()
        reveal("Matched records", app: app, button: true)
        app.buttons["Matched records"].tap()
        let matched = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "diary-matched-")).firstMatch
        XCTAssertTrue(matched.waitForExistence(timeout: 5)); matched.tap()
        XCTAssertTrue(app.navigationBars["Matched diary evidence"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "4h 0m 0s")).firstMatch.exists)
        capture("Native matched timing and sleepiness evidence")
        app.buttons["Done"].tap()
        reveal("Timed sleepiness observations", app: app)
        capture("Native timed sleepiness observations")
        app.buttons["Night review"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "night-review-")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Night detail"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Reported administration times"].exists)
        capture("Native iPad night detail")
        app.buttons["Done"].tap()
        app.buttons["Report contents"].tap()
        XCTAssertTrue(app.staticTexts["What arrived from your iPhone"].waitForExistence(timeout: 5))
        capture("Native iPad report contents")
        selectSidebar("Connection", app: app)
        XCTAssertTrue(app.buttons["Find my iPhone"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Forget downloaded report"].exists)
        capture("Native iPad connection")
    }
    func testLargestTextKeepsReportAndConnectionReachable() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["DOSETAP_DASHBOARD_UI_FIXTURE"] = try fixture().base64EncodedString()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "dashboard-sidebar").firstMatch.waitForExistence(timeout: 10))
        try verifyCalendarRanges(app, largeText: true)
        capture("Native iPad largest text overview")
        selectSidebar("Medications", app: app)
        XCTAssertTrue(app.staticTexts["SYNTHETIC medication · 15 mg"].waitForExistence(timeout: 5))
        capture("Native iPad largest text medication")
        selectSidebar("Wake & sleepiness", app: app)
        let content = app.scrollViews["dashboard-content"]
        for _ in 0..<8 where !app.staticTexts["Dose 2 → reported final wake"].isHittable { content.swipeUp() }
        XCTAssertTrue(app.staticTexts["Dose 2 → reported final wake"].isHittable)
        capture("Native iPad largest text explicit diary")
        selectSidebar("Connection", app: app)
        for _ in 0..<4 where !app.buttons["Forget downloaded report"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["Forget downloaded report"].isHittable)
    }
    func testProviderEvidenceNativeInspection() throws { try providerJourney(largeText: false) }
    func testProviderEvidenceLargestText() throws { try providerJourney(largeText: true) }
    private func providerJourney(largeText: Bool) throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        var report = try JSONDecoder().decode(CloudDashboardSnapshot.self, from: fixture())
        let end = report.capturedAt
        let origin = SleepEvidenceSample.Origin(sourceName: "Fixture Watch", bundleIdentifier: "example.fixture")
        let samples = [
            SleepEvidenceSample(sampleID: "core-sample", start: end.addingTimeInterval(-60), end: end.addingTimeInterval(-30), rawCategory: 3, stage: .core, origin: origin),
            SleepEvidenceSample(sampleID: "awake-sample", start: end.addingTimeInterval(-30), end: end, rawCategory: 2, stage: .awake, origin: origin)
        ]
        let packet = DashboardSleepEvidence(queryStart: end.addingTimeInterval(-86400), queryEnd: end,
                                             completedAt: end, timeZoneID: "America/New_York", samples: samples)
        report.sections[report.sections.firstIndex { $0.dataset == .appleHealth }!] = try packet.section()
        app.launchEnvironment["DOSETAP_DASHBOARD_UI_FIXTURE"] = try JSONEncoder().encode(report).base64EncodedString()
        app.launch()
        XCTAssertTrue(app.buttons["Apple Health evidence"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Apple Health evidence"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["provider-sample-count"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["provider-sample-count"].label.contains("2 original samples"))
        capture(largeText ? "Apple Health evidence largest text" : "Apple Health evidence native stages")
        reveal("Original intervals", app: app)
        let row = app.buttons["provider-interval-awake-sample"]
        for _ in 0..<8 where !row.isHittable { app.scrollViews["dashboard-content"].swipeUp() }
        XCTAssertTrue(row.isHittable); row.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Sample: awake-sample")).firstMatch.waitForExistence(timeout: 5))
        capture(largeText ? "Apple Health original sample largest text" : "Apple Health original sample provenance")
    }
    private func verifyCalendarRanges(_ app: XCUIApplication, largeText: Bool) throws {
        let data = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(app.launchEnvironment["DOSETAP_DASHBOARD_UI_FIXTURE"])))
        let report = try JSONDecoder().decode(CloudDashboardSnapshot.self, from: data)
        let span = app.staticTexts["dashboard-report-range-span"]
        XCTAssertTrue(span.waitForExistence(timeout: 5))
        for range in [DashboardReportingRange.sixMonths, .year, .sixMonths] {
            if largeText { app.buttons["dashboard-report-range"].tap() }
            let choice = largeText ? app.buttons[range.label] : app.segmentedControls["dashboard-report-range"].buttons[range.label]
            XCTAssertTrue(choice.waitForExistence(timeout: 5)); choice.tap()
            let window = try XCTUnwrap(range.window(asOf: report.capturedAt, timeZone: .current))
            let first = try XCTUnwrap(window.firstTreatmentDate)
            let expected = "Treatment dates: \(first) through \(window.lastTreatmentDate)"
            let update = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", expected), object: span)
            XCTAssertEqual(XCTWaiter.wait(for: [update], timeout: 5), .completed)
            XCTAssertTrue(span.label.contains(TimeZone.current.identifier))
            XCTAssertTrue(span.label.contains("18:00 rollover at report capture"))
        }
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func selectSidebar(_ title: String, app: XCUIApplication) {
        let sidebar = app.descendants(matching: .any).matching(identifier: "dashboard-sidebar").firstMatch
        let navigation = app.navigationBars["DoseTap Dashboard"].firstMatch
        let footer = app.staticTexts["Read-only companion"].firstMatch
        let button = sidebar.buttons[title].firstMatch
        for _ in 0..<12 {
            let bounds = sidebar.frame
            let top = max(bounds.minY, navigation.exists ? navigation.frame.maxY : bounds.minY) + 4
            let bottom = min(bounds.maxY, footer.exists ? footer.frame.minY : bounds.maxY) - 4
            guard bottom > top else { break }
            let row = button.exists ? button.frame : nil
            if let row, row.height > 0, row.minY >= top, row.maxY <= bottom, button.isHittable {
                button.tap()
                if app.navigationBars[title].waitForExistence(timeout: 5) { return }
                continue
            }

            // Full swipes can jump past the same tall row in both directions.
            // Move toward the visible center and pause before lifting to stop momentum.
            let center = (top + bottom) / 2
            let limit = (bottom - top) * 0.45
            let offset = row.map { center - $0.midY } ?? -limit
            let drag = min(limit, max(-limit, offset))
            let start = sidebar.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: bounds.width / 2, dy: center - bounds.minY - drag / 2))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: drag)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        capture("Sidebar failed to select " + title)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Sidebar selection hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        XCTFail("Could not fully reveal and select sidebar section: " + title)
    }
    private func reveal(_ title: String, app: XCUIApplication, button: Bool = false) {
        let element = button ? app.buttons[title].firstMatch : app.staticTexts[title].firstMatch
        for _ in 0..<12 where !element.isHittable { app.scrollViews["dashboard-content"].swipeUp() }
        XCTAssertTrue(element.isHittable)
    }
    private func sleepPatternFixture() throws -> Data {
        var report = try JSONDecoder().decode(CloudDashboardSnapshot.self, from: fixture())
        let start = report.capturedAt.addingTimeInterval(-86400 + 900), end = report.capturedAt.addingTimeInterval(-86400 + 7 * 3600)
        let day = String(ISO8601DateFormatter().string(from: report.capturedAt.addingTimeInterval(-86400)).prefix(10))
        let packet = DashboardSleepEvidence(queryStart: report.capturedAt.addingTimeInterval(-100000), queryEnd: report.capturedAt,
            completedAt: report.capturedAt, timeZoneID: "UTC", samples: [.init(sampleID: "synthetic-sleep", start: start, end: end,
                rawCategory: 1, stage: .asleep, origin: .init(sourceName: "Fixture Watch", bundleIdentifier: "example.fixture"))])
        report.sections[report.sections.firstIndex { $0.dataset == .appleHealth }!] = try packet.section()
        report.reportingTimeZoneID = "UTC"
        report.sleepEpisodes = [.init(episodeID: "apple-health:synthetic", treatmentDate: day, source: "Fixture Watch",
            sessionID: "sample", associationRevision: UUID(), intervals: [.init(start: start, end: end, asleep: true)],
            bedTime: nil, sleepOnset: start, finalWake: end, observationEnd: end, finalWakeBasis: "last_observed_sleep_end",
            derivationVersion: "primary_episode_boundary_v2", totalSleepMinutes: end.timeIntervalSince(start) / 60,
            queryStart: packet.queryStart, queryEnd: packet.queryEnd, completedAt: packet.completedAt, timeZoneID: "UTC")]
        return try JSONEncoder().encode(report)
    }
    private func fixture() throws -> Data {
        let now = Date(), start = now.addingTimeInterval(-86400)
        let iso = ISO8601DateFormatter()
        let date = String(iso.string(from: start).prefix(10))
        func text(_ value: String) -> [String: Any] { ["type": "text", "text": value] }
        func row(_ id: String, _ type: String, _ time: Date) -> [String: Any] {
            ["sourceTable": "dose_events", "columns": ["id": text(id), "event_type": text(type), "timestamp": text(iso.string(from: time)), "session_id": text("sample"), "session_date": text(date)]]
        }
        let doses = try JSONSerialization.data(withJSONObject: [row("a", "dose1", start), row("b", "dose2", start.addingTimeInterval(10800))])
        let medications = try JSONSerialization.data(withJSONObject: [["sourceTable": "medication_events", "columns": ["id": text("sample"), "medication_id": text("SYNTHETIC medication"), "dose_mg": ["type": "integer", "integer": 15], "dose_unit": text("mg"), "taken_at_utc": text(iso.string(from: start)), "created_at": text(iso.string(from: now)), "local_offset_minutes": ["type": "integer", "integer": -240]]]])
        let morning = try JSONSerialization.data(withJSONObject: [["sourceTable": "morning_checkins", "columns": ["id": text("morning-sample"), "session_id": text("sample"), "session_date": text(date), "sleep_quality": ["type": "real", "real": 3.5]]]])
        let diary = try JSONSerialization.data(withJSONObject: ["answers": ["wakeMethod": "alarm", "dayType": "workday", "finalWakeAt": iso.string(from: start.addingTimeInterval(7 * 3600)), "sleepiness": 0, "assessedAt": iso.string(from: start.addingTimeInterval(9 * 3600))], "recordedAt": iso.string(from: now), "revisions": []])
        let outcome = try JSONSerialization.data(withJSONObject: [["sourceTable": "checkin_submissions", "columns": ["id": text("night_outcome:sample"), "source_record_id": text("sample"), "session_id": text("sample"), "session_date": text(date), "checkin_type": text("night_outcome"), "questionnaire_version": text("night_outcome.v1"), "responses_json": text(String(decoding: diary, as: UTF8.self))]]])
        let sections = DashboardDataset.allCases.map { dataset in
            DashboardSnapshotSection(dataset: dataset, rows: dataset == .doseEvents ? doses : dataset == .medicationEntries ? medications : dataset == .morning ? morning : dataset == .normalizedAnswers ? outcome : Data("[]".utf8), rowCount: dataset == .doseEvents ? 2 : (dataset == .medicationEntries || dataset == .morning || dataset == .normalizedAnswers) ? 1 : 0)
        }
        return try JSONEncoder().encode(CloudDashboardSnapshot(sourceID: "synthetic-ui", sequence: 1, capturedAt: now, sections: sections))
    }
}
