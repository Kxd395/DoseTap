import XCTest

final class QuestionnaireAccessibilityUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchEnvironment["DOSETAP_DAYTIME_TEST_ID"] = UUID().uuidString
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    func testMorningAtNormalText() throws { try morning(largeText: false) }
    func testMorningAtLargestText() throws { try morning(largeText: true) }
    func testMorningFailureAtLargestText() throws { try morning(largeText: true, failSave: true) }
    func testBedtimeAtNormalText() throws { try bedtime(largeText: false) }
    func testBedtimeAtLargestTextWithReducedMotion() throws { try bedtime(largeText: true) }

    private func launch(largeText: Bool, morning: Bool, failSave: Bool = false) {
        app.launchArguments = ["--uitesting", morning ? "--uitesting-expired-session" : "--uitesting-auto-night-reset",
            "-setup_completed_v2", "YES", "-healthkit_enabled", "NO", "-whoop_enabled", "NO",
            "-notifications_enabled", "NO", "-morningCheckIn.rememberSettings", "NO",
            "-preSleepLog.rememberLastSettings", "NO", "-reduced_motion", largeText ? "YES" : "NO",
            "-AppleLocale", "en_US", "-AppleLanguages", "(en)", "-UIPreferredContentSizeCategoryName",
            largeText ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        if failSave { app.launchArguments.append("--uitesting-morning-save-failure") }
        app.launch()
    }

    private func morning(largeText: Bool, failSave: Bool = false) throws {
        launch(largeText: largeText, morning: true, failSave: failSave)
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 15)); finish.tap()
        let submit = app.buttons["morning-check-in-submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertTrue(submit.isHittable, "Completion must be reachable before scrolling")
        let reminder = app.descendants(matching: .any).matching(identifier: "morning-missing-dose-reminder").firstMatch
        XCTAssertTrue(reminder.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(reminder.frame.minY, app.frame.midY, "The footer must leave room to scroll")
        capture("Morning initial completion control")
        app.jumpToMorningSection("Dose review")
        let card = app.descendants(matching: .any).matching(identifier: "morning-dose-audit-card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertLessThan(card.frame.minY, reminder.frame.minY, "Dose review must be above the footer")
        XCTAssertGreaterThan(card.frame.maxY, app.navigationBars.firstMatch.frame.maxY)
        if !failSave {
            app.jumpToMorningSection("Sleep quality")
            try verifyMorningControls()
        }
        app.jumpToMorningSection("Notes")
        let notes = app.descendants(matching: .any).matching(identifier: "morning-check-in-notes").firstMatch
        try app.revealQuestionnaireControl(notes, scrollLimit: largeText ? 50 : 35)
        notes.tap(); notes.typeText("Questionnaire accessibility check")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(submit.isHittable, "Completion must remain reachable above the keyboard")
        XCTAssertLessThanOrEqual(submit.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        capture("Morning completion with notes keyboard")
        submit.tap()
        if failSave {
            let error = app.descendants(matching: .any).matching(identifier: "morning-check-in-storage-error").firstMatch
            XCTAssertTrue(error.waitForExistence(timeout: 10))
            XCTAssertTrue(submit.isHittable)
            XCTAssertLessThanOrEqual(submit.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
            capture("Failed save keeps completion reachable")
            let status = app.scrollViews["morning-check-in-status"]
            XCTAssertTrue(status.isHittable)
            status.swipeUp()
            capture("Failure status scrolls above completion")
            XCTAssertTrue(submit.isEnabled)
            // Reading retained draft state does not require moving the focused field
            // into the smaller viewport occupied by the keyboard and failure status.
            XCTAssertEqual(notes.value as? String, "Questionnaire accessibility check")
            return
        }
        XCTAssertTrue(app.buttons["dose-primary-action"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Morning Check-In"].exists)
    }

    private func verifyMorningControls() throws {
        let mild = app.buttons["morning-grogginess-Mild"]
        let severe = app.buttons["morning-grogginess-Severe"]
        try app.revealQuestionnaireControl(mild); mild.tap(); assertSelected(mild, true)
        try app.revealQuestionnaireControl(severe); severe.tap(); assertSelected(severe, true)
        try app.revealQuestionnaireControl(mild, upward: true); assertSelected(mild, false)
        app.jumpToMorningSection("Morning functioning")
        for (identifier, label, initial) in [("morning-mental-clarity", "Mental clarity", 5),
            ("morning-readiness-for-day", "Readiness for the day", 3),
            ("morning-driving-confidence", "Driving confidence", 3),
            ("morning-daytime-sleepiness", "Daytime sleepiness", 3)] {
            if identifier == "morning-driving-confidence" {
                let work = app.switches["Add work / safety context"].firstMatch
                try app.revealQuestionnaireControl(work)
                if work.value as? String != "1" { work.tap() }
                assertValue(work, "1")
            }
            let slider = app.sliders[identifier]
            try app.revealQuestionnaireControl(slider)
            XCTAssertEqual(slider.label, label)
            XCTAssertEqual(slider.value as? String, "\(initial) out of 5")
            slider.adjust(toNormalizedSliderPosition: 0)
            assertValue(slider, "1 out of 5")
            slider.adjust(toNormalizedSliderPosition: 1)
            assertValue(slider, "5 out of 5")
        }
        capture("Distinct accessible morning sliders")
    }

    private func bedtime(largeText: Bool) throws {
        launch(largeText: largeText, morning: false)
        try openBedtime()
        let now = app.buttons["questionnaire-option-IntendedSleepTime-now"]
        let soon = app.buttons["questionnaire-option-IntendedSleepTime-15min"]
        try app.revealQuestionnaireControl(now); now.tap(); assertSelected(now, true)
        try app.revealQuestionnaireControl(soon); soon.tap(); assertSelected(soon, true)
        try app.revealQuestionnaireControl(now, upward: true); assertSelected(now, false)
        let low = app.buttons["questionnaire-stress-1"]
        let high = app.buttons["questionnaire-stress-5"]
        try app.revealQuestionnaireControl(low); low.tap(); assertSelected(low, true)
        try app.revealQuestionnaireControl(high); high.tap(); assertSelected(high, true)
        try app.revealQuestionnaireControl(low, upward: true); assertSelected(low, false)
        let work = app.buttons["questionnaire-multi-CommonStressDriver-work"]
        let family = app.buttons["questionnaire-multi-CommonStressDriver-family"]
        try app.revealQuestionnaireControl(work); work.tap(); assertSelected(work, true)
        try app.revealQuestionnaireControl(family); family.tap(); assertSelected(family, true)
        try app.revealQuestionnaireControl(work, upward: true); work.tap(); assertSelected(work, false)
        try app.revealQuestionnaireControl(family); assertSelected(family, true)
        capture("Bedtime selected and deselected choices")
        app.buttons["pre-sleep-next"].tap()
        XCTAssertTrue(app.staticTexts["Card 2 of 3"].waitForExistence(timeout: 5))
        app.buttons["pre-sleep-back"].tap()
        XCTAssertTrue(app.staticTexts["Card 1 of 3"].waitForExistence(timeout: 5))
        try app.revealQuestionnaireControl(soon, upward: true); assertSelected(soon, true)
        try app.revealQuestionnaireControl(high); assertSelected(high, true)
        try app.revealQuestionnaireControl(family); assertSelected(family, true)
        try app.revealQuestionnaireControl(work, upward: true); assertSelected(work, false)
        app.buttons["Use room setup"].tap()
        XCTAssertTrue(app.staticTexts["Card 3 of 3"].waitForExistence(timeout: 5))
        capture("Bedtime setup navigation retains draft")
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.isHittable); done.tap()
        try openBedtime()
        XCTAssertTrue(app.navigationBars["Edit Pre-Sleep"].waitForExistence(timeout: 5))
        try app.revealQuestionnaireControl(soon); assertSelected(soon, true)
        try app.revealQuestionnaireControl(now, upward: true); assertSelected(now, false)
        try app.revealQuestionnaireControl(high); assertSelected(high, true)
        try app.revealQuestionnaireControl(work); assertSelected(work, false)
        try app.revealQuestionnaireControl(family); assertSelected(family, true)
        capture("Saved bedtime choices reopened")
        app.buttons["Cancel"].tap()
        // Retention and navigation assertions do not establish absence of visible motion.
    }

    private func openBedtime() throws {
        let check = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Pre-sleep")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 15))
        try app.revealQuestionnaireControl(check); check.tap()
        XCTAssertTrue(app.staticTexts["Card 1 of 3"].waitForExistence(timeout: 5))
    }

    private func assertSelected(_ element: XCUIElement, _ selected: Bool) {
        let predicate = NSPredicate { _, _ in element.isSelected == selected }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 3), .completed, "\(element.identifier): \(element.value ?? "nil")")
    }

    private func assertValue(_ element: XCUIElement, _ value: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 3), .completed, "\(element.identifier): \(element.value ?? "nil")")
    }

    private func capture(_ name: String) {
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "\(self.name): \(name)"
        proof.lifetime = .keepAlways
        add(proof)
    }
}
