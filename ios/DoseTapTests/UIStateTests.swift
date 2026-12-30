//
//  UIStateTests.swift
//  DoseTapTests
//
//  UI smoke tests, phase transitions, snooze/skip state, and settings tests.
//  Extracted from DoseTapTests.swift for maintainability.
//

import XCTest
@testable import DoseTap
import DoseCore
import SQLite3
import UIKit
import SwiftUI

// MARK: - UI Smoke Tests

@MainActor
final class UISmokeTests: XCTestCase {
    func testRecentBottleOpeningRequiresReviewAfterTenSeconds() {
        let start = ContinuousClock.now
        let recent = RecentBottleOpening(id: UUID(), savedAt: start)
        XCTAssertTrue(recent.allowsQuickUndo(at: start))
        XCTAssertTrue(recent.allowsQuickUndo(at: start.advanced(by: .milliseconds(9_999))))
        XCTAssertFalse(recent.allowsQuickUndo(at: start.advanced(by: .seconds(10))))
        XCTAssertFalse(recent.allowsQuickUndo(at: start.advanced(by: .seconds(60))))
        XCTAssertFalse(recent.allowsQuickUndo(at: start.advanced(by: .seconds(-1))))
    }

    func testCorrectedInWindowTimeOmitsHiddenReasonAndNotes() throws {
        let model = MorningCheckInViewModel(sessionId: "synthetic", sessionDate: "2026-09-10", loadRememberedSettings: false)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        model.loggedDose1Time = first; model.loggedDose2Time = nil
        model.dose2Reconciliation = .taken
        model.reconcileDose2Time = first.addingTimeInterval(250 * 60)
        model.dose2TakenReason = .unsure; model.dose2ReasonNotes = "Draft timing explanation"
        XCTAssertNotNil(model.selectedDose2ReasonNotes)
        model.reconcileDose2Time = first.addingTimeInterval(170 * 60)
        model.nightType = .workNight
        XCTAssertFalse(model.showsDose2TakenReason)
        XCTAssertNil(model.selectedDose2TakenReasonRawValue)
        XCTAssertNil(model.selectedDose2ReasonNotes)
        let json = try XCTUnwrap(model.toStoredCheckIn().timingContextJson?.data(using: .utf8))
        let context = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertNil(context["dose2TakenReason"])
        XCTAssertNil(context["dose2ReasonNotes"])
    }
    func testMorningExceptionUsesActualIntervalAndReasonStartsUnanswered() throws {
        let model = MorningCheckInViewModel(sessionId: "synthetic", sessionDate: "2026-09-10", loadRememberedSettings: false)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        model.loggedDose1Time = first
        XCTAssertNil(model.dose2TakenReason)
        model.nightType = .workNight
        let unanswered = try XCTUnwrap(model.toStoredCheckIn().timingContextJson?.data(using: .utf8))
        XCTAssertNil((try JSONSerialization.jsonObject(with: unanswered) as? [String: Any])?["dose2TakenReason"])
        for (minutes, expected) in [(149.0, true), (150, false), (170, false), (240, false), (240.01, true)] {
            model.loggedDose2Time = first.addingTimeInterval(minutes * 60)
            XCTAssertEqual(model.showsDose2TakenReason, expected)
        }
        model.loggedDose2Time = nil
        model.dose2Reconciliation = .taken
        model.reconcileDose2Time = first.addingTimeInterval(170 * 60)
        XCTAssertFalse(model.showsDose2TakenReason)
        model.reconcileDose2Time = first.addingTimeInterval(250 * 60)
        XCTAssertTrue(model.showsDose2TakenReason)
        model.dose2TakenReason = .unsure
        XCTAssertEqual(model.selectedDose2TakenReasonRawValue, "unsure")
        let explicit = try XCTUnwrap(model.toStoredCheckIn().timingContextJson?.data(using: .utf8))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: explicit) as? [String: Any])?["dose2TakenReason"] as? String, "unsure")
    }
    func testQuestionnaireMarkersInLightDarkAndIncreasedContrast() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("Contrast snapshot harness requires trait overrides") }
        let model = MorningCheckInViewModel(sessionId: "visual", sessionDate: "2026-10-17", loadRememberedSettings: false)
        model.grogginess = .severe
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let content = VStack(spacing: 16) {
                    ForEach(1...5, id: \.self) { level in StressSlider(value: .constant(level)) }
                    MorningCheckInGrogginessPicker(viewModel: model)
                }.padding().frame(width: 390).background(Color(.systemBackground))
                    .environment(\.dynamicTypeSize, .large)
                let host = UIHostingController(rootView: content)
                host.traitOverrides.userInterfaceStyle = style
                host.traitOverrides.accessibilityContrast = contrast
                let window = UIWindow(windowScene: scene)
                window.rootViewController = host
                window.frame = CGRect(origin: .zero, size: host.sizeThatFits(in: CGSize(width: 390, height: 3000)))
                window.isHidden = false
                defer { window.isHidden = true }
                host.view.frame = window.bounds
                host.view.layoutIfNeeded()
                XCTAssertEqual(host.traitCollection.accessibilityContrast, contrast)
                var drawn = false
                let rendered = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
                    drawn = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                XCTAssertTrue(drawn)
                let attachment = XCTAttachment(image: rendered)
                attachment.name = "Questionnaire markers - style \(style.rawValue) - contrast \(contrast.rawValue)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testMorningReminderAndFailedSaveReadableAtLargeText() throws {
        let model = MorningCheckInViewModel(sessionId: "synthetic-night", sessionDate: "2026-08-30", loadRememberedSettings: false)
        model.submissionErrorMessage = "Your morning answers were not saved. They are still here; try Complete Check-In again. Any dose corrections already saved remain recorded."
        for size in [DynamicTypeSize.large, .accessibility5] {
            let content = VStack(spacing: 16) {
                IncompleteSessionBanner(sessionDate: "2026-08-30", isBlocking: false, onComplete: {}, onDismiss: {})
                MorningCheckInSubmitSection(viewModel: model, dismissAction: {}, onComplete: {})
            }.padding().frame(width: 350).environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            let rendered = try XCTUnwrap(renderer.uiImage)
            let attachment = XCTAttachment(image: rendered)
            attachment.name = "Earlier morning reminder and retained draft error - \(size)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
    
    private var storage: EventStorage!
    private var repo: SessionRepository!
    private var previousPrepTimeMinutes: Int!
    
    /// Fixed clock well after the 18:00 UTC rollover so dose times at
    /// `Date() - 180 min` never cross a session boundary on CI (UTC).
    private let fixedNow: Date = {
        ISO8601DateFormatter().date(from: "2026-01-15T23:00:00Z")!
    }()
    
    override func setUp() async throws {
        previousPrepTimeMinutes = UserSettingsManager.shared.prepTimeMinutes
        UserSettingsManager.shared.prepTimeMinutes = 18 * 60
        storage = EventStorage.shared
        repo = SessionRepository(
            storage: storage,
            clock: { [fixedNow] in fixedNow },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        storage.clearAllData()
        repo.reload()
    }
    
    override func tearDown() async throws {
        storage.clearAllData()
        UserSettingsManager.shared.prepTimeMinutes = previousPrepTimeMinutes
    }
    
    func test_tonightEmptyState_afterSessionDelete() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-180 * 60))
        repo.incrementSnooze()
        repo.setDose2Time(fixedNow.addingTimeInterval(-15 * 60))
        
        let sessionDate = repo.currentSessionDateString()
        
        XCTAssertNotNil(repo.dose1Time, "Session should exist before delete")
        XCTAssertNotNil(repo.dose2Time, "Dose 2 should exist before delete")
        XCTAssertEqual(repo.snoozeCount, 1, "Snooze count should be 1")
        
        repo.deleteSession(sessionDate: sessionDate)
        
        let context = repo.currentContext
        XCTAssertEqual(context.phase, .noDose1, "Phase should be noDose1 (empty state)")
        XCTAssertNil(repo.dose1Time, "Dose 1 should be nil")
        XCTAssertNil(repo.dose2Time, "Dose 2 should be nil")
        XCTAssertEqual(repo.snoozeCount, 0, "Snooze count should be 0")
        XCTAssertNil(repo.activeSessionDate, "Active session should be nil")
        
        if case .disabled(let msg) = context.primary {
            XCTAssertTrue(msg.contains("Dose 1") || msg.contains("Log"), "Empty state should prompt for Dose 1")
        }
    }
    
    func test_exportProducesData_whenSessionExists() async throws {
        let now = fixedNow
        repo.setDose1Time(now.addingTimeInterval(-180 * 60))
        repo.setDose2Time(now.addingTimeInterval(-15 * 60))
        
        storage.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "bathroom",
            timestamp: now.addingTimeInterval(-60 * 60),
            colorHex: nil
        )
        storage.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "lights_out",
            timestamp: now.addingTimeInterval(-120 * 60),
            colorHex: nil
        )
        
        let sessionDate = repo.currentSessionDateString()
        let sleepEvents = storage.fetchSleepEvents(forSession: sessionDate)
        
        XCTAssertGreaterThan(sleepEvents.count, 0, "Should have sleep events to export")
        XCTAssertNotNil(repo.dose1Time, "Should have dose1 to export")
        XCTAssertNotNil(repo.dose2Time, "Should have dose2 to export")
        
        for event in sleepEvents {
            XCTAssertFalse(event.id.isEmpty, "Event should have ID")
            XCTAssertFalse(event.eventType.isEmpty, "Event should have type")
        }
    }
    
    func test_exportReturnsEmpty_whenNoSession() async throws {
        storage.clearAllData()
        repo.reload()
        
        let sessionDate = repo.currentSessionDateString()
        let sleepEvents = storage.fetchSleepEvents(forSession: sessionDate)
        
        XCTAssertTrue(sleepEvents.isEmpty, "Should have no events when no session")
        XCTAssertNil(repo.dose1Time, "Should have no dose1")
        XCTAssertNil(repo.dose2Time, "Should have no dose2")
    }
}

@MainActor
final class AppScreenCaptureTests: XCTestCase {
    func test_bestFullPageScrollView_prefersVisibleVerticalContentOverPagingScrollView() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))

        let pageScrollView = UIScrollView(frame: root.bounds)
        pageScrollView.contentSize = CGSize(width: 390 * 5, height: 844)
        root.addSubview(pageScrollView)

        let contentScrollView = UIScrollView(frame: CGRect(x: 0, y: 80, width: 390, height: 700))
        contentScrollView.contentSize = CGSize(width: 390, height: 1_600)
        root.addSubview(contentScrollView)

        let selected = AppScreenCapture.bestFullPageScrollView(in: root)

        XCTAssertTrue(selected === contentScrollView)
    }

    func test_bestFullPageScrollView_returnsNilWithoutVerticalOverflow() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let scrollView = UIScrollView(frame: root.bounds)
        scrollView.contentSize = root.bounds.size
        root.addSubview(scrollView)

        XCTAssertNil(AppScreenCapture.bestFullPageScrollView(in: root))
    }

    func test_bestFullPageScrollView_ignoresHiddenScrollableContent() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let scrollView = UIScrollView(frame: root.bounds)
        scrollView.contentSize = CGSize(width: 390, height: 1_600)
        scrollView.isHidden = true
        root.addSubview(scrollView)

        XCTAssertNil(AppScreenCapture.bestFullPageScrollView(in: root))
    }

    func test_bestFullPageScrollView_prefersTallestVisibleReviewContent() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))

        let nestedPreview = UIScrollView(frame: CGRect(x: 24, y: 220, width: 342, height: 300))
        nestedPreview.contentSize = CGSize(width: 342, height: 900)
        root.addSubview(nestedPreview)

        let fullReview = UIScrollView(frame: CGRect(x: 0, y: 88, width: 390, height: 692))
        fullReview.contentSize = CGSize(width: 390, height: 2_600)
        root.addSubview(fullReview)

        let selected = AppScreenCapture.bestFullPageScrollView(in: root)

        XCTAssertTrue(selected === fullReview)
    }
}

final class ReviewContextMetricTests: XCTestCase {
    func test_wakeToDose1Metric_usesLatestWakeBeforeDose1() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let olderWake = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 7, minute: 0))!
        let priorWake = calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 6, minute: 48))!
        let dose1 = calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 21, minute: 15))!
        let sameNightWake = calendar.date(from: DateComponents(year: 2026, month: 6, day: 17, hour: 6, minute: 48))!

        let events = [
            DoseTap.StoredSleepEvent(
                id: "older",
                eventType: "wake_final",
                timestamp: olderWake,
                sessionDate: "2026-06-15"
            ),
            DoseTap.StoredSleepEvent(
                id: "prior",
                eventType: "wake_final",
                timestamp: priorWake,
                sessionDate: "2026-06-16"
            ),
            DoseTap.StoredSleepEvent(
                id: "same-night",
                eventType: "wake_final",
                timestamp: sameNightWake,
                sessionDate: "2026-06-17"
            )
        ]

        let metric = buildWakeToDose1Metric(dose1Time: dose1, events: events)

        XCTAssertEqual(metric?.wakeTime, priorWake)
        XCTAssertEqual(metric?.dose1Time, dose1)
        XCTAssertEqual(metric?.minutes, 867)
        XCTAssertEqual(metric?.formattedInterval, "14h 27m")
    }

    func test_wakeToDose1Metric_returnsNilForStaleWake() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let staleWake = calendar.date(from: DateComponents(year: 2026, month: 6, day: 14, hour: 6, minute: 48))!
        let dose1 = calendar.date(from: DateComponents(year: 2026, month: 6, day: 16, hour: 21, minute: 15))!
        let events = [
            DoseTap.StoredSleepEvent(
                id: "stale",
                eventType: "wake_final",
                timestamp: staleWake,
                sessionDate: "2026-06-14"
            )
        ]

        XCTAssertNil(buildWakeToDose1Metric(dose1Time: dose1, events: events))
    }
}

final class HomeStateResolverTests: XCTestCase {
    private let currentSessionDate = "2026-01-15"

    func test_screenshotState_keepsPriorCheckInNonBlockingAndHidesDuplicateStatus() {
        let state = resolve(
            doseStatus: .noDose1,
            activeSessionDate: nil,
            incompleteSessionDate: "2026-01-14"
        )

        XCTAssertEqual(state.primary, .tonightReady)
        XCTAssertEqual(state.priorSessionReview?.sessionDate, "2026-01-14")
        XCTAssertEqual(state.priorSessionReview?.isBlocking, false)
        XCTAssertFalse(state.isBlockedByPriorSession)
        XCTAssertTrue(state.showsDosePrimaryAction)
        XCTAssertFalse(state.showsDoseStatusCard, "Tonight-ready should not show a second Ready for Dose 1 status card above the Take Dose 1 button.")
        XCTAssertFalse(state.showsWakeAction)
        XCTAssertTrue(state.showsQuickLog)
        XCTAssertFalse(state.showsLiveDoseIntervals)
    }

    func test_currentSessionIncompleteBlocksCurrentActions() {
        let state = resolve(
            doseStatus: .noDose1,
            activeSessionDate: nil,
            incompleteSessionDate: currentSessionDate
        )

        XCTAssertEqual(state.primary, .previousSessionNeedsReview)
        XCTAssertTrue(state.isBlockedByPriorSession)
        XCTAssertEqual(state.priorSessionReview?.isBlocking, true)
        XCTAssertFalse(state.showsDosePrimaryAction)
        XCTAssertFalse(state.showsQuickLog)
        XCTAssertFalse(state.showsWakeAction)
    }

    func test_dosePhasesResolveToSinglePrimaryWorkflow() {
        XCTAssertEqual(resolve(doseStatus: .dose1TimeUnknown).primary, .dose1TimeUnknown)
        XCTAssertEqual(resolve(doseStatus: .beforeWindow).primary, .dose2Waiting)
        XCTAssertEqual(resolve(doseStatus: .active).primary, .dose2Ready)
        XCTAssertEqual(resolve(doseStatus: .nearClose).primary, .dose2Ready)
        XCTAssertEqual(resolve(doseStatus: .closed).primary, .dose2NeedsResolution)

        let unknownState = resolve(doseStatus: .dose1TimeUnknown, activeSessionDate: currentSessionDate)
        XCTAssertTrue(unknownState.showsDoseStatusCard)
        XCTAssertTrue(unknownState.showsDosePrimaryAction)
        XCTAssertFalse(unknownState.showsWakeAction)
        XCTAssertTrue(unknownState.showsSessionSummary)
        XCTAssertTrue(unknownState.showsLiveDoseIntervals)

        let activeState = resolve(doseStatus: .active, activeSessionDate: currentSessionDate)
        XCTAssertTrue(activeState.showsDoseStatusCard)
        XCTAssertTrue(activeState.showsDosePrimaryAction)
        XCTAssertFalse(activeState.showsWakeAction)
        XCTAssertTrue(activeState.showsLiveDoseIntervals)
    }

    func test_completedAndFinalizingUseWakeActionInsteadOfDoseButton() {
        let completed = resolve(doseStatus: .completed, activeSessionDate: currentSessionDate)
        XCTAssertEqual(completed.primary, .morningCloseout)
        XCTAssertFalse(completed.showsDosePrimaryAction)
        XCTAssertTrue(completed.showsWakeAction)

        let finalizing = resolve(doseStatus: .finalizing, activeSessionDate: currentSessionDate)
        XCTAssertEqual(finalizing.primary, .morningCloseout)
        XCTAssertFalse(finalizing.showsDosePrimaryAction)
        XCTAssertTrue(finalizing.showsWakeAction)
    }

    func test_completedCheckInResolvesToReviewOnly() {
        let state = resolve(
            doseStatus: .completed,
            activeSessionDate: nil,
            checkInCompleted: true,
            hasMorningCheckIn: true
        )

        XCTAssertEqual(state.primary, .reviewOnly)
        XCTAssertFalse(state.showsDosePrimaryAction)
        XCTAssertFalse(state.showsWakeAction)
        XCTAssertFalse(state.showsQuickLog)
        XCTAssertTrue(state.showsWeeklyInsights)
    }

    private func resolve(
        doseStatus: DoseStatus,
        activeSessionDate: String? = nil,
        incompleteSessionDate: String? = nil,
        awaitingRolloverMessage: String? = nil,
        checkInCompleted: Bool = false,
        hasMorningCheckIn: Bool = false
    ) -> HomePresentationState {
        HomeStateResolver.resolve(
            doseStatus: doseStatus,
            currentSessionDate: currentSessionDate,
            activeSessionDate: activeSessionDate,
            incompleteSessionDate: incompleteSessionDate,
            awaitingRolloverMessage: awaitingRolloverMessage,
            checkInCompleted: checkInCompleted,
            hasMorningCheckIn: hasMorningCheckIn
        )
    }
}

// MARK: - Full UI State Tests

@MainActor
final class UIStateTests: XCTestCase {
    
    private var storage: EventStorage!
    private var repo: SessionRepository!
    private var previousPrepTimeMinutes: Int!
    
    /// Fixed clock well after the 18:00 UTC rollover so dose times at
    /// `Date() - N min` never cross a session boundary on CI (UTC).
    private let fixedNow: Date = {
        ISO8601DateFormatter().date(from: "2026-01-15T23:00:00Z")!
    }()
    
    override func setUp() async throws {
        previousPrepTimeMinutes = UserSettingsManager.shared.prepTimeMinutes
        UserSettingsManager.shared.prepTimeMinutes = 18 * 60
        storage = EventStorage.shared
        repo = SessionRepository(
            storage: storage,
            clock: { [fixedNow] in fixedNow },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        storage.clearAllData()
        repo.reload()
    }
    
    override func tearDown() async throws {
        storage.clearAllData()
        UserSettingsManager.shared.prepTimeMinutes = previousPrepTimeMinutes
    }
    
    // MARK: - Phase Transition Tests
    
    func test_phaseTransitions_fullCycle() async throws {
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "Initial phase should be noDose1")
        
        let dose1Time = fixedNow.addingTimeInterval(-100 * 60)
        repo.setDose1Time(dose1Time)
        XCTAssertEqual(repo.currentContext.phase, .beforeWindow, "Should be beforeWindow when window not open")
        
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        XCTAssertEqual(repo.currentContext.phase, .active, "Should be active when in window")
        
        repo.setDose1Time(fixedNow.addingTimeInterval(-235 * 60))
        XCTAssertEqual(repo.currentContext.phase, .nearClose, "Should be nearClose near window end")
        
        repo.setDose1Time(fixedNow.addingTimeInterval(-250 * 60))
        XCTAssertEqual(repo.currentContext.phase, .closed, "Should be closed past window")
    }
    
    func test_completedPhase_afterDose2() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        repo.setDose2Time(fixedNow)
        XCTAssertEqual(repo.currentContext.phase, .completed, "Should be completed after dose2")
    }
    
    func test_completedPhase_afterSkip() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        repo.skipDose2()
        XCTAssertEqual(repo.currentContext.phase, .completed, "Should be completed after skip")
    }

    func test_defaultTimelineMode_closedSession_staysLiveForLateDose() {
        let mode = defaultTimelineMode(
            status: .closed,
            reviewSessionAvailable: true,
            currentHour: 9
        )

        XCTAssertEqual(mode, .live, "Closed sessions should stay on the live surface so late Dose 2 remains actionable")
    }

    func test_defaultTimelineMode_completedSession_usesReview() {
        let mode = defaultTimelineMode(
            status: .completed,
            reviewSessionAvailable: true,
            currentHour: 9
        )

        XCTAssertEqual(mode, .review)
    }
    
    // MARK: - Snooze State Tests
    
    func test_snoozeState_throughCycles() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        
        if case .snoozeEnabled = repo.currentContext.snooze {
        } else {
            XCTFail("Snooze should be enabled initially")
        }
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        XCTAssertEqual(repo.snoozeCount, 1)
        
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        XCTAssertEqual(repo.snoozeCount, 2)
        
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        XCTAssertEqual(repo.snoozeCount, 3)
        if case .snoozeDisabled = repo.currentContext.snooze {
        } else {
            XCTFail("Snooze should be disabled at max")
        }
    }
    
    func test_snoozeDisabled_nearWindowEnd() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-230 * 60))
        if case .snoozeDisabled = repo.currentContext.snooze {
        } else {
            XCTFail("Snooze should be disabled when <15 min remain")
        }
    }
    
    // MARK: - Skip State Tests
    
    func test_skipState_enabledInActiveWindow() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        if case .skipEnabled = repo.currentContext.skip {
        } else {
            XCTFail("Skip should be enabled in active window")
        }
    }
    
    func test_skipState_disabledAfterSkip() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        repo.skipDose2()
        if case .skipDisabled = repo.currentContext.skip {
        } else {
            XCTFail("Skip should be disabled after skip")
        }
    }
    
    // MARK: - Primary CTA Tests
    
    func test_primaryCTA_changesWithPhase() async throws {
        if case .disabled = repo.currentContext.primary {
        } else {
            XCTFail("Primary should be disabled without dose1")
        }
        
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        switch repo.currentContext.primary {
        case .takeNow, .takeBeforeWindowEnds:
            break
        default:
            XCTFail("Primary should be take action in active window")
        }
        
        repo.setDose2Time(fixedNow)
        if case .disabled = repo.currentContext.primary {
        } else {
            XCTFail("Primary should be disabled after completion")
        }
    }

    func test_primaryCTA_closedPhase_requiresRecordResolution() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-250 * 60))
        XCTAssertEqual(repo.currentContext.phase, .closed)

        switch repo.currentContext.primary {
        case .resolveExpiredRecord(let reason):
            XCTAssertFalse(reason.isEmpty, "Resolution CTA should include rationale.")
        default:
            XCTFail("Closed phase should surface .resolveExpiredRecord.")
        }
    }
    
    // MARK: - Settings State Tests
    
    func test_settings_persistenceRoundTrip() {
        let defaults = UserDefaults.standard
        let testKey = "test_reduced_motion"
        
        defaults.set(true, forKey: testKey)
        XCTAssertTrue(defaults.bool(forKey: testKey), "Should persist boolean setting")
        defaults.removeObject(forKey: testKey)
    }
    
    func test_settings_targetMinutesPersistence() {
        let defaults = UserDefaults.standard
        let key = "dose2_target_minutes"
        
        defaults.removeObject(forKey: key)
        let defaultValue = defaults.integer(forKey: key)
        XCTAssertEqual(defaultValue, 0, "Missing key returns 0")
        
        defaults.set(180, forKey: key)
        XCTAssertEqual(defaults.integer(forKey: key), 180, "Should persist custom target")
        defaults.removeObject(forKey: key)
    }
    
    // MARK: - Timer Display Tests
    
    func test_remainingTime_availableInWindow() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        let remaining = repo.currentContext.remainingToMax
        XCTAssertNotNil(remaining, "Should have remainingToMax in window")
        if let secs = remaining {
            XCTAssertGreaterThan(secs, 0, "Remaining should be positive in window")
        }
    }
    
    func test_remainingTime_nilWithNoSession() async throws {
        let remaining = repo.currentContext.remainingToMax
        XCTAssertNil(remaining, "No remaining time without session")
    }
}

// MARK: - PreSleep Card State Tests

final class PreSleepCardStateTests: XCTestCase {
    func test_preSleepCardState_loggedHidesCTA() {
        let log = StoredPreSleepLog(
            id: "log-123",
            sessionId: "2025-12-26",
            createdAtUtc: "2025-12-26T03:22:00Z",
            localOffsetMinutes: -300,
            completionState: "complete",
            answers: nil
        )
        let loggedState = PreSleepCardState(log: log)
        XCTAssertTrue(loggedState.isLogged)
        XCTAssertEqual(loggedState.action, .edit(id: "log-123"))
        
        let emptyState = PreSleepCardState(log: nil)
        XCTAssertFalse(emptyState.isLogged)
        XCTAssertEqual(emptyState.action, .start)
    }
    
    func test_preSleepCardState_editActionUsesSameId() {
        let log = StoredPreSleepLog(
            id: "log-999",
            sessionId: "2025-12-26",
            createdAtUtc: "2025-12-26T05:00:00Z",
            localOffsetMinutes: 0,
            completionState: "complete",
            answers: nil
        )
        let state = PreSleepCardState(log: log)
        XCTAssertEqual(state.action, .edit(id: "log-999"))
    }
}

final class SavedPainPatternTests: XCTestCase {
    func testTemplateSeedDoesNotSupplyNightlyReplacementIdentity() {
        let back = PreSleepLogAnswers.PainEntry(area: .midBack, side: .both, intensity: 2, sensations: [.tightness])
        let template = GranularPainEntryEditorView(initialEntry: back, replacesInitialEntry: false) { _ in }
        let edit = GranularPainEntryEditorView(initialEntry: back) { _ in }
        XCTAssertNil(template.replacementEntryKey)
        XCTAssertEqual(edit.replacementEntryKey, back.entryKey)
    }
    func testIndependentPatternsSurviveRestartAndForgetWithoutChangingCopies() throws {
        let suite = "pain-pattern-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SavedPainPatternStore(defaults: defaults)
        let back = PreSleepLogAnswers.PainEntry(area: .midBack, side: .both, intensity: 2, sensations: [.throbbing, .tightness], pattern: .constant)
        let feet = PreSleepLogAnswers.PainEntry(area: .ankleFoot, side: .both, intensity: 5, sensations: [.pinsNeedles, .numbness], pattern: .intermittent, notes: "Recurring feet symptoms")
        try store.remember(back)
        try store.remember(feet)
        let restarted = SavedPainPatternStore(defaults: defaults)
        XCTAssertEqual(Set(restarted.entries), Set([back, feet]))
        var reviewed = back
        reviewed.intensity = 4
        XCTAssertEqual(restarted.entries.first { $0.entryKey == back.entryKey }?.intensity, 2)
        try restarted.forget(back.entryKey)
        XCTAssertEqual(SavedPainPatternStore(defaults: defaults).entries, [feet])
        XCTAssertEqual(back.intensity, 2, "Forgetting a preference cannot mutate a saved observation")
        defaults.removePersistentDomain(forName: suite)
        restarted.reloadFromPreferences()
        XCTAssertTrue(restarted.entries.isEmpty, "Cleared preferences must also clear the in-memory pattern list")
    }

    func testUnreadablePreferencesAreNotOverwritten() throws {
        let suite = "pain-pattern-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("invalid".utf8), forKey: SavedPainPatternStore.key)
        let store = SavedPainPatternStore(defaults: defaults)
        XCTAssertNotNil(store.loadError)
        XCTAssertThrowsError(try store.remember(.init(area: .midBack, side: .both, intensity: 2, sensations: [.tightness])))
        XCTAssertEqual(defaults.data(forKey: SavedPainPatternStore.key), Data("invalid".utf8))
    }
}

final class CheckInCarryForwardTests: XCTestCase {
    func test_preSleepCarryForwardKeepsOnlyReusableRoomSetup() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let sourceDate = try XCTUnwrap(AppFormatters.parseISO8601Flexible("2026-01-10T02:15:00Z"))
        let referenceDate = try XCTUnwrap(AppFormatters.parseISO8601Flexible("2026-01-15T23:00:00Z"))

        var answers = DoseTap.PreSleepLogAnswers()
        answers.intendedSleepTime = .thirtyMin
        answers.stressLevel = 3
        answers.stressDrivers = [.work, .health]
        answers.stressNotes = "one-off stress note"
        answers.stimulants = .coffee
        answers.caffeineLastIntakeAt = sourceDate
        answers.caffeineLastAmountMg = 12
        answers.caffeineDailyTotalMg = 24
        answers.alcohol = .one
        answers.alcoholLastDrinkAt = sourceDate
        answers.alcoholLastAmountDrinks = 1
        answers.alcoholDailyTotalDrinks = 1
        answers.plannedTotalNightlyMg = 9000
        answers.plannedDose1Mg = 4500
        answers.plannedDose2Mg = 4500
        answers.plannedDoseSplitRatio = [0.5, 0.5]
        answers.napCount = 2
        answers.napTotalMinutes = 40
        answers.napLastEndAt = sourceDate
        answers.exercise = .light
        answers.exerciseLastAt = sourceDate.addingTimeInterval(-3600)
        answers.screensInBed = .briefly
        answers.screensLastUsedAt = sourceDate.addingTimeInterval(1800)
        answers.roomTemp = .cool
        answers.noiseLevel = .quiet
        answers.sleepAidSelections = [.fan]
        answers.notes = "one-off note"

        let carried = answers.carriedForwardForNewNight(referenceDate: referenceDate, calendar: calendar)

        XCTAssertEqual(carried.roomTemp, .cool)
        XCTAssertEqual(carried.noiseLevel, .quiet)
        XCTAssertEqual(carried.sleepAidSelections, [.fan])
        let encoded = try JSONEncoder().encode(carried)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["roomTemp", "noiseLevel", "sleepAidSelections"]))
        // Carry-forward never mutates the previous night's stored answers.
        XCTAssertEqual(answers.caffeineLastIntakeAt, sourceDate)
        XCTAssertEqual(answers.stressNotes, "one-off stress note")
    }

    func test_preSleepNoAlcoholAndNoCaffeineRequireFreshAnswers() throws {
        var previous = DoseTap.PreSleepLogAnswers()
        previous.alcohol = DoseTap.PreSleepLogAnswers.AlcoholLevel.none
        previous.stimulants = DoseTap.PreSleepLogAnswers.Stimulants.none
        let fresh = previous.carriedForwardForNewNight(referenceDate: Date(timeIntervalSince1970: 0))
        XCTAssertNil(fresh.alcohol)
        XCTAssertNil(fresh.stimulants)
        XCTAssertFalse(fresh.hasCaffeineIntake)
    }

    func test_existingPreSleepAnswersRoundTripWithoutApplyingNewNightDefaults() throws {
        var previous = DoseTap.PreSleepLogAnswers()
        previous.alcohol = .one
        previous.caffeineLastIntakeAt = Date(timeIntervalSince1970: 100)
        previous.notes = "Existing night, not a new observation"
        let encoded = try JSONEncoder().encode(previous)
        let reopened = try JSONDecoder().decode(DoseTap.PreSleepLogAnswers.self, from: encoded)
        XCTAssertEqual(reopened.alcohol, .one)
        XCTAssertEqual(reopened.caffeineLastIntakeAt, previous.caffeineLastIntakeAt)
        XCTAssertEqual(reopened.notes, previous.notes)
    }

    func test_applyingRoomSetupDoesNotOverwriteCurrentOrHistoryAnswers() throws {
        var previous = DoseTap.PreSleepLogAnswers()
        previous.roomTemp = .cool
        previous.noiseLevel = .quiet
        previous.sleepAidSelections = [.fan]
        previous.stressNotes = "Yesterday"
        previous.alcohol = .one
        var current = DoseTap.PreSleepLogAnswers()
        current.stressNotes = "Today's answer"
        current.alcohol = DoseTap.PreSleepLogAnswers.AlcoholLevel.none
        current.sleepAidSelections = [.earplugs]
        let merged = current.applyingRememberedRoomSetup(from: previous)
        XCTAssertEqual(merged.roomTemp, .cool)
        XCTAssertEqual(merged.stressNotes, "Today's answer")
        XCTAssertEqual(merged.alcohol, DoseTap.PreSleepLogAnswers.AlcoholLevel.none)
        XCTAssertEqual(merged.sleepAidSelections, [.earplugs])
        XCTAssertEqual(previous.stressNotes, "Yesterday")
    }

    @MainActor
    func test_morningFallbackRemembersSetupWithoutPriorObservations() throws {
        let storage = EventStorage.shared
        storage.clearAllData()
        SessionRepository.shared.reload()
        UserDefaults.standard.removeObject(forKey: "morningCheckIn.rememberSettings")
        UserDefaults.standard.removeObject(forKey: "morningCheckIn.savedSettings")
        defer {
            storage.clearAllData()
            SessionRepository.shared.reload()
            UserDefaults.standard.removeObject(forKey: "morningCheckIn.rememberSettings")
            UserDefaults.standard.removeObject(forKey: "morningCheckIn.savedSettings")
        }

        let repo = SessionRepository.shared
        repo.saveMorningCheckIn(
            SQLiteStoredMorningCheckIn(
                id: "prior-checkin",
                sessionId: "prior-session",
                timestamp: try XCTUnwrap(AppFormatters.parseISO8601Flexible("2026-01-14T12:00:00Z")),
                sessionDate: "2026-01-14",
                sleepQuality: 4,
                feelRested: DoseTap.RestedLevel.well.rawValue,
                grogginess: DoseTap.GrogginessLevel.none.rawValue,
                sleepInertiaDuration: DoseTap.SleepInertiaDuration.lessThanFive.rawValue,
                dreamRecall: DoseTap.DreamRecallType.normal.rawValue,
                hasPhysicalSymptoms: true,
                physicalSymptomsJson: #"{"hasHeadache":true,"isMigraine":true}"#,
                hasRespiratorySymptoms: true,
                respiratorySymptomsJson: #"{"feelingFeverish":true}"#,
                mentalClarity: 4,
                mood: DoseTap.MoodLevel.good.rawValue,
                anxietyLevel: DoseTap.AnxietyLevel.none.rawValue,
                stressLevel: 2,
                stressContextJson: #"{"drivers":["work"],"notes":"routine"}"#,
                readinessForDay: 4,
                hadSleepParalysis: true,
                hadHallucinations: true,
                hadAutomaticBehavior: true,
                fellOutOfBed: true,
                hadConfusionOnWaking: true,
                usedSleepTherapy: true,
                sleepTherapyJson: #"{"device":"CPAP","compliance":95}"#,
                hasSleepEnvironment: true,
                sleepEnvironmentJson: #"{"roomTemp":"cool","noiseLevel":"quiet","sleepAids":"fan"}"#,
                timingContextJson: #"{"nightType":"work_night","dose2TakenReason":"forgot_to_tap","dose2ReasonNotes":"old reason"}"#,
                notes: "old one-off note"
            ),
            sessionDateOverride: "2026-01-14"
        )

        let viewModel = MorningCheckInViewModel(sessionId: "new-session", sessionDate: "2026-01-15")

        XCTAssertTrue(viewModel.rememberSettings)
        assertNoPriorMorningObservations(viewModel)
        XCTAssertEqual(viewModel.sleepTherapyDevice, .cpap)
        XCTAssertEqual(viewModel.sleepEnvironmentRoomTemp, .cool)
        XCTAssertEqual(viewModel.sleepEnvironmentNoiseLevel, .quiet)
        XCTAssertEqual(viewModel.sleepEnvironmentSleepAid, .fan)
        XCTAssertEqual(viewModel.nightType, .unsure)
        XCTAssertNil(viewModel.dose2TakenReason)
        XCTAssertTrue(viewModel.dose2ReasonNotes.isEmpty)
        XCTAssertTrue(viewModel.notes.isEmpty)
        let prior = try XCTUnwrap(repo.fetchMorningCheckIn(for: "2026-01-14"))
        let edited = MorningCheckInViewModel(sessionId: "prior-session", sessionDate: "2026-01-14", existing: prior)
        XCTAssertEqual(edited.sleepQuality, 4)
        XCTAssertTrue(edited.hasHeadache)
        XCTAssertTrue(edited.hadSleepParalysis)
        XCTAssertTrue(edited.usedSleepTherapy)
        XCTAssertEqual(edited.sleepTherapyCompliance, 95)
        XCTAssertEqual(edited.stressLevel, 2)
        XCTAssertEqual(edited.notes, "old one-off note")
    }

    @MainActor
    func test_legacySavedMorningSettingsWhitelistAndNewPreferencePayload() throws {
        let defaults = UserDefaults.standard
        let keys = ["morningCheckIn.rememberSettings", "morningCheckIn.savedSettings"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.set(true, forKey: keys[0])
        let legacy = #"{"sleepQuality":1,"feelRested":"Well Rested","mentalClarity":1,"readinessForDay":1,"stressLevel":5,"stressDrivers":["work"],"stressNotes":"old stress","usedSleepTherapy":true,"sleepTherapyDevice":"CPAP","sleepTherapyCompliance":12,"sleepTherapyNotes":"old therapy","hasSleepEnvironment":true,"sleepEnvironmentRoomTemp":"cool","sleepEnvironmentNoiseLevel":"quiet","sleepEnvironmentSleepAid":"fan","sleepEnvironmentNotes":"old room","pharmacogenomicFastMetabolizer":true,"pharmacogenomicClinicianReviewed":true,"coMedicationNotes":"old medication"}"#.data(using: .utf8)!
        defaults.set(legacy, forKey: keys[1])
        let fresh = MorningCheckInViewModel(sessionId: "new", sessionDate: "2026-01-15")
        assertNoPriorMorningObservations(fresh)
        XCTAssertEqual(fresh.sleepTherapyDevice, .cpap)
        XCTAssertEqual(fresh.sleepEnvironmentRoomTemp, .cool)
        XCTAssertEqual(defaults.data(forKey: keys[1]), legacy, "Opening a form must not rewrite the prior preference payload")
        fresh.saveSettingsForNextTime()
        let saved = try XCTUnwrap(defaults.data(forKey: keys[1]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["sleepTherapyDevice", "sleepEnvironmentRoomTemp", "sleepEnvironmentNoiseLevel", "sleepEnvironmentSleepAid"]))
        assertNoPriorMorningObservations(MorningCheckInViewModel(sessionId: "next", sessionDate: "2026-01-16"))
        fresh.stressLevel = 4
        fresh.setRememberSettingsEnabled(false)
        XCTAssertEqual(fresh.stressLevel, 4)
        XCTAssertNil(defaults.data(forKey: keys[1]))
        XCTAssertEqual(MorningCheckInViewModel(sessionId: "off", sessionDate: "2026-01-17").sleepTherapyDevice, .none)
    }

    @MainActor
    private func assertNoPriorMorningObservations(_ model: MorningCheckInViewModel, file: StaticString = #filePath, line: UInt = #line) {
        let baseline = MorningCheckInViewModel(sessionId: "baseline", sessionDate: "2026-01-15", loadRememberedSettings: false)
        let actual = model.toStoredCheckIn()
        let expected = baseline.toStoredCheckIn()
        XCTAssertEqual(actual.sleepQuality, expected.sleepQuality, file: file, line: line)
        XCTAssertEqual(actual.feelRested, expected.feelRested, file: file, line: line)
        XCTAssertEqual(actual.grogginess, expected.grogginess, file: file, line: line)
        XCTAssertEqual(actual.sleepInertiaDuration, expected.sleepInertiaDuration, file: file, line: line)
        XCTAssertEqual(actual.mentalClarity, expected.mentalClarity, file: file, line: line)
        XCTAssertEqual(actual.mood, expected.mood, file: file, line: line)
        XCTAssertEqual(actual.dreamRecall, expected.dreamRecall, file: file, line: line)
        XCTAssertEqual(actual.anxietyLevel, expected.anxietyLevel, file: file, line: line)
        XCTAssertEqual(actual.readinessForDay, expected.readinessForDay, file: file, line: line)
        XCTAssertNil(actual.stressLevel, file: file, line: line)
        XCTAssertFalse(actual.hasPhysicalSymptoms || actual.hasRespiratorySymptoms || actual.usedSleepTherapy || actual.hasSleepEnvironment, file: file, line: line)
        XCTAssertFalse(actual.hadSleepParalysis || actual.hadHallucinations || actual.hadAutomaticBehavior || actual.fellOutOfBed || actual.hadConfusionOnWaking, file: file, line: line)
        XCTAssertNil(actual.physicalSymptomsJson, file: file, line: line)
        XCTAssertNil(actual.sleepTherapyJson, file: file, line: line)
        XCTAssertNil(actual.sleepEnvironmentJson, file: file, line: line)
        XCTAssertTrue(model.stressNotes.isEmpty && model.coMedicationNotes.isEmpty && model.sleepTherapyNotes.isEmpty && model.sleepEnvironmentNotes.isEmpty, file: file, line: line)
        XCTAssertFalse(model.hasClinicalContext, file: file, line: line)
    }
}

@MainActor
final class DashboardStressTrendTests: XCTestCase {
    func test_stressTrendAnalytics_captureCarryoverAndHighStressImpact() throws {
        let model = DashboardAnalyticsModel()
        model.selectedRange = .all
        model.nights = [
            makeNight(
                sessionDate: "2026-01-12",
                bedtimeStress: 5,
                bedtimeDrivers: [.work],
                wakeStress: 4,
                wakeDrivers: [.financial],
                sleepQuality: 3,
                readiness: 3,
                intervalMinutes: 180
            ),
            makeNight(
                sessionDate: "2026-01-11",
                bedtimeStress: 2,
                bedtimeDrivers: [.relationship],
                wakeStress: 1,
                wakeDrivers: [],
                sleepQuality: 4,
                readiness: 4,
                intervalMinutes: 170
            ),
            makeNight(
                sessionDate: "2026-01-10",
                bedtimeStress: 4,
                bedtimeDrivers: [.work, .health],
                wakeStress: 5,
                wakeDrivers: [.work],
                sleepQuality: 2,
                readiness: 2,
                intervalMinutes: 210
            )
        ]

        XCTAssertEqual(model.stressTrendNightCount, 3)
        XCTAssertEqual(model.topRecurringStressDriver, .work)
        XCTAssertEqual(model.topCarryoverStressDriver, .work)
        XCTAssertEqual(model.recurringStressDrivers.first?.totalCount, 2)
        XCTAssertEqual(model.recurringStressDrivers.first?.carryoverCount, 1)
        XCTAssertEqual(model.stressCarryoverNightRate ?? 0, 50, accuracy: 0.01)
        XCTAssertEqual(model.sleepQualityByHighBedtimeStress.high ?? 0, 2.5, accuracy: 0.01)
        XCTAssertEqual(model.sleepQualityByHighBedtimeStress.lower ?? 0, 4.0, accuracy: 0.01)
        XCTAssertEqual(model.readinessByHighBedtimeStress.high ?? 0, 2.5, accuracy: 0.01)
        XCTAssertEqual(model.readinessByHighBedtimeStress.lower ?? 0, 4.0, accuracy: 0.01)
        XCTAssertEqual(model.intervalByHighBedtimeStress.high ?? 0, 195, accuracy: 0.01)
        XCTAssertEqual(model.intervalByHighBedtimeStress.lower ?? 0, 170, accuracy: 0.01)
    }

    private func makeNight(
        sessionDate: String,
        bedtimeStress: Int,
        bedtimeDrivers: [CommonStressDriver],
        wakeStress: Int,
        wakeDrivers: [CommonStressDriver],
        sleepQuality: Double,
        readiness: Int,
        intervalMinutes: Int
    ) -> DashboardNightAggregate {
        let baseDate = AppFormatters.sessionDate.date(from: sessionDate) ?? Date()
        return DashboardNightAggregate(
            sessionDate: sessionDate,
            dose1Time: baseDate,
            dose2Time: baseDate.addingTimeInterval(TimeInterval(intervalMinutes * 60)),
            dose2Skipped: false,
            snoozeCount: 0,
            extraDoseCount: 0,
            events: [],
            morningCheckIn: makeMorningCheckIn(
                sessionDate: sessionDate,
                timestamp: baseDate.addingTimeInterval(8 * 60 * 60),
                sleepQuality: sleepQuality,
                readiness: readiness,
                stressLevel: wakeStress,
                stressDrivers: wakeDrivers
            ),
            preSleepLog: makePreSleepLog(
                sessionDate: sessionDate,
                timestamp: baseDate,
                stressLevel: bedtimeStress,
                stressDrivers: bedtimeDrivers
            ),
            healthSummary: nil,
            whoopSummary: nil,
            duplicateClusterCount: 0,
            napSummary: SessionRepository.NapSummary(count: 0, totalMinutes: 0)
        )
    }

    private func makePreSleepLog(
        sessionDate: String,
        timestamp: Date,
        stressLevel: Int,
        stressDrivers: [CommonStressDriver]
    ) -> DoseTap.StoredPreSleepLog {
        DoseTap.StoredPreSleepLog(
            id: "pre-\(sessionDate)",
            sessionId: sessionDate,
            createdAtUtc: ISO8601DateFormatter().string(from: timestamp),
            localOffsetMinutes: 0,
            completionState: "complete",
            answers: DoseTap.PreSleepLogAnswers(
                stressLevel: stressLevel,
                stressDrivers: stressDrivers
            )
        )
    }

    private func makeMorningCheckIn(
        sessionDate: String,
        timestamp: Date,
        sleepQuality: Double,
        readiness: Int,
        stressLevel: Int,
        stressDrivers: [CommonStressDriver]
    ) -> DoseTap.StoredMorningCheckIn {
        DoseTap.StoredMorningCheckIn(
            id: "morning-\(sessionDate)",
            sessionId: sessionDate,
            timestamp: timestamp,
            sessionDate: sessionDate,
            sleepQuality: sleepQuality,
            stressLevel: stressLevel,
            stressContextJson: stressDrivers.isEmpty ? nil : stressContextJson(drivers: stressDrivers),
            readinessForDay: readiness
        )
    }

    private func stressContextJson(drivers: [CommonStressDriver]) -> String {
        let payload: [String: Any] = [
            "drivers": drivers.map(\.rawValue),
            "progression": CommonStressProgression.same.rawValue,
            "notes": ""
        ]
        let data = try? JSONSerialization.data(withJSONObject: payload)
        return String(data: data ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    }
}

@MainActor
final class DashboardDoseIntegrityMetricTests: XCTestCase {
    func test_missingDose2OutcomesAreVisibleAndExcludedOnlyFromRecordedOnTimeRate() {
        let model = DashboardAnalyticsModel()
        model.selectedRange = .all
        model.nights = [
            makeNight(sessionDate: "2026-08-29", intervalMinutes: 180),
            makeNight(sessionDate: "2026-08-28", intervalMinutes: 260),
            makeNight(sessionDate: "2026-08-27", intervalMinutes: nil)
        ]

        XCTAssertEqual(model.eligibleDose2OutcomeCount, 3)
        XCTAssertEqual(model.recordedDose2OutcomeCount, 2)
        XCTAssertEqual(model.missingDose2OutcomeCount, 1)
        XCTAssertEqual(model.onTimePercentage ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(model.completionRate ?? 0, 200.0 / 3.0, accuracy: 0.001)
    }

    func test_timeZoneLabelIncludesIdentifierAndDateSpecificOffset() throws {
        let timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let summer = try XCTUnwrap(AppFormatters.parseISO8601Flexible("2026-08-29T12:00:00Z"))

        XCTAssertEqual(
            AppFormatters.timeZoneLabel(timeZone: timeZone, at: summer),
            "America/New_York (UTC-04:00)"
        )
    }

    private func makeNight(sessionDate: String, intervalMinutes: Int?) -> DashboardNightAggregate {
        let dose1 = AppFormatters.sessionDate.date(from: sessionDate) ?? Date()
        return DashboardNightAggregate(
            sessionDate: sessionDate,
            dose1Time: dose1,
            dose2Time: intervalMinutes.map { dose1.addingTimeInterval(TimeInterval($0 * 60)) },
            dose2Skipped: false,
            snoozeCount: 0,
            extraDoseCount: 0,
            events: [],
            morningCheckIn: nil,
            preSleepLog: nil,
            healthSummary: nil,
            whoopSummary: nil,
            duplicateClusterCount: 0,
            napSummary: SessionRepository.NapSummary(count: 0, totalMinutes: 0)
        )
    }
}

// MARK: - UI/UX review fixes (DOSETAP-90, DOSETAP-91, DOSETAP-93)

final class DoseControlCopyTests: XCTestCase {
    func testLockCancelsAnUnusedReviewButKeepsSaveFailuresUntilClosed() {
        XCTAssertTrue(DoseReviewLifecycle.dismissOnInactivity(saving: false, error: nil))
        // Inactive arrives during a save. A failure arrives before background.
        XCTAssertFalse(DoseReviewLifecycle.dismissOnInactivity(saving: true, error: nil))
        XCTAssertFalse(DoseReviewLifecycle.dismissOnInactivity(saving: false, error: "Could not save"))
    }

    private let allStatuses: [DoseStatus] = [.noDose1, .dose1TimeUnknown, .beforeWindow, .active, .nearClose, .closed, .completed, .finalizing]

    func test_spokenLabelContainsVisibleTitleForEveryStatus() {
        for status in allStatuses {
            for (isSkipped, hasDose2) in [(false, false), (true, false), (false, true)] {
                let copy = DoseControlCopy.primary(status: status, isSkipped: isSkipped, hasDose2: hasDose2)
                let visible = copy.title.replacingOccurrences(of: " ✓", with: "")
                XCTAssertTrue(copy.accessibilityLabel.contains(visible),
                              "Voice Control needs the visible text in the label for \(status)")
                XCTAssertFalse(copy.accessibilityLabel.lowercased().hasSuffix("button"),
                               "VoiceOver already announces the button trait for \(status)")
            }
        }
    }

    func test_waitingStateSaysTapStartsEarlyReviewNotARecord() {
        let copy = DoseControlCopy.primary(status: .beforeWindow, isSkipped: false, hasDose2: false)
        let late = DoseControlCopy.primary(status: .closed, isSkipped: false, hasDose2: false)
        XCTAssertEqual(copy.title, "Review Dose 2")
        XCTAssertEqual(copy.title, late.title)
        XCTAssertEqual(copy.subtitle, "Early · Only log a dose already taken")
        XCTAssertEqual(late.subtitle, "Late · Only log a dose already taken")
        XCTAssertTrue(copy.accessibilityHint.contains("Nothing is recorded unless you confirm"))
    }

    func testDose2HoldNeedsAllThreeSecondsAndCannotLeaveTheControl() {
        let hold = Dose2Hold(start: CGPoint(x: 40, y: 20), timestamp: 100)
        XCTAssertFalse(hold.completed(at: 102.999))
        XCTAssertFalse(hold.completed(at: .infinity))
        XCTAssertFalse(Dose2Hold(start: .zero, timestamp: -.infinity).completed(at: 103))
        XCTAssertTrue(hold.completed(at: 103))
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 64)
        XCTAssertTrue(hold.contains(CGPoint(x: 72, y: 20), in: bounds))
        XCTAssertFalse(hold.contains(CGPoint(x: 73, y: 20), in: bounds))
        XCTAssertFalse(hold.contains(CGPoint(x: 40, y: -1), in: bounds))
    }

    func test_missedDose2OffersCorrection() {
        let copy = DoseControlCopy.primary(status: .completed, isSkipped: true, hasDose2: false)
        XCTAssertEqual(copy.title, "Correct Dose 2 Record")
    }

    func test_snoozeLabelUsesConfiguredMinutesWithinLimits() {
        XCTAssertEqual(DoseControlCopy.snoozeLabel(minutes: 10), "Snooze +10m")
        XCTAssertEqual(DoseControlCopy.snoozeLabel(minutes: 15), "Snooze +15m")
        XCTAssertEqual(DoseControlCopy.snoozeLabel(minutes: 0), "Snooze +1m")
        XCTAssertEqual(DoseControlCopy.snoozeLabel(minutes: 90), "Snooze +30m")
    }

    func test_alarmReviewRequestOnlyStartsDose2ReviewPhases() {
        XCTAssertTrue(CompactDoseButton.respondsToDose2ReviewRequest(.active))
        XCTAssertTrue(CompactDoseButton.respondsToDose2ReviewRequest(.nearClose))
        XCTAssertTrue(CompactDoseButton.respondsToDose2ReviewRequest(.beforeWindow))
        XCTAssertTrue(CompactDoseButton.respondsToDose2ReviewRequest(.closed))
        XCTAssertFalse(CompactDoseButton.respondsToDose2ReviewRequest(.noDose1), "The alarm must never start Dose 1")
        XCTAssertFalse(CompactDoseButton.respondsToDose2ReviewRequest(.dose1TimeUnknown), "Unknown Dose 1 time must never start a prospective Dose 2 review")
        XCTAssertFalse(CompactDoseButton.respondsToDose2ReviewRequest(.completed))
        XCTAssertFalse(CompactDoseButton.respondsToDose2ReviewRequest(.finalizing))
    }
}

final class QuickLogLayoutTests: XCTestCase {
    func test_tonightShowsEverySlotSettingsAllow() {
        XCTAssertEqual(UserSettingsManager.maxQuickLogButtons, 16)
        XCTAssertEqual(QuickEventPanel.columns(forCount: 16, isAccessibilitySize: false), 4, "16 buttons use a 4x4 grid")
        XCTAssertEqual(QuickEventPanel.columns(forCount: 15, isAccessibilitySize: false), 5)
        XCTAssertEqual(QuickEventPanel.columns(forCount: 9, isAccessibilitySize: false), 3)
        XCTAssertEqual(QuickEventPanel.columns(forCount: 0, isAccessibilitySize: false), 1)
    }

    func test_accessibilityTextSizesUseAtMostThreeColumns() {
        for count in 1...UserSettingsManager.maxQuickLogButtons {
            XCTAssertLessThanOrEqual(QuickEventPanel.columns(forCount: count, isAccessibilitySize: true), 3)
        }
    }
}

final class StatusCardCopyTests: XCTestCase {
    func test_openWindowNamesTargetAndClosingTimes() {
        let target = Date(timeIntervalSince1970: 1_800_000_000)
        let close = target.addingTimeInterval(75 * 60)
        let text = CompactStatusCard.openWindowDescription(target: target, closesAt: close)
        XCTAssertTrue(text.hasPrefix("Target "))
        XCTAssertTrue(text.contains(" · closes "))
        XCTAssertTrue(CompactStatusCard.openWindowDescription(target: nil, closesAt: close).hasPrefix("Window closes at "))
    }

    func test_closingCountdownIsSingleCalmValue() {
        XCTAssertEqual(HardStopCountdownView.countdownText(12 * 60 + 5), "12:05 left")
        XCTAssertEqual(HardStopCountdownView.countdownText(-3), "0:00 left")
        XCTAssertFalse(HardStopCountdownView.message(for: 60).contains("!"))
        XCTAssertFalse(HardStopCountdownView.message(for: 600).uppercased() == HardStopCountdownView.message(for: 600))
    }

    func test_whoopCardNamesMissingConnection() {
        XCTAssertTrue(DashboardTabView.whoopUnavailableDetail(isConnected: false).hasPrefix("WHOOP is not connected"))
        XCTAssertTrue(DashboardTabView.whoopUnavailableDetail(isConnected: true).hasPrefix("No WHOOP nights in this range"))
    }
}

@MainActor
final class Dose2ReviewRequestTests: XCTestCase {
    func test_requestIsTakenOnceAndExpires() {
        let router = URLRouter.shared
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        router.requestDose2Review(now: start)
        XCTAssertEqual(router.selectedTab, .tonight)
        XCTAssertTrue(router.takeDose2ReviewRequest(now: start.addingTimeInterval(1)))
        XCTAssertFalse(router.takeDose2ReviewRequest(now: start.addingTimeInterval(2)), "A redraw must not replay the request")
        router.requestDose2Review(now: start)
        XCTAssertFalse(router.takeDose2ReviewRequest(now: start.addingTimeInterval(11)), "Stale requests never open a review")
        XCTAssertNil(router.dose2ReviewRequest)
    }
}


@MainActor
final class RecordedVsPlannedAmountTests: XCTestCase {
    func testOptionalAmountRequiresWholeDigitsAndNeverShiftsDecimalPlaces() throws {
        for invalid in ["450,0", "4,50", ",4500", "4,500", "3,750", "1,000", "3.750",
                        "3 750", "4,5,0,0", "+4500", "-4500", ".4500", "4500mg", "2e3",
                        "2_500", "４５００", "4500\n1", "249", "20001", String(repeating: "9", count: 64)] {
            XCTAssertNil(DoseAmountEntry.parse(invalid), invalid)
        }
        for amount in [250, 450, 3750, 4500, 20000] {
            XCTAssertEqual(DoseAmountEntry.parse("  \(amount)\n"), amount)
        }
    }

    func testInvalidAmountDraftDoesNotBecomeZeroOrReplaceEitherDose() throws {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T22:00:00Z"))
        let second = first.addingTimeInterval(165 * 60)
        let morning = first.addingTimeInterval(8 * 3600)
        let repo = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
            clock: { morning }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        let id = try XCTUnwrap(repo.activeSessionId)
        let date = try XCTUnwrap(repo.activeSessionDate)
        let vm = MorningCheckInViewModel(sessionId: id, sessionDate: date, loadRememberedSettings: false)
        vm.configureDoseReconciliationState(using: repo)
        vm.dose2Reconciliation = .taken
        vm.reconcileDose2Time = second
        vm.reconcileDose2AmountMg = 4250
        XCTAssertTrue(vm.didConfirmDose2Amount)
        vm.dose2AmountEntry.text = "450,0"
        XCTAssertTrue(vm.dose2AmountEntry.hasInvalidText)
        XCTAssertNil(vm.reconcileDose2AmountMg)
        XCTAssertTrue(vm.didConfirmDose2Amount, "An edit must not silently close the field")
        XCTAssertEqual(vm.applyDoseReconciliation(using: repo)?.isCommitted, false)
        XCTAssertNil(repo.dose2Time)
        XCTAssertEqual(repo.fetchDoseEventsForActiveSession().map(\.eventType), ["dose1"])
        vm.dose2AmountEntry.text = "450"
        XCTAssertFalse(vm.dose2AmountEntry.hasInvalidText)
        XCTAssertEqual(vm.applyDoseReconciliation(using: repo)?.isCommitted, true)
        XCTAssertEqual(MorningCheckInViewModel.parseDoseAmount(from: repo.fetchDoseEventsForActiveSession(), eventType: "dose2"), 450)
    }

    func testInvalidOptionalAmountSurvivesDraftMoveUntilExplicitlyCleared() {
        var draft = DoseAmountEntry(amountMg: 3750)
        draft.text = "450,0"
        let moved = draft
        XCTAssertNil(moved.confirmedAmountMg)
        XCTAssertTrue(moved.hasInvalidText)
        draft.setEnabled(false)
        XCTAssertFalse(draft.hasInvalidText)
        XCTAssertEqual(draft.text, "")
        XCTAssertNil(draft.confirmedAmountMg)
        draft.setEnabled(true)
        XCTAssertFalse(draft.hasInvalidText)
        XCTAssertNil(draft.confirmedAmountMg)
    }

    private func makeClosedPriorNightRepo() throws -> (SessionRepository, String, String, Date, Date) {
        let iso = ISO8601DateFormatter()
        let first = try XCTUnwrap(iso.date(from: "2026-09-10T22:00:00Z"))
        let priorDate = "2026-09-10"
        let store = EventStorage.inMemory()
        let sessionId = UUID().uuidString
        store.startSession(sessionId: sessionId, sessionDate: priorDate, start: first.addingTimeInterval(-30 * 60))
        store.closeSession(sessionId: sessionId, sessionDate: priorDate, end: first.addingTimeInterval(8.5 * 3600), terminalState: "rollover")
        let repo = SessionRepository(storage: store, notificationScheduler: FakeNotificationScheduler(),
                                     clock: { first.addingTimeInterval(22 * 3600) }, timeZoneProvider: { .gmt })
        return (repo, sessionId, priorDate, first, first.addingTimeInterval(165 * 60))
    }

    func testActiveMalformedAmountBlocksBeforeEitherWriteAcrossPositionsEmptyTimeAndUnknownTime() async throws {
        try await withRestoredMorningPrefs {
            let cases: [(String, @MainActor (MorningCheckInViewModel, Date) -> Void, @MainActor (MorningCheckInViewModel, Date, Date) -> Void, [String], Int?, Int?)] = [
                ("dose2-empty-time-clear", { vm, first in
                    vm.dose1Reconciliation = .taken; vm.reconcileDose1Time = first
                    vm.dose2Reconciliation = .taken; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "450,0"
                }, { vm, _, _ in vm.dose2AmountEntry.text = "" }, ["dose1"], nil, nil),
                ("dose2-empty-time-fix", { vm, first in
                    vm.dose1Reconciliation = .taken; vm.reconcileDose1Time = first
                    vm.dose2Reconciliation = .taken; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "450,0"
                }, { vm, _, second in vm.dose2AmountEntry.text = "450"; vm.reconcileDose2Time = second }, ["dose1", "dose2"], nil, 450),
                ("dose1-empty-time-clear", { vm, _ in
                    vm.dose1Reconciliation = .taken; vm.dose1AmountEntry.setEnabled(true); vm.dose1AmountEntry.text = "450,0"
                }, { vm, _, _ in vm.dose1AmountEntry.text = "" }, [], nil, nil),
                ("dose1-empty-time-fix", { vm, _ in
                    vm.dose1Reconciliation = .taken; vm.dose1AmountEntry.setEnabled(true); vm.dose1AmountEntry.text = "450,0"
                }, { vm, first, _ in vm.dose1AmountEntry.text = "3750"; vm.reconcileDose1Time = first }, ["dose1"], 3750, nil),
                ("dose1-unknown-time", { vm, _ in
                    vm.dose1Reconciliation = .takenUnknownTime; vm.dose1AmountEntry.setEnabled(true); vm.dose1AmountEntry.text = "3,750"
                    vm.dose2Reconciliation = .takenUnknownTime; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "3250"
                }, { vm, _, _ in vm.dose1AmountEntry.text = "3750" }, ["dose1", "dose2"], 3750, 3250),
                ("dose2-unknown-time", { vm, first in
                    vm.dose1Reconciliation = .taken; vm.reconcileDose1Time = first
                    vm.dose2Reconciliation = .takenUnknownTime; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "450,0"
                }, { vm, _, _ in vm.dose2AmountEntry.text = "3250" }, ["dose1", "dose2"], nil, 3250),
                ("dose2-unknown-time-no-dose1", { vm, _ in
                    vm.dose2Reconciliation = .takenUnknownTime; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "450,0"
                }, { vm, _, _ in vm.dose2AmountEntry.text = "" }, [], nil, nil)
            ]

            for (label, configure, repair, expectedEvents, d1Mg, d2Mg) in cases {
                let (repo, sid, date, first, second) = try makeClosedPriorNightRepo()
                XCTAssertEqual(repo.mostRecentIncompleteSession(), date, label)
                let vm = MorningCheckInViewModel(sessionId: sid, sessionDate: date, loadRememberedSettings: false, repository: repo)
                configure(vm, first)
                let draft1 = (vm.dose1Reconciliation, vm.reconcileDose1Time, vm.dose1AmountEntry)
                let draft2 = (vm.dose2Reconciliation, vm.reconcileDose2Time, vm.dose2AmountEntry)

                let vmInvalidSubmitResult = await vm.submit(using: repo)
                XCTAssertFalse(vmInvalidSubmitResult, label)
                XCTAssertEqual(vm.submissionErrorMessage, DoseAmountEntry.correction, label)
                XCTAssertFalse(vm.hasCommittedDoseReconciliation, label)
                XCTAssertTrue(repo.fetchDoseEvents(forSessionDate: date).isEmpty, label)
                XCTAssertNil(repo.fetchMorningCheckIn(for: date), label)
                XCTAssertTrue(vm.dose1Reconciliation == draft1.0 && vm.reconcileDose1Time == draft1.1 && vm.dose1AmountEntry == draft1.2, label)
                XCTAssertTrue(vm.dose2Reconciliation == draft2.0 && vm.reconcileDose2Time == draft2.1 && vm.dose2AmountEntry == draft2.2, label)

                repair(vm, first, second)
                let vmSubmitResult = await vm.submit(using: repo)
                XCTAssertTrue(vmSubmitResult, label)
                let events = repo.fetchDoseEvents(forSessionDate: date)
                XCTAssertEqual(events.map(\.eventType), expectedEvents, label)
                XCTAssertEqual(MorningCheckInViewModel.parseDoseAmount(from: events, eventType: "dose1"), d1Mg, label)
                XCTAssertEqual(MorningCheckInViewModel.parseDoseAmount(from: events, eventType: "dose2"), d2Mg, label)
                XCTAssertNotNil(repo.fetchMorningCheckIn(for: date), label)
            }

            // Hidden invalid drafts (leaveAsIs or Dose 1 skipped) and valid empty/whitespace enabled fields stay allowed.
            let allowedCases: [(String, @MainActor (MorningCheckInViewModel, Date) -> Void, [String])] = [
                ("hidden-leave-as-is", { vm, _ in
                    vm.dose1Reconciliation = .taken; vm.dose1AmountEntry.setEnabled(true); vm.dose1AmountEntry.text = "450,0"
                    vm.dose2Reconciliation = .taken; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "450,0"
                    vm.dose1Reconciliation = .leaveAsIs; vm.dose2Reconciliation = .leaveAsIs
                    XCTAssertFalse(vm.isDose1AmountEditorActive || vm.isDose2AmountEditorActive)
                }, []),
                ("hidden-by-dose1-skip", { vm, _ in
                    vm.dose2Reconciliation = .taken; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "450,0"
                    vm.dose1Reconciliation = .skipped
                    XCTAssertFalse(vm.isDose2AmountEditorActive)
                }, ["dose1_skipped"]),
                ("valid-blank-enabled", { vm, first in
                    vm.dose1Reconciliation = .taken; vm.reconcileDose1Time = first; vm.dose1AmountEntry.setEnabled(true); vm.dose1AmountEntry.text = ""
                    vm.dose2Reconciliation = .taken; vm.dose2AmountEntry.setEnabled(true); vm.dose2AmountEntry.text = "   "
                }, ["dose1"])
            ]
            for (label, configure, expectedEvents) in allowedCases {
                let (repo, sid, date, first, _) = try makeClosedPriorNightRepo()
                let vm = MorningCheckInViewModel(sessionId: sid, sessionDate: date, loadRememberedSettings: false, repository: repo)
                configure(vm, first)
                let vmSubmitResult = await vm.submit(using: repo)
                XCTAssertTrue(vmSubmitResult, label)
                let events = repo.fetchDoseEvents(forSessionDate: date)
                XCTAssertEqual(events.map(\.eventType), expectedEvents, label)
                XCTAssertNil(MorningCheckInViewModel.parseDoseAmount(from: events, eventType: "dose1"), label)
            }
        }
    }

    func testTimeOnlyDoseWithSavedPlanNeverImpliesPlannedAmountThroughRestartCorrectionReportAndExport() async throws {
        let settings = UserSettingsManager.shared
        let previousSchedule = (settings.prepTimeMinutes, settings.wakeTimeMinutes)
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        defer {
            settings.prepTimeMinutes = previousSchedule.0
            settings.wakeTimeMinutes = previousSchedule.1
        }

        let path = FileManager.default.temporaryDirectory.appendingPathComponent("amount-truth-\(UUID()).sqlite").path
        let exportDir = FileManager.default.temporaryDirectory.appendingPathComponent("amount-export-\(UUID())")
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        defer {
            for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: path + suffix) }
            try? FileManager.default.removeItem(at: exportDir)
        }

        let iso = ISO8601DateFormatter()
        let dose1Time = try XCTUnwrap(iso.date(from: "2026-09-10T22:00:00Z"))
        let dose2Time = try XCTUnwrap(iso.date(from: "2026-09-11T00:45:00Z"))
        let morningTime = try XCTUnwrap(iso.date(from: "2026-09-11T07:30:00Z"))

        var now = dose1Time
        let storage = EventStorage(dbPath: path)
        let repo = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { now },
            timeZoneProvider: { TimeZone(secondsFromGMT: 0)! }
        )

        var planAnswers = DoseTap.PreSleepLogAnswers()
        planAnswers.plannedTotalNightlyMg = 9000
        planAnswers.plannedDose1Mg = 4500
        planAnswers.plannedDose2Mg = 4500
        planAnswers.plannedDoseSplitRatio = [0.5, 0.5]
        _ = try repo.savePreSleepLog(answers: planAnswers, completionState: "complete")

        // Record fictional time-only Dose 1 and Dose 2 (no amount_mg in metadata).
        XCTAssertTrue(repo.setDose1Time(dose1Time).isCommitted)
        now = dose2Time
        XCTAssertTrue(repo.setDose2Time(dose2Time).isCommitted)
        let sessionId = try XCTUnwrap(repo.activeSessionId)
        let sessionDate = try XCTUnwrap(repo.activeSessionDate)

        // Simulate app restart against the same SQLite file.
        let restarted = SessionRepository(
            storage: EventStorage(dbPath: path),
            notificationScheduler: FakeNotificationScheduler(),
            clock: { morningTime },
            timeZoneProvider: { TimeZone(secondsFromGMT: 0)! }
        )
        let events = restarted.fetchDoseEventsForActiveSession()
        XCTAssertEqual(events.count, 2)
        XCTAssertNil(CompactSessionSummary.recordedAmountText(for: .dose1, in: events), "Tonight summary must not display planned mg for a time-only Dose 1")
        XCTAssertNil(CompactSessionSummary.recordedAmountText(for: .dose2, in: events), "Tonight summary must not display planned mg for a time-only Dose 2")
        XCTAssertNil(MorningCheckInViewModel.parseDoseAmount(from: events, eventType: "dose1"))
        XCTAssertNil(MorningCheckInViewModel.parseDoseAmount(from: events, eventType: "dose2"))

        for rawAmount in ["1e100", "3750.5"] {
            let event = StoredDoseEvent(id: "ambiguous", eventType: "dose1", timestamp: dose1Time,
                sessionDate: sessionDate, metadata: "{\"amount_mg\":\(rawAmount)}")
            XCTAssertNil(MorningCheckInViewModel.parseDoseAmount(from: [event], eventType: "dose1"))
        }
        // Malformed / boolean / non-positive metadata must never decode as an actual mg amount.
        for badMeta in [#"{"amount_mg":true}"#, #"{"amount_mg":0}"#, #"{"amount_mg":-500}"#, "not-json"] {
            let badEvent = StoredDoseEvent(id: "bad", eventType: "dose1", timestamp: dose1Time, sessionDate: sessionDate, metadata: badMeta)
            XCTAssertNil(CompactSessionSummary.recordedAmountText(for: .dose1, in: [badEvent]))
            XCTAssertNil(MorningCheckInViewModel.parseDoseAmount(from: [badEvent], eventType: "dose1"))
        }

        // Morning reconciliation starts blank/unconfirmed without prefilling the plan or 4,500 mg default.
        let morningVM = MorningCheckInViewModel(sessionId: sessionId, sessionDate: sessionDate, loadRememberedSettings: false)
        morningVM.configureDoseReconciliationState(using: restarted)
        XCTAssertNil(morningVM.reconcileDose1AmountMg)
        XCTAssertNil(morningVM.reconcileDose2AmountMg)
        XCTAssertFalse(morningVM.didConfirmDose1Amount)
        XCTAssertFalse(morningVM.didConfirmDose2Amount)
        XCTAssertNil(DoseAmountEntry.parse(""))
        XCTAssertNil(DoseAmountEntry.parse("0"))
        XCTAssertNil(DoseAmountEntry.parse("249"))
        XCTAssertNil(DoseAmountEntry.parse("20001"))
        XCTAssertEqual(DoseAmountEntry.parse("3750"), 3750)

        // Toggling optional amount on without entering a number must never write amount_mg.
        let freshStorage = EventStorage.inMemory()
        let freshRepo = SessionRepository(
            storage: freshStorage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { morningTime },
            timeZoneProvider: { TimeZone(secondsFromGMT: 0)! }
        )
        _ = try freshRepo.savePreSleepLog(answers: planAnswers, completionState: "complete")
        XCTAssertTrue(freshRepo.setDose1Time(dose1Time).isCommitted)
        let freshID = try XCTUnwrap(freshRepo.activeSessionId)
        let freshDate = try XCTUnwrap(freshRepo.activeSessionDate)
        let blankToggleVM = MorningCheckInViewModel(sessionId: freshID, sessionDate: freshDate, loadRememberedSettings: false)
        blankToggleVM.configureDoseReconciliationState(using: freshRepo)
        blankToggleVM.dose2Reconciliation = .taken
        blankToggleVM.reconcileDose2Time = dose2Time
        blankToggleVM.didConfirmDose2Amount = true
        XCTAssertNil(blankToggleVM.reconcileDose2AmountMg)
        XCTAssertEqual(blankToggleVM.applyDoseReconciliation(using: freshRepo)?.isCommitted, true)
        XCTAssertNil(MorningCheckInViewModel.parseDoseAmount(from: freshRepo.fetchDoseEvents(forSessionDate: freshDate), eventType: "dose2"))

        // Physician report & Studio export emit no actual amount for time-only records despite the saved plan.
        let queries = DashboardProviderQueries(
            healthEnabled: { false }, whoopEnabled: { false }, whoopConnected: { false },
            prepareHealth: { .unavailable }, healthHistory: { _ in [] },
            whoopHistory: { _, _ in .init(summaries: [], sleepRecordCount: 0, recoveryRecordCount: 0, recoveryStatus: .completed) }
        )
        let analytics = DashboardAnalyticsModel(
            now: { morningTime }, sessionRepo: restarted, timeZone: { .gmt },
            providerAccess: DashboardProviderAccess(), providerQueries: queries
        )
        analytics.selectedRange = .all
        await analytics.performRefresh(days: 30, includeProviders: false)
        let period = try PhysicianReportPeriod.resolve(
            .custom(start: dose1Time.addingTimeInterval(-3600), endExclusive: morningTime),
            ledger: .init(), asOf: morningTime, timeZone: .gmt
        )
        let observations = try analytics.physicianReportObservations(for: period)
        let adminRows = observations.filter { $0.id.hasPrefix("administration:") }
        XCTAssertEqual(adminRows.count, 2)
        for row in adminRows {
            XCTAssertFalse(row.detail.contains("amount_mg"), "Time-only administration row must not invent amount_mg")
            XCTAssertFalse(row.detail.contains("4500"), "Time-only administration row must not substitute planned 4500 mg")
        }

        let exporter = StudioBundleExporter()
        try exporter.writeStudioExportBundleForTesting(using: restarted, to: exportDir, sessionDates: [sessionDate])
        let bundleData = try Data(contentsOf: exportDir.appendingPathComponent("insights_bundle.json"))
        let bundleJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: bundleData) as? [String: Any])
        let group = try XCTUnwrap((bundleJSON["dateGroups"] as? [[String: Any]])?.first)
        let context = try XCTUnwrap(group["context"] as? [String: Any])
        let dose2Outcome = try XCTUnwrap(context["dose2Outcome"] as? [String: Any])
        XCTAssertNil(dose2Outcome["takenAmountMg"], "Studio export must not emit planned mg as takenAmountMg")

        // Explicit correction confirming only Dose 2's amount (3,750 mg) leaves Dose 1 unknown.
        let snapshot = try restarted.historySnapshot(sessionDate: sessionDate)
        let editPlan = NightDoseEditPlan(
            dose1: .taken(at: dose1Time, approximate: false, amountMg: nil),
            dose2: .taken(at: dose2Time, approximate: false, amountMg: 3750),
            reason: "Confirm Dose 2 amount"
        )
        XCTAssertTrue(restarted.saveNightDoseEditPlan(editPlan, review: snapshot, surface: "tonight_editor", source: "tonight_user_review").isCommitted)

        let reopenedAfterEdit = SessionRepository(
            storage: EventStorage(dbPath: path),
            notificationScheduler: FakeNotificationScheduler(),
            clock: { morningTime },
            timeZoneProvider: { TimeZone(secondsFromGMT: 0)! }
        )
        let updatedEvents = reopenedAfterEdit.fetchDoseEventsForActiveSession()
        XCTAssertNil(CompactSessionSummary.recordedAmountText(for: .dose1, in: updatedEvents))
        XCTAssertEqual(CompactSessionSummary.recordedAmountText(for: .dose2, in: updatedEvents), "3,750 mg")
        XCTAssertEqual(MorningCheckInViewModel.parseDoseAmount(from: updatedEvents, eventType: "dose2"), 3750)

        let postEditExportDir = exportDir.appendingPathComponent("after-confirm")
        try FileManager.default.createDirectory(at: postEditExportDir, withIntermediateDirectories: true)
        try exporter.writeStudioExportBundleForTesting(using: reopenedAfterEdit, to: postEditExportDir, sessionDates: [sessionDate])
        let postEditData = try Data(contentsOf: postEditExportDir.appendingPathComponent("insights_bundle.json"))
        let postEditJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: postEditData) as? [String: Any])
        let postEditGroup = try XCTUnwrap((postEditJSON["dateGroups"] as? [[String: Any]])?.first)
        let correctedContext = try XCTUnwrap(postEditGroup["context"] as? [String: Any])
        let postEditOutcome = try XCTUnwrap(correctedContext["dose2Outcome"] as? [String: Any])
        XCTAssertEqual(postEditOutcome["takenAmountMg"] as? Int, 3750)
    }
}

@MainActor
final class NightDoseEditorPrecisionTests: XCTestCase {
    func testAmountOnlyChangesKeepTheOriginalSecondsAndMorningExceptionThroughRestartAndExport() throws {
        let iso = ISO8601DateFormatter()
        for (start, end, timing) in [
            ("2026-09-10T22:00:50Z", "2026-09-11T00:30:10Z", MedicationTiming.early),
            ("2026-09-10T22:00:10Z", "2026-09-11T02:00:50Z", MedicationTiming.late)
        ] {
            let first = try XCTUnwrap(iso.date(from: start))
            let second = try XCTUnwrap(iso.date(from: end))
            let morning = first.addingTimeInterval(7 * 3600)
            var now = first
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let path = root.appendingPathComponent("night.sqlite").path
            func open() -> SessionRepository {
                SessionRepository(storage: EventStorage(dbPath: path), notificationScheduler: FakeNotificationScheduler(),
                                  clock: { now }, timeZoneProvider: { .gmt })
            }
            let repo = open()
            XCTAssertTrue(repo.setDose1Time(first).isCommitted)
            now = second
            XCTAssertTrue(repo.setDose2Time(second, isEarly: timing == .early).isCommitted)
            now = morning
            let key = try XCTUnwrap(repo.activeSessionDate)
            let review = try repo.historySnapshot(sessionDate: key)
            let bounds = repo.treatmentNightEstimateBounds(for: key, now: morning)
            var draft = NightDoseEditorDraft(snapshot: review, bounds: bounds, targetSeconds: 165 * 60)
            draft.dose2AmountEntry = DoseAmountEntry(amountMg: 3750)
            let plan = draft.makePlan(reason: "Correct amount", outsideWindowConfirmed: true)
            XCTAssertEqual(plan.dose1.concreteTime, first)
            XCTAssertEqual(plan.dose2.concreteTime, second)
            XCTAssertEqual(plan.timing, timing)
            XCTAssertTrue(plan.needsOutsideWindowConfirmation)
            XCTAssertNil(plan.validationError(existing: review.events, bounds: bounds, now: morning))
            XCTAssertTrue(repo.saveNightDoseEditPlan(plan, review: review, surface: "tonight_editor",
                                                      source: "tonight_user_review").isCommitted)
            let reopened = open()
            let snapshot = try reopened.historySnapshot(sessionDate: key)
            let d1 = try XCTUnwrap(snapshot.events.first { $0.eventType == "dose1" })
            let d2 = try XCTUnwrap(snapshot.events.first { $0.eventType == "dose2" })
            XCTAssertEqual(d1.timestamp, first)
            XCTAssertEqual(d2.timestamp, second)
            let meta = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data((d2.metadata ?? "").utf8)) as? [String: Any])
            XCTAssertEqual(meta["amount_mg"] as? Int, 3750)
            XCTAssertEqual(meta["is_early"] as? Bool, timing == .early)
            XCTAssertEqual(meta["is_late"] as? Bool, timing == .late)
            let model = MorningCheckInViewModel(sessionId: snapshot.sessionId, sessionDate: key, loadRememberedSettings: false)
            model.configureDoseReconciliationState(using: reopened)
            XCTAssertTrue(model.showsDose2TakenReason)
            try StudioBundleExporter().writeStudioExportBundleForTesting(using: reopened, to: root, sessionDates: [key])
            let export = try String(contentsOf: root.appendingPathComponent("insights_bundle.json"), encoding: .utf8)
            XCTAssertTrue(export.contains(String(start.dropLast())))
            XCTAssertTrue(export.contains(String(end.dropLast())))

            var edited = NightDoseEditorDraft(snapshot: snapshot, bounds: bounds, targetSeconds: 165 * 60)
            edited.dose2Time = second.addingTimeInterval(60)
            let newPlan = edited.makePlan(reason: "Correct second clock", outsideWindowConfirmed: true)
            XCTAssertEqual(newPlan.dose1.concreteTime, first)
            XCTAssertEqual(newPlan.dose2.concreteTime, second.addingTimeInterval(60))
        }
    }
}

@MainActor
final class MorningOutcomeReasonTests: XCTestCase {
    private func timing(_ model: MorningCheckInViewModel) throws -> [String: Any] {
        let text = try XCTUnwrap(model.toStoredCheckIn().timingContextJson)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testBedtimeSkipReasonIsOptionalAndNeverAddsMedicationOrASecondKindOfNote() throws {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-10T22:00:00Z"))
        let now = first.addingTimeInterval(250 * 60)
        for answer in [Dose2SkippedReason?.none, .unsure, .alarmIssue] {
            let store = EventStorage.inMemory()
            let repo = SessionRepository(storage: store, notificationScheduler: FakeNotificationScheduler(),
                                         clock: { now }, timeZoneProvider: { .gmt })
            XCTAssertTrue(repo.setDose1Time(first).isCommitted)
            XCTAssertTrue(repo.skipDose2().isCommitted)
            let session = try XCTUnwrap(repo.activeSessionId)
            let date = try XCTUnwrap(repo.activeSessionDate)
            let before = try repo.historySnapshot(sessionDate: date)
            let vm = MorningCheckInViewModel(sessionId: session, sessionDate: date, loadRememberedSettings: false)
            vm.configureDoseReconciliationState(using: repo)
            XCTAssertTrue(vm.showsDose2SkippedReason)
            XCTAssertTrue(vm.prioritizesDoseReview)
            XCTAssertFalse(vm.showsDose2TakenReason)
            XCTAssertNil(vm.dose2SkippedReason)
            vm.nightType = .workNight
            vm.dose2SkippedReason = answer
            let note = answer == nil ? nil : "This note belongs to the skipped dose"
            vm.dose2ReasonNotes = note ?? ""
            XCTAssertNil(vm.applyDoseReconciliation(using: repo))
            XCTAssertTrue(repo.saveMorningCheckIn(vm.toStoredCheckIn(), sessionDateOverride: date))
            let record = try XCTUnwrap(repo.fetchMorningCheckIn(for: date))
            XCTAssertEqual(record.resolvedTimingContext?.dose2SkippedReason, answer?.rawValue)
            XCTAssertEqual(record.resolvedTimingContext?.dose2ReasonNotes, note)
            let submission = try XCTUnwrap(store.fetchCheckInSubmissions(checkInType: .morning).first)
            let responses = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(submission.responsesJson.utf8)) as? [String: Any])
            XCTAssertEqual(responses["dose2.skip_reason"] as? String, answer?.rawValue)
            XCTAssertNil(responses["dose2.taken_reason"])
            XCTAssertEqual(responses["dose2.reason_notes"] as? String, note)
            let reloaded = MorningCheckInViewModel(sessionId: session, sessionDate: date, existing: record)
            reloaded.configureDoseReconciliationState(using: repo)
            XCTAssertEqual(reloaded.dose2SkippedReason, answer)
            XCTAssertEqual(reloaded.dose2ReasonNotes, note ?? "")
            reloaded.historyReview = { _ in }
            XCTAssertEqual(try timing(reloaded)["dose2SkippedReason"] as? String, answer?.rawValue)
            XCTAssertEqual(try timing(reloaded)["dose2ReasonNotes"] as? String, note)
            XCTAssertEqual(try repo.historySnapshot(sessionDate: date).events.map(\.id), before.events.map(\.id))
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try StudioBundleExporter().writeStudioExportBundleForTesting(using: repo, to: dir, sessionDates: [date])
            let data = try Data(contentsOf: dir.appendingPathComponent("insights_bundle.json"))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let group = try XCTUnwrap((json["dateGroups"] as? [[String: Any]])?.first)
            let context = try XCTUnwrap(group["context"] as? [String: Any])
            let outcome = try XCTUnwrap(context["dose2Outcome"] as? [String: Any])
            XCTAssertEqual(outcome["morningSkipReason"] as? String, answer?.rawValue)
            XCTAssertEqual(outcome["skipReasonNotes"] as? String, note)
            XCTAssertNil(outcome["takenReasonNotes"])
            XCTAssertNil(outcome["morningTakenReasonNotes"])
        }
    }

    func testHiddenAnswersDoNotLeakAcrossChangesOfOutcome() throws {
        let vm = MorningCheckInViewModel(sessionId: "synthetic", sessionDate: "2026-09-10", loadRememberedSettings: false)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        vm.loggedDose1Time = first
        vm.nightType = .workNight
        vm.dose2Reconciliation = .skipped
        vm.dose2SkippedReason = .alarmIssue
        vm.dose2ReasonNotes = "Skip only"
        vm.dose2Reconciliation = .leaveAsIs
        XCTAssertNil(try timing(vm)["dose2SkippedReason"] as? String)
        XCTAssertNil(try timing(vm)["dose2ReasonNotes"] as? String)
        vm.dose2Reconciliation = .taken
        vm.reconcileDose2Time = first.addingTimeInterval(245 * 60)
        XCTAssertTrue(vm.dose2ReasonNotes.isEmpty)
        vm.dose2TakenReason = .unsure
        vm.dose2ReasonNotes = "Timing only"
        XCTAssertNil(try timing(vm)["dose2SkippedReason"] as? String)
        XCTAssertEqual(try timing(vm)["dose2ReasonNotes"] as? String, "Timing only")
        vm.reconcileDose2Time = first.addingTimeInterval(165 * 60)
        XCTAssertNil(try timing(vm)["dose2SkippedReason"] as? String)
        XCTAssertNil(try timing(vm)["dose2TakenReason"] as? String)
        XCTAssertNil(try timing(vm)["dose2ReasonNotes"] as? String)
        vm.dose2Reconciliation = .skipped
        XCTAssertEqual(vm.dose2ReasonNotes, "Skip only")
    }

    private enum SeedDose2Outcome { case early, late, skipped, unrecorded }

    private func seedNight(outcome: SeedDose2Outcome, checkInId: String, timingContextJson: String)
        throws -> (store: EventStorage, repo: SessionRepository, sid: String, date: String, record: DoseTap.StoredMorningCheckIn, events: [String]) {
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-10T22:00:00Z"))
        let morning = first.addingTimeInterval(9 * 3600)
        var now = first
        let store = EventStorage.inMemory()
        let repo = SessionRepository(storage: store, notificationScheduler: FakeNotificationScheduler(), clock: { now }, timeZoneProvider: { .gmt })
        XCTAssertTrue(repo.setDose1Time(first).isCommitted)
        switch outcome {
        case .early: now = first.addingTimeInterval(140 * 60); XCTAssertTrue(repo.setDose2Time(now, isEarly: true).isCommitted)
        case .late: now = first.addingTimeInterval(250 * 60); XCTAssertTrue(repo.setDose2Time(now).isCommitted)
        case .skipped: now = first.addingTimeInterval(250 * 60); XCTAssertTrue(repo.skipDose2().isCommitted)
        case .unrecorded: break
        }
        now = morning
        let sid = try XCTUnwrap(repo.activeSessionId), date = try XCTUnwrap(repo.activeSessionDate)
        let events = try repo.historySnapshot(sessionDate: date).events.map(\.id)
        let stored = SQLiteStoredMorningCheckIn(
            id: checkInId, sessionId: sid, timestamp: morning, sessionDate: date, sleepQuality: 3.0,
            feelRested: DoseTap.RestedLevel.moderate.rawValue, grogginess: DoseTap.GrogginessLevel.mild.rawValue,
            sleepInertiaDuration: DoseTap.SleepInertiaDuration.fiveToFifteen.rawValue, dreamRecall: DoseTap.DreamRecallType.none.rawValue,
            hasPhysicalSymptoms: false, physicalSymptomsJson: nil, hasRespiratorySymptoms: false, respiratorySymptomsJson: nil,
            mentalClarity: 5, mood: DoseTap.MoodLevel.neutral.rawValue, anxietyLevel: DoseTap.AnxietyLevel.none.rawValue, readinessForDay: 3,
            hadSleepParalysis: false, hadHallucinations: false, hadAutomaticBehavior: false,
            fellOutOfBed: false, hadConfusionOnWaking: false, timingContextJson: timingContextJson
        )
        XCTAssertTrue(repo.saveMorningCheckIn(stored, sessionDateOverride: date))
        return (store, repo, sid, date, try XCTUnwrap(repo.fetchMorningCheckIn(for: date)), events)
    }

    private func studioDose2Outcome(using repo: SessionRepository, date: String) throws -> [String: Any]? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("studio-c4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try StudioBundleExporter().writeStudioExportBundleForTesting(using: repo, to: dir, sessionDates: [date])
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("insights_bundle.json"))) as? [String: Any])
        let context = try XCTUnwrap(((json["dateGroups"] as? [[String: Any]])?.first)?["context"] as? [String: Any])
        return context["dose2Outcome"] as? [String: Any]
    }

    private func submissionResponses(store: EventStorage, date: String, id: String) throws -> [String: Any] {
        let submissions = store.fetchCheckInSubmissions(sessionDate: date, checkInType: .morning)
        XCTAssertEqual(submissions.count, 1)
        XCTAssertEqual(submissions[0].sourceRecordId, id)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(submissions[0].responsesJson.utf8)) as? [String: Any])
    }

    func testLegacyUntaggedEarlyAndLateTimingNotesSurviveUnrelatedEditsAndRespectClearAndProvenance() async throws {
        try await withRestoredMorningPrefs {
            let note = "Travel delayed my log"
            let legacyJSON = #"{"dose2SkippedReason":"unsure","dose2ReasonNotes":"Travel delayed my log"}"#

            for outcome in [SeedDose2Outcome.early, .late] {
                let id = "legacy-\(outcome)"
                let seed = try seedNight(outcome: outcome, checkInId: id, timingContextJson: legacyJSON)
                let studioBefore = try XCTUnwrap(try studioDose2Outcome(using: seed.repo, date: seed.date))
                XCTAssertEqual(studioBefore["morningTakenReasonNotes"] as? String, note)
                XCTAssertEqual(studioBefore["takenReasonNotes"] as? String, note)
                XCTAssertNil(studioBefore["morningSkipReason"]); XCTAssertNil(studioBefore["skipReasonNotes"])

                let vm = MorningCheckInViewModel(sessionId: seed.sid, sessionDate: seed.date, existing: seed.record, repository: seed.repo)
                XCTAssertTrue(!vm.isHistory && vm.showsDose2TakenReason && !vm.showsDose2SkippedReason)
                XCTAssertNil(vm.dose2TakenReason); XCTAssertNil(vm.dose2SkippedReason)
                XCTAssertEqual(vm.dose2ReasonNotes, note)
                vm.sleepQuality = 4.5
                let vmSubmitResult = await vm.submit(using: seed.repo)
                XCTAssertTrue(vmSubmitResult)

                let after = try XCTUnwrap(seed.repo.fetchMorningCheckIn(for: seed.date))
                XCTAssertEqual(after.id, id); XCTAssertEqual(after.sleepQuality, 4.5)
                XCTAssertEqual(after.resolvedTimingContext?.dose2ReasonNotes, note)
                XCTAssertEqual(after.resolvedTimingContext?.dose2ReasonOutcome, "taken")
                XCTAssertNil(after.resolvedTimingContext?.dose2TakenReason); XCTAssertNil(after.resolvedTimingContext?.dose2SkippedReason)
                let rawAfter = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(after.timingContextJson).utf8)) as? [String: Any])
                XCTAssertNil(rawAfter["explicitlyAnsweredFields"])
                XCTAssertEqual(try seed.repo.historySnapshot(sessionDate: seed.date).events.map(\.id), seed.events)
                let resp = try submissionResponses(store: seed.store, date: seed.date, id: id)
                XCTAssertEqual(resp["dose2.reason_notes"] as? String, note)
                XCTAssertNil(resp["dose2.taken_reason"]); XCTAssertNil(resp["dose2.skip_reason"])
                let studioAfter = try XCTUnwrap(try studioDose2Outcome(using: seed.repo, date: seed.date))
                XCTAssertEqual(studioAfter["morningTakenReasonNotes"] as? String, note)
                XCTAssertEqual(studioAfter["takenReasonNotes"] as? String, note)
                XCTAssertNil(studioAfter["morningSkipReason"]); XCTAssertNil(studioAfter["skipReasonNotes"])

                // Explicit user clear removes the note from stored check-in, submission, and Studio.
                let clearVM = MorningCheckInViewModel(sessionId: seed.sid, sessionDate: seed.date, existing: after, repository: seed.repo)
                clearVM.dose2ReasonNotes = "   "
                let clearVMSubmitResult = await clearVM.submit(using: seed.repo)
                XCTAssertTrue(clearVMSubmitResult)
                let cleared = try XCTUnwrap(seed.repo.fetchMorningCheckIn(for: seed.date))
                XCTAssertEqual(cleared.id, id); XCTAssertNil(cleared.resolvedTimingContext?.dose2ReasonNotes)
                XCTAssertNil(try submissionResponses(store: seed.store, date: seed.date, id: id)["dose2.reason_notes"])
                let studioCleared = try XCTUnwrap(try studioDose2Outcome(using: seed.repo, date: seed.date))
                XCTAssertNil(studioCleared["morningTakenReasonNotes"]); XCTAssertNil(studioCleared["takenReasonNotes"])
            }

            // Current explicit-field provenance survives alongside post-init repo bind; later dose-editor skip must not steal the taken note.
            let provSeed = try seedNight(
                outcome: .late, checkInId: "prov-id",
                timingContextJson: #"{"dose2SkippedReason":"unsure","dose2ReasonNotes":"Travel delayed my log","explicitlyAnsweredFields":["sleep.quality"]}"#
            )
            let provVM = MorningCheckInViewModel(sessionId: provSeed.sid, sessionDate: provSeed.date, existing: provSeed.record)
            provVM.configureDoseReconciliationState(using: provSeed.repo)
            XCTAssertEqual(provVM.dose2ReasonNotes, note)
            provVM.mood = .good
            let provVMSubmitResult = await provVM.submit(using: provSeed.repo)
            XCTAssertTrue(provVMSubmitResult)
            let provAfter = try XCTUnwrap(provSeed.repo.fetchMorningCheckIn(for: provSeed.date))
            let rawProv = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(provAfter.timingContextJson).utf8)) as? [String: Any])
            XCTAssertEqual(rawProv["explicitlyAnsweredFields"] as? [String], ["overall.mood", "sleep.quality"])
            XCTAssertEqual(provAfter.resolvedTimingContext?.dose2ReasonNotes, note)

            let edSeed = try seedNight(outcome: .late, checkInId: "editor-switch-id", timingContextJson: legacyJSON)
            let edVM = MorningCheckInViewModel(sessionId: edSeed.sid, sessionDate: edSeed.date, existing: edSeed.record, repository: edSeed.repo)
            let review = try edSeed.repo.historySnapshot(sessionDate: edSeed.date)
            let firstTime = try XCTUnwrap(review.events.first { $0.eventType == "dose1" }?.timestamp)
            let plan = NightDoseEditPlan(dose1: .taken(at: firstTime, approximate: false, amountMg: nil), dose2: .skipped, reason: "Changed to skip")
            XCTAssertTrue(edSeed.repo.saveNightDoseEditPlan(plan, review: review, surface: "morning_check_in", source: "morning_reconciliation").isCommitted)
            edVM.reloadAfterDoseEditorSave(result: .success(message: "Updated"), using: edSeed.repo)
            XCTAssertEqual(edVM.doseOrderFeedback?.kind, .success)
            XCTAssertTrue(edVM.showsDose2SkippedReason); XCTAssertEqual(edVM.dose2ReasonNotes, "")
        }
    }

    func testOutcomeSeparationExplicitTagsAmbiguousNotesHistoryRouteAndFailedReadRetry() async throws {
        try await withRestoredMorningPrefs {
            let matrix: [(String, SeedDose2Outcome, String, String, String?, String?, String?, String?)] = [
                ("true-legacy-skip", .skipped, #"{"dose2SkippedReason":"unsure","dose2ReasonNotes":"Slept through alarm"}"#,
                 "Slept through alarm", "Slept through alarm", "skipped", nil, "Slept through alarm"),
                ("tagged-skip-now-taken", .late, #"{"dose2SkippedReason":"alarm_issue","dose2ReasonNotes":"Skipped explanation","dose2ReasonOutcome":"skipped"}"#,
                 "", nil, nil, nil, nil),
                ("tagged-taken-now-skip", .skipped, #"{"dose2TakenReason":"ate_too_late","dose2ReasonNotes":"Taken explanation","dose2ReasonOutcome":"taken"}"#,
                 "", nil, nil, nil, nil),
                ("legacy-specific-skip-now-taken", .late, #"{"dose2SkippedReason":"alarm_issue","dose2ReasonNotes":"Alarm never rang"}"#,
                 "", nil, nil, nil, nil),
                ("legacy-taken-default-unsure-now-skip", .skipped, #"{"dose2TakenReason":"ate_too_late","dose2SkippedReason":"unsure","dose2ReasonNotes":"Late dinner"}"#,
                 "", nil, nil, nil, nil),
                ("ambiguous-conflicting", .late, #"{"dose2TakenReason":"ate_too_late","dose2SkippedReason":"alarm_issue","dose2ReasonNotes":"Conflicting note"}"#,
                 "", "Conflicting note", "ambiguous", nil, nil),
                ("ambiguous-unrecorded-dose2", .unrecorded, #"{"dose2SkippedReason":"unsure","dose2ReasonNotes":"Unverified night note"}"#,
                 "", "Unverified night note", "ambiguous", nil, nil)
            ]

            for (id, outcome, json, draftText, savedNotes, savedOutcome, studioTaken, studioSkip) in matrix {
                let seed = try seedNight(outcome: outcome, checkInId: id, timingContextJson: json)
                let vm = MorningCheckInViewModel(sessionId: seed.sid, sessionDate: seed.date, existing: seed.record, repository: seed.repo)
                XCTAssertEqual(vm.dose2ReasonNotes, draftText, id)
                if id == "legacy-taken-default-unsure-now-skip" { XCTAssertNil(vm.dose2SkippedReason, id) }
                if id == "ambiguous-unrecorded-dose2" { vm.dose2Reconciliation = .skipped }
                vm.sleepQuality = 4.25
                let didSaveReview = await vm.submit(using: seed.repo)
                XCTAssertTrue(didSaveReview, id)
                let after = try XCTUnwrap(seed.repo.fetchMorningCheckIn(for: seed.date), id)
                XCTAssertEqual(after.id, id)
                XCTAssertEqual(after.resolvedTimingContext?.dose2ReasonNotes, savedNotes, id)
                XCTAssertEqual(after.resolvedTimingContext?.dose2ReasonOutcome, savedOutcome, id)
                let studio = try studioDose2Outcome(using: seed.repo, date: seed.date)
                XCTAssertEqual(studio?["morningTakenReasonNotes"] as? String, studioTaken, id)
                XCTAssertEqual(studio?["morningSkipReasonNotes"] as? String, studioSkip, id)
            }

            // History route preserves legacy timing context verbatim without mutating doses.
            let hSeed = try seedNight(outcome: .late, checkInId: "history-legacy-id", timingContextJson: #"{"dose2SkippedReason":"unsure","dose2ReasonNotes":"Travel delayed my log"}"#)
            var reviewed: SQLiteStoredMorningCheckIn?
            let hVM = MorningCheckInViewModel(sessionId: hSeed.sid, sessionDate: hSeed.date, existing: hSeed.record, repository: hSeed.repo)
            hVM.historyReview = { reviewed = $0 }; hVM.sleepQuality = 4.5
            let hVMSubmitResult = await hVM.submit(using: hSeed.repo)
            XCTAssertTrue(hVMSubmitResult)
            let draftTiming = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(reviewed?.timingContextJson).utf8)) as? [String: Any])
            XCTAssertEqual(draftTiming["dose2SkippedReason"] as? String, "unsure")
            XCTAssertEqual(draftTiming["dose2ReasonNotes"] as? String, "Travel delayed my log")
            XCTAssertNil(draftTiming["dose2ReasonOutcome"])
            XCTAssertEqual(try hSeed.repo.historySnapshot(sessionDate: hSeed.date).events.map(\.id), hSeed.events)

            // Failed first read preserves original note and independent edits, then resolves after retry.
            let rSeed = try seedNight(outcome: .late, checkInId: "legacy-retry-id", timingContextJson: #"{"dose2SkippedReason":"unsure","dose2ReasonNotes":"Travel delayed my log"}"#)
            let db = try XCTUnwrap(rSeed.store.db)
            XCTAssertEqual(sqlite3_set_authorizer(db, { _, action, table, column, _, _ in
                action == SQLITE_READ && table.map { String(cString: $0) } == "dose_events" && column.map { String(cString: $0) } == "metadata" ? SQLITE_DENY : SQLITE_OK
            }, nil), SQLITE_OK)
            defer { sqlite3_set_authorizer(db, nil, nil) }

            let rVM = MorningCheckInViewModel(sessionId: rSeed.sid, sessionDate: rSeed.date, existing: rSeed.record, repository: rSeed.repo)
            XCTAssertTrue(rVM.doseReviewUnavailable)
            rVM.sleepQuality = 4.5; rVM.notes = "Kept across retry"
            XCTAssertEqual(try timing(rVM)["dose2ReasonNotes"] as? String, "Travel delayed my log")
            let rVMInvalidSubmitResult = await rVM.submit(using: rSeed.repo)
            XCTAssertFalse(rVMInvalidSubmitResult)

            XCTAssertEqual(sqlite3_set_authorizer(db, nil, nil), SQLITE_OK)
            rVM.retryDoseReview(using: rSeed.repo)
            XCTAssertFalse(rVM.doseReviewUnavailable); XCTAssertTrue(rVM.showsDose2TakenReason)
            XCTAssertEqual(rVM.dose2ReasonNotes, "Travel delayed my log")
            XCTAssertEqual(rVM.sleepQuality, 4.5); XCTAssertEqual(rVM.notes, "Kept across retry")
            let rVMSubmitResult = await rVM.submit(using: rSeed.repo)
            XCTAssertTrue(rVMSubmitResult)
            let retried = try XCTUnwrap(rSeed.repo.fetchMorningCheckIn(for: rSeed.date))
            XCTAssertEqual(retried.id, "legacy-retry-id")
            XCTAssertEqual(retried.resolvedTimingContext?.dose2ReasonNotes, "Travel delayed my log")
            XCTAssertEqual(retried.resolvedTimingContext?.dose2ReasonOutcome, "taken")
            XCTAssertNil(retried.resolvedTimingContext?.dose2SkippedReason)
            XCTAssertEqual(try submissionResponses(store: rSeed.store, date: rSeed.date, id: "legacy-retry-id")["dose2.reason_notes"] as? String, "Travel delayed my log")
            XCTAssertEqual(try studioDose2Outcome(using: rSeed.repo, date: rSeed.date)?["morningTakenReasonNotes"] as? String, "Travel delayed my log")
            XCTAssertEqual(try rSeed.repo.historySnapshot(sessionDate: rSeed.date).events.map(\.id), rSeed.events)
        }
    }
}

@MainActor
private func withRestoredMorningPrefs(_ body: @MainActor () async throws -> Void) async throws {
    let keys = ["morningCheckIn.rememberSettings", "morningCheckIn.savedSettings"]
    let prior = keys.map { UserDefaults.standard.object(forKey: $0) }
    defer {
        for (key, value) in zip(keys, prior) {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }
    try await body()
}
