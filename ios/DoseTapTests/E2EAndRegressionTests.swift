//
//  E2EAndRegressionTests.swift
//  DoseTapTests
//
//  End-to-end integration tests and alarm/setup/snooze regression tests.
//  Extracted from DoseTapTests.swift for maintainability.
//

import XCTest
@testable import DoseTap
import DoseCore
import SQLite3
@preconcurrency import UserNotifications

@MainActor
private final class InMemoryAlarmNotificationCenter: AlarmNotificationCenterClient {
    // This fake never delivers requests; expose that known empty store explicitly.
    func deliveredIdentifiers() async -> [String]? { [] }
    private var requestsByIdentifier: [String: UNNotificationRequest] = [:]
    var pendingIDs: Set<String> { Set(requestsByIdentifier.keys) }
    var requestPermission: () -> Bool = { true }
    var status: UNAuthorizationStatus = .authorized

    func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {}
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {}
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { requestPermission() }
    func authorizationStatus() async -> UNAuthorizationStatus { status }

    func add(_ request: UNNotificationRequest) async throws {
        requestsByIdentifier[request.identifier] = request
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        Array(requestsByIdentifier.values)
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        for identifier in identifiers {
            requestsByIdentifier.removeValue(forKey: identifier)
        }
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {}
}

@MainActor
final class DoseNotificationSettingsTests: XCTestCase {
    private final class DeniedSystemAlarm: SystemDoseAlarmScheduling {
        var authorizationDescription: String { "Denied" }
        func requestAuthorization() async throws { throw SystemDoseAlarmError.permission }
        func schedule(at date: Date) async throws { XCTFail("Alarm permission denied") }
        func deadline(includingAlerting: Bool) throws -> Date? { nil }
        func cancel() throws {}
    }

    private let settings = UserSettingsManager.shared
    private var notifications: InMemoryAlarmNotificationCenter!
    private let domain = "DoseNotificationSettingsTests.\(UUID())"
    private var previousEnabled = false
    private var previousSchedule: (prep: Int, wake: Int, cutoff: Int)!
    private var alarms: AlarmService!
    private var repository: SessionRepository!
    private var now: Date!

    override func setUp() async throws {
        previousEnabled = settings.notificationsEnabled
        // Keep the fixed UTC night independent of a schedule left by UI tests.
        previousSchedule = (settings.prepTimeMinutes, settings.wakeTimeMinutes, settings.missedCheckInCutoffHours)
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        settings.missedCheckInCutoffHours = 4
        settings.notificationsEnabled = true
        notifications = InMemoryAlarmNotificationCenter()
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2099-08-04T03:00:00Z"))
        now = instant
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        repository = SessionRepository(storage: .inMemory(), notificationScheduler: FakeNotificationScheduler(),
                                       clock: { instant }, timeZoneProvider: { utc })
        alarms = try makeAlarms()
    }

    private func makeAlarms(system: (any SystemDoseAlarmScheduling)? = nil) throws -> AlarmService {
        let instant = try XCTUnwrap(now)
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        return AlarmService(notificationClient: notifications, defaults: try XCTUnwrap(UserDefaults(suiteName: domain)),
            nowProvider: { instant }, timeZoneProvider: { utc }, configurationProvider: {
                AlarmConfiguration(notificationsEnabled: UserSettingsManager.shared.notificationsEnabled,
                    windowOpenAlert: true, fifteenMinWarning: true, fiveMinWarning: true, soundEnabled: false,
                    criticalAlertsEnabled: false, snoozeDurationMinutes: 10, maxSnoozes: 3)
            }, systemWakeAlarm: system)
    }

    override func tearDown() async throws {
        settings.notificationsEnabled = previousEnabled
        settings.prepTimeMinutes = previousSchedule.prep
        settings.wakeTimeMinutes = previousSchedule.wake
        settings.missedCheckInCutoffHours = previousSchedule.cutoff
        UserDefaults.standard.removePersistentDomain(forName: domain)
    }

    private func recordFirstDose(elapsed: Int = 151, withAlarm: Bool = true) {
        let choice = withAlarm ? #"{"dose2_reminder_enabled":true,"reminder_interval_minutes":180}"#
                               : #"{"dose2_reminder_enabled":false}"#
        XCTAssertTrue(repository.setDose1Time(now.addingTimeInterval(Double(-elapsed * 60)), metadata: choice,
                                              reviewedAlarmChoice: true).isCommitted)
    }

    private func enable(_ status: UNAuthorizationStatus) async -> String? {
        settings.notificationsEnabled = true
        return await SettingsView.enableDoseNotifications(status: status, settings: settings,
                                                          alarms: alarms, repository: repository)
    }

    func testReenableRestoresOnlyFutureRequestsAtTheReviewedDeadline() async throws {
        recordFirstDose()
        await alarms.reconcileSession(repository, reason: .test)
        let target = try XCTUnwrap(alarms.targetWakeTime)
        XCTAssertEqual(target, now.addingTimeInterval(29 * 60))
        for status in [UNAuthorizationStatus.authorized, .provisional, .ephemeral, .notDetermined] {
            settings.notificationsEnabled = false
            let disabled = await alarms.disableDoseNotifications()
            XCTAssertEqual(disabled, .cancelled)
            XCTAssertTrue(notifications.pendingIDs.isEmpty)
            var requested = false
            notifications.requestPermission = {
                requested = true
                return true
            }
            let message = await enable(status)
            XCTAssertNil(message)
            XCTAssertEqual(requested, status == .notDetermined)
            XCTAssertEqual(alarms.targetWakeTime, target)
            XCTAssertTrue(alarms.alarmScheduled && alarms.reminderScheduled)
            XCTAssertEqual(notifications.pendingIDs, Set(AlarmService.wakeNotificationIdentifiers +
                [AlarmService.NotificationID.windowWarning15, AlarmService.NotificationID.windowWarning5]))
        }
    }

    func testDenialAndSwitchingOffDuringThePromptDoNotReconcile() async {
        recordFirstDose()
        notifications.requestPermission = {
            XCTFail("Already denied")
            return true
        }
        let denied = await enable(.denied)
        XCTAssertNotNil(denied)
        XCTAssertFalse(settings.notificationsEnabled)
        notifications.requestPermission = { false }
        let declined = await enable(.notDetermined)
        XCTAssertNotNil(declined)
        XCTAssertFalse(settings.notificationsEnabled)
        notifications.requestPermission = { [settings] in
            settings.notificationsEnabled = false
            return true
        }
        let superseded = await enable(.notDetermined)
        XCTAssertNil(superseded)
        XCTAssertFalse(settings.notificationsEnabled)
        XCTAssertNil(alarms.targetWakeTime)
        XCTAssertTrue(notifications.pendingIDs.isEmpty)
    }

    func testPermissionRevokedDuringReconciliationResetsTheSwitch() async {
        recordFirstDose()
        notifications.status = .denied
        let message = await enable(.authorized)
        XCTAssertNotNil(message)
        XCTAssertFalse(settings.notificationsEnabled)
        XCTAssertTrue(notifications.pendingIDs.isEmpty)
    }

    func testDeniedSystemAlarmDoesNotDisableAuthorizedWindowNotifications() async throws {
        alarms = try makeAlarms(system: DeniedSystemAlarm())
        recordFirstDose()
        let message = await enable(.authorized)
        XCTAssertNil(message)
        XCTAssertTrue(settings.notificationsEnabled)
        XCTAssertFalse(alarms.alarmScheduled)
        XCTAssertNotNil(alarms.lastSchedulingError)
        XCTAssertEqual(notifications.pendingIDs,
                       [AlarmService.NotificationID.windowWarning15, AlarmService.NotificationID.windowWarning5])
    }

    func testReenableHonorsNoAlarm() async throws {
        recordFirstDose(withAlarm: false)
        let message = await enable(.authorized)
        XCTAssertNil(message)
        XCTAssertTrue(alarms.dose2RemindersDisabled(sessionId: try XCTUnwrap(repository.activeSessionId)))
        XCTAssertTrue(notifications.pendingIDs.isEmpty)
    }

    func testReenableDoesNotRestartAnExpiredNight() async {
        recordFirstDose(elapsed: 241)
        let message = await enable(.authorized)
        XCTAssertNil(message)
        XCTAssertTrue(notifications.pendingIDs.isEmpty)
        XCTAssertNil(repository.dose2Time)
        XCTAssertFalse(repository.dose2Skipped)
    }

    func testReenableDoesNotRestartACompletedNight() async {
        recordFirstDose()
        XCTAssertTrue(repository.setDose2Time(now).isCommitted)
        let message = await enable(.authorized)
        XCTAssertNil(message)
        XCTAssertTrue(notifications.pendingIDs.isEmpty)
    }
}

// MARK: - E2E Integration Tests

/// End-to-end integration tests for session lifecycle.
///
/// Uses a deterministic clock (23:00 UTC) to avoid flaky failures when CI runs
/// near the 18:00 session rollover boundary.
@MainActor
final class E2EIntegrationTests: XCTestCase {
    
    private var storage: EventStorage!
    private var repo: SessionRepository!
    private var fakeScheduler: FakeNotificationScheduler!
    private var previousPrepTimeMinutes: Int!
    /// Fixed reference time: 23:00 UTC - 5 hours past rollover, so offsets up to -300 min stay in-session.
    private var fixedNow: Date!
    
    override func setUp() async throws {
        previousPrepTimeMinutes = UserSettingsManager.shared.prepTimeMinutes
        UserSettingsManager.shared.prepTimeMinutes = 18 * 60
        fixedNow = ISO8601DateFormatter().date(from: "2026-01-15T23:00:00Z")!
        let now = fixedNow!
        storage = EventStorage.shared
        fakeScheduler = FakeNotificationScheduler()
        repo = SessionRepository(
            storage: storage,
            notificationScheduler: fakeScheduler,
            clock: { now },
            timeZoneProvider: { TimeZone(identifier: "UTC")! }
        )
        storage.clearAllData()
        repo.reload()
    }
    
    override func tearDown() async throws {
        storage.clearAllData()
        UserSettingsManager.shared.prepTimeMinutes = previousPrepTimeMinutes
    }
    
    func test_e2e_completeDoseCycle() async throws {
        XCTAssertNil(repo.activeSessionDate)
        XCTAssertEqual(repo.currentContext.phase, .noDose1)
        
        let dose1Time = fixedNow.addingTimeInterval(-10 * 60)
        repo.setDose1Time(dose1Time)
        
        XCTAssertNotNil(repo.activeSessionDate, "Session should be created")
        XCTAssertNotNil(repo.dose1Time, "Dose 1 should be recorded")
        XCTAssertEqual(repo.currentContext.phase, .beforeWindow, "Should be beforeWindow waiting for window")
        
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        XCTAssertEqual(repo.currentContext.phase, .active, "Should be in active window")
        
        repo.setDose2Time(fixedNow)
        
        XCTAssertNotNil(repo.dose2Time, "Dose 2 should be recorded")
        XCTAssertEqual(repo.currentContext.phase, .completed, "Should be completed")
        
        repo.reload()
        XCTAssertNotNil(repo.dose1Time, "Dose 1 should persist")
        XCTAssertNotNil(repo.dose2Time, "Dose 2 should persist")
        XCTAssertEqual(repo.currentContext.phase, .completed, "Completion should persist")
    }
    
    func test_e2e_doseCycleWithSnooze() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        XCTAssertEqual(repo.currentContext.phase, .active)
        
        if case .snoozeEnabled = repo.currentContext.snooze {
        } else {
            XCTFail("Snooze should be enabled")
        }
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        XCTAssertEqual(repo.snoozeCount, 1)
        
        XCTAssertTrue(repo.incrementSnoozeIfActive())
        XCTAssertEqual(repo.snoozeCount, 2)
        
        repo.setDose2Time(fixedNow)
        XCTAssertEqual(repo.currentContext.phase, .completed)
        
        repo.reload()
        XCTAssertEqual(repo.snoozeCount, 2, "Snooze count should persist")
    }
    
    func test_e2e_doseCycleWithSkip() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-155 * 60))
        XCTAssertEqual(repo.currentContext.phase, .active)
        
        if case .skipEnabled = repo.currentContext.skip {
        } else {
            XCTFail("Skip should be enabled")
        }
        repo.skipDose2()
        
        XCTAssertTrue(repo.dose2Skipped, "Dose 2 should be marked skipped")
        XCTAssertEqual(repo.currentContext.phase, .completed)
        
        repo.reload()
        XCTAssertTrue(repo.dose2Skipped, "Skip should persist")
    }
    
    func test_e2e_sessionDeletion() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-180 * 60))
        repo.incrementSnooze()
        repo.setDose2Time(fixedNow.addingTimeInterval(-15 * 60))
        
        storage.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "bathroom",
            timestamp: fixedNow.addingTimeInterval(-60 * 60),
            colorHex: nil
        )
        
        let sessionDate = repo.currentSessionDateString()
        
        XCTAssertNotNil(repo.dose1Time)
        XCTAssertNotNil(repo.dose2Time)
        XCTAssertEqual(repo.snoozeCount, 1)
        
        fakeScheduler.reset()
        repo.deleteSession(sessionDate: sessionDate)
        
        XCTAssertNil(repo.dose1Time, "Dose 1 should be nil")
        XCTAssertNil(repo.dose2Time, "Dose 2 should be nil")
        XCTAssertEqual(repo.snoozeCount, 0, "Snooze should reset")
        XCTAssertEqual(repo.currentContext.phase, .noDose1, "Should return to noDose1")
        
        XCTAssertFalse(fakeScheduler.cancelledIdentifiers.isEmpty, "Should cancel notifications")
        
        XCTAssertEqual(storage.fetchRowCount(table: "sleep_events", sessionDate: sessionDate), 0)
        XCTAssertEqual(storage.fetchRowCount(table: "dose_events", sessionDate: sessionDate), 0)
    }
    
    func test_e2e_eventLogging() async throws {
        repo.setDose1Time(fixedNow.addingTimeInterval(-160 * 60))
        let sessionDate = repo.currentSessionDateString()
        
        let events = ["bathroom", "lights_out", "bathroom", "wake_final"]
        for event in events {
            storage.insertSleepEvent(
                id: UUID().uuidString,
                eventType: event,
                timestamp: fixedNow,
                colorHex: nil
            )
        }
        
        let savedEvents = storage.fetchSleepEvents(forSession: sessionDate)
        XCTAssertEqual(savedEvents.count, events.count, "All events should be saved")
        
        let savedTypes = savedEvents.map { $0.eventType }
        XCTAssertTrue(savedTypes.contains("bathroom"), "Should have bathroom events")
        XCTAssertTrue(savedTypes.contains("lights_out"), "Should have lights_out event")
        XCTAssertTrue(savedTypes.contains("wake_final"), "Should have wake_final event")
    }
    
    func test_e2e_rapidStateChanges() async throws {
        for i in 0..<5 {
            repo.setDose1Time(fixedNow.addingTimeInterval(Double(-160 * 60 - i)))
            XCTAssertNotNil(repo.dose1Time)
            repo.clearTonight()
            XCTAssertNil(repo.dose1Time)
        }
        
        repo.reload()
        XCTAssertNil(repo.dose1Time)
        XCTAssertNil(repo.activeSessionDate)
    }
    
    func test_e2e_databaseIntegrity() async throws {
        for day in 0..<3 {
            let offset = TimeInterval(day * 24 * 60 * 60)
            let dose1 = fixedNow.addingTimeInterval(-offset - 180 * 60)
            repo.setDose1Time(dose1)
            repo.setDose2Time(dose1.addingTimeInterval(165 * 60))
            
            storage.insertSleepEvent(
                id: UUID().uuidString,
                eventType: "bathroom",
                timestamp: dose1.addingTimeInterval(60 * 60),
                colorHex: nil
            )
        }
        
        let allSessions = storage.getAllSessionDates()
        XCTAssertGreaterThan(allSessions.count, 0, "Should have session data")
        
        storage.clearAllData()
        repo.reload()
        XCTAssertNil(repo.dose1Time)
        XCTAssertTrue(storage.getAllSessionDates().isEmpty || 
                      storage.fetchSleepEvents(forSession: storage.currentSessionDate()).isEmpty)
    }
}

// MARK: - Alarm / Setup / Snooze Regression Tests

@MainActor
final class AlarmAndSetupRegressionTests: XCTestCase {
    private var previousNotificationsEnabled = true
    private var previousMaxSnoozes = 3
    private var previousSnoozeDuration = 10
    private var previousPrepTimeMinutes = 18 * 60

    private var alarm: AlarmService!
    private var alarmDefaultsDomain: String!
    private let repo = SessionRepository.shared
    private let router = URLRouter.shared
    private var core: DoseTapCore!
    private var coordinator: DoseActionCoordinator!
    private var undoState: UndoStateManager!

    override func setUp() async throws {
        let settings = UserSettingsManager.shared
        previousNotificationsEnabled = settings.notificationsEnabled
        previousMaxSnoozes = settings.maxSnoozes
        previousSnoozeDuration = settings.snoozeDurationMinutes
        previousPrepTimeMinutes = settings.prepTimeMinutes

        settings.notificationsEnabled = true
        settings.maxSnoozes = 3
        settings.snoozeDurationMinutes = 10
        settings.prepTimeMinutes = Self.prepTimeOutsideActiveDoseWindow()

        alarmDefaultsDomain = "AlarmAndSetupRegressionTests.\(UUID().uuidString)"
        let alarmDefaults = UserDefaults(suiteName: alarmDefaultsDomain)!
        alarmDefaults.removePersistentDomain(forName: alarmDefaultsDomain)
        alarm = AlarmService(
            notificationClient: InMemoryAlarmNotificationCenter(),
            defaults: alarmDefaults,
            nowProvider: { Date() },
            timeZoneProvider: { .current },
            configurationProvider: { AlarmConfiguration.current }
        )

        repo.clearTonight()
        alarm.clearDose2AlarmState()
        alarm.cancelAllAlarms()

        core = DoseTapCore()
        core.setSessionRepository(repo)
        undoState = UndoStateManager()
        coordinator = DoseActionCoordinator(
            core: core,
            alarmService: alarm,
            eventLogger: EventLogger.shared,
            undoState: undoState,
            sessionRepo: repo
        )
        AppContainer.setupUndoCallbacks(for: coordinator)
        router.configure(core: core, eventLogger: EventLogger.shared, coordinator: coordinator)
        router.applicationStateProvider = { .active }
        router.protectedDataProvider = { true }
        FlicButtonService.shared.resetToDefaults()
        FlicButtonService.shared.configure(coordinator: coordinator, undoState: undoState)
        let activeCoordinator = coordinator!
        alarm.configureNotificationSnoozeHandler { [activeCoordinator] in
            if case .success = await activeCoordinator.snooze() {
                return true
            }
            return false
        }
        await router.waitForPendingActions()
        router.lastAction = nil
        router.feedbackMessage = ""
    }

    override func tearDown() async throws {
        let settings = UserSettingsManager.shared
        settings.notificationsEnabled = previousNotificationsEnabled
        settings.maxSnoozes = previousMaxSnoozes
        settings.snoozeDurationMinutes = previousSnoozeDuration
        settings.prepTimeMinutes = previousPrepTimeMinutes

        await router.waitForPendingActions()
        router.resetTestOverrides()
        FlicButtonService.shared.resetCommandHandlersForTests()
        alarm.resetNotificationSnoozeHandlerForTests()
        alarm.clearDose2AlarmState()
        alarm.cancelAllAlarms()
        repo.clearTonight()
        if let alarmDefaultsDomain {
            UserDefaults.standard.removePersistentDomain(forName: alarmDefaultsDomain)
        }
        alarm = nil
        alarmDefaultsDomain = nil
    }

    private static func prepTimeOutsideActiveDoseWindow(now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let currentMinute = calendar.component(.hour, from: now) * 60
            + calendar.component(.minute, from: now)
        // Leave several hours on either side of the simulated Dose 2 window.
        return (currentMinute + 6 * 60) % (24 * 60)
    }

    func test_dueAlarm_doesNotRing_afterSessionCompleted() async {
        let now = Date()
        repo.setDose1Time(now)
        repo.setDose2Time(now.addingTimeInterval(1))

        alarm.targetWakeTime = now.addingTimeInterval(-60)
        alarm.alarmScheduled = true
        alarm.checkForDueAlarm(now: now)

        XCTAssertFalse(alarm.isAlarmRinging, "Completed sessions must never re-trigger alarm ringing.")
        XCTAssertNil(alarm.targetWakeTime, "Completed sessions should clear stale wake target.")
        XCTAssertFalse(alarm.alarmScheduled, "Completed sessions should clear scheduled wake-alarm state.")
    }

    func test_setupWarnings_doNotBlockProceed() throws {
        let service = SetupWizardService()
        service.currentStep = 1
        let calendar = Calendar.current
        service.userConfig.sleepSchedule.usualBedtime = try XCTUnwrap(calendar.date(from: DateComponents(hour: 19)))
        service.userConfig.sleepSchedule.usualWakeTime = try XCTUnwrap(calendar.date(from: DateComponents(hour: 9)))
        service.validateCurrentStep()
        XCTAssertTrue(service.validationErrors.isEmpty)
        XCTAssertEqual(service.validationWarnings, ["Sleep duration seems unusually long (>12 hours)"])
        XCTAssertTrue(service.canProceed)
        service.nextStep()
        XCTAssertEqual(service.currentStep, 2)
    }

    func test_setupSeparatesWindowOpeningFromSelectableReminderTarget() {
        let service = SetupWizardService()
        service.currentStep = 3
        service.userConfig.doseWindow.defaultTargetMinutes = service.userConfig.doseWindow.minMinutes
        service.validateCurrentStep()
        XCTAssertFalse(service.validationErrors.isEmpty)
        XCTAssertFalse(service.canProceed)
        service.nextStep()
        XCTAssertEqual(service.currentStep, 3)
        service.userConfig.doseWindow.defaultTargetMinutes = 165
        service.validateCurrentStep()
        XCTAssertTrue(service.canProceed)
        service.nextStep()
        XCTAssertEqual(service.currentStep, 4)
    }

    func test_setupMedicationStepAllowsDeferringSupply() async throws {
        let service = SetupWizardService()
        service.currentStep = 2
        XCTAssertTrue(service.userConfig.medicationProfile.medicationName.isEmpty)
        let encoded = try JSONEncoder().encode(service.userConfig.medicationProfile)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: encoded), ["medicationName": ""])
        let legacy = Data(#"{"medicationName":"XYWAV","doseMgDose1":3125,"doseMgDose2":2250,"dosesPerBottle":32,"bottleMgTotal":90000}"#.utf8)
        let saved = try JSONDecoder().decode(WizardMedicationConfig.self, from: legacy)
        XCTAssertEqual(saved.medicationName, "XYWAV")
        XCTAssertEqual([saved.doseMgDose1, saved.doseMgDose2, saved.dosesPerBottle, saved.bottleMgTotal], [3125, 2250, 32, 90000])

        XCTAssertTrue(service.validationErrors.isEmpty)
        XCTAssertTrue(service.validationWarnings.isEmpty)
        XCTAssertTrue(service.canProceed)
        service.nextStep()
        XCTAssertEqual(service.currentStep, 3)
    }

    func test_setupErrors_stillBlockProceed() async {
        let service = SetupWizardService()
        service.currentStep = 3
        service.userConfig.doseWindow.maxSnoozes = 0
        service.validateCurrentStep()

        XCTAssertEqual(service.validationErrors, ["Max snoozes must be between 1 and 3"])
        XCTAssertFalse(service.canProceed, "Wizard must block continuation on blocking errors.")
        service.nextStep()
        XCTAssertEqual(service.currentStep, 3)
    }

    func testQuickLogOmitsWholeNightTotalsAndRoundedStrengthsButPreservesHistory() {
        XCTAssertFalse(QuickLogMedications.available.isEmpty)
        XCTAssertTrue(QuickLogMedications.contains("adderall_ir"))
        for id in ["xywav", "xyrem", "lumryz", "wakix"] {
            XCTAssertFalse(QuickLogMedications.contains(id))
            XCTAssertNotNil(DoseCore.MedicationConfig.type(for: id))
        }
        XCTAssertFalse(QuickLogMedications.available.contains { $0.category == .sodiumOxybate })
    }

    func test_setupValidation_refreshesImmediately_whenUserEditsStepFields() async {
        let service = SetupWizardService()
        service.currentStep = 4
        service.validateCurrentStep()

        XCTAssertFalse(service.canProceed, "Notifications step should block until risk is acknowledged or permissions are granted.")

        service.userConfig.notifications.acknowledgedNotificationRisk = true

        XCTAssertTrue(service.validationErrors.isEmpty, "Editing the step should refresh validation without requiring manual revalidation.")
        XCTAssertTrue(service.canProceed, "Continue should re-enable immediately after resolving blocking setup errors.")
    }

    func test_morningCheckIn_useLast_appliesMostRecentWakeSurveyPayload() async {
        let viewModel = MorningCheckInViewModelV2()
        let now = Date()

        let older = DoseTap.StoredSleepEvent(
            id: UUID().uuidString,
            eventType: "wake_survey",
            timestamp: now.addingTimeInterval(-3600),
            sessionDate: "2026-01-08",
            notes: #"{"feeling":"Rough","sleep_quality":2,"sleepiness_now":4,"pain_level":6,"pain_woke_user":true,"awakenings":"3-4","long_awake":"1h+","notes":"older"}"#
        )

        let newest = DoseTap.StoredSleepEvent(
            id: UUID().uuidString,
            eventType: "wake_survey",
            timestamp: now.addingTimeInterval(-60),
            sessionDate: "2026-01-09",
            notes: #"{"feeling":"Great","sleep_quality":4.25,"sleepiness_now":1,"pain_level":1,"pain_woke_user":false,"awakenings":"1-2","long_awake":"<15m","notes":"latest"}"#
        )

        let applied = viewModel.applyLastWakeSurvey(
            from: [older, newest],
            excludingSessionDate: "2026-01-10"
        )

        XCTAssertTrue(applied, "Use Last should apply when a valid historical wake_survey exists.")
        XCTAssertEqual(viewModel.feelingNow, .great)
        XCTAssertEqual(viewModel.sleepQuality, 4.25, accuracy: 0.001)
        XCTAssertEqual(viewModel.sleepinessNow, 1)
        XCTAssertEqual(viewModel.wakePainLevel, 1)
        XCTAssertFalse(viewModel.painWokeUser)
        XCTAssertEqual(viewModel.awakeningsCount, .oneTwo)
        XCTAssertEqual(viewModel.longAwakePeriod, .lessThan15)
        XCTAssertEqual(viewModel.notes, "latest")
    }

    func test_napSummary_pairsStartsAndEnds_andTracksInProgressNap() async {
        let now = Date()

        repo.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "nap_start",
            timestamp: now.addingTimeInterval(-3600),
            colorHex: nil
        )
        repo.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "nap_end",
            timestamp: now.addingTimeInterval(-3300),
            colorHex: nil
        )
        repo.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "nap_start",
            timestamp: now.addingTimeInterval(-900),
            colorHex: nil
        )

        let summary = repo.napSummary(for: repo.currentSessionDateString())
        XCTAssertEqual(summary.count, 2, "One completed nap plus one in-progress nap should both count.")
        XCTAssertEqual(summary.totalMinutes, 5, "Only completed nap pairs should contribute to duration.")
    }

    func test_napSummary_countsUnmatchedNapEnd_asLoggedNap() async {
        repo.insertSleepEvent(
            id: UUID().uuidString,
            eventType: "nap_end",
            timestamp: Date().addingTimeInterval(-600),
            colorHex: nil
        )

        let summary = repo.napSummary(for: repo.currentSessionDateString())
        XCTAssertEqual(summary.count, 1)
        XCTAssertEqual(summary.totalMinutes, 0)
    }

    func test_snoozeDeepLink_doesNotIncrement_whenRescheduleFails() async {
        let now = Date()
        repo.setDose1Time(now.addingTimeInterval(-160 * 60))
        XCTAssertEqual(repo.snoozeCount, 0)

        alarm.clearDose2AlarmState()

        let handled = router.handle(URL(string: "dosetap://snooze")!)
        XCTAssertTrue(handled, "Snooze deep link should be recognized while in active window.")

        await Task.yield()
        try? await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(repo.snoozeCount, 0, "Failed alarm reschedule must not consume snooze count.")
    }

    func test_flicSnooze_reschedulesAlarm_andPersistsSnoozeCount() async {
        let now = Date()
        let originalTarget = now.addingTimeInterval(5 * 60)
        repo.setDose1Time(now.addingTimeInterval(-160 * 60))
        guard case .scheduled = await alarm.scheduleDose2Alarm(
            at: originalTarget,
            dose1Time: repo.dose1Time!
        ) else {
            return XCTFail("Test precondition requires a verified wake schedule")
        }

        let result = await FlicButtonService.shared.handleGesture(.doublePress)

        XCTAssertTrue(result.success, result.message ?? "Flic snooze should succeed when an alarm is scheduled.")
        XCTAssertEqual(repo.snoozeCount, 1, "Successful Flic snooze should update session state.")
        XCTAssertEqual(alarm.snoozeCount, 1, "Successful Flic snooze should update alarm state.")
        XCTAssertNotNil(alarm.targetWakeTime, "Successful Flic snooze should keep an active wake target.")
        XCTAssertEqual(
            alarm.targetWakeTime!.timeIntervalSinceReferenceDate,
            originalTarget.addingTimeInterval(10 * 60).timeIntervalSinceReferenceDate,
            accuracy: 1.0,
            "Flic snooze should move the target wake time by the configured snooze interval."
        )
    }

    func test_notificationSnooze_usesConfiguredDoseCommandPath() async {
        let now = Date()
        let originalTarget = now.addingTimeInterval(5 * 60)
        repo.setDose1Time(now.addingTimeInterval(-160 * 60))
        guard case .scheduled = await alarm.scheduleDose2Alarm(
            at: originalTarget,
            dose1Time: repo.dose1Time!
        ) else {
            return XCTFail("Test precondition requires a verified wake schedule")
        }
        alarm.isAlarmRinging = true

        let didSnooze = await alarm.handleNotificationSnoozeAction()

        XCTAssertTrue(didSnooze, "Notification snooze should use the configured dose command path.")
        XCTAssertEqual(repo.snoozeCount, 1, "Notification snooze should increment session state exactly once.")
        XCTAssertEqual(alarm.snoozeCount, 1, "Notification snooze should increment alarm state exactly once.")
        XCTAssertFalse(alarm.isAlarmRinging, "Successful notification snooze should stop the ringing surface.")
        XCTAssertEqual(
            alarm.targetWakeTime!.timeIntervalSinceReferenceDate,
            originalTarget.addingTimeInterval(10 * 60).timeIntervalSinceReferenceDate,
            accuracy: 1.0
        )
    }

    func test_notificationSnooze_failsClosed_withoutCommandHandler() async {
        let now = Date()
        repo.setDose1Time(now.addingTimeInterval(-160 * 60))
        alarm.targetWakeTime = now.addingTimeInterval(5 * 60)
        alarm.alarmScheduled = true
        alarm.snoozeCount = 0
        alarm.resetNotificationSnoozeHandlerForTests()

        let didSnooze = await alarm.handleNotificationSnoozeAction()

        XCTAssertFalse(didSnooze, "Notification snooze must not fall back to direct repository writes.")
        XCTAssertEqual(repo.snoozeCount, 0)
        XCTAssertEqual(alarm.snoozeCount, 0)
    }

    func test_flicTakeDose_requiresReviewBeforeCoordinatorUndoPath() async throws {
        let result = await FlicButtonService.shared.handleGesture(.singlePress)

        XCTAssertFalse(result.success, "Flic must direct Dose 1 to explicit in-app review.")
        XCTAssertTrue(try XCTUnwrap(result.message).contains("review Dose 1"))
        XCTAssertNil(repo.dose1Time)
        let beforeConfirmation = await FlicButtonService.shared.handleGesture(.longHold)
        XCTAssertFalse(beforeConfirmation.success, "Opening review must not register medication undo.")
        let review = try XCTUnwrap(coordinator.prepareDose1Review())
        _ = await coordinator.confirmDose1(review, targetMinutes: 165)
        XCTAssertNotNil(repo.dose1Time)

        try? await Task.sleep(nanoseconds: 50_000_000)
        let undo = await FlicButtonService.shared.handleGesture(.longHold)
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertTrue(undo.success, "Flic long hold should execute the registered undo.")
        XCTAssertNil(repo.dose1Time, "Undo should clear the Dose 1 state.")
    }

    func test_flicTakeDose_blocksProspectiveAction_whenWindowClosed() async {
        repo.setDose1Time(Date().addingTimeInterval(-250 * 60))
        XCTAssertEqual(repo.currentContext.phase, .closed, "Precondition: Dose 2 window should be closed.")

        let result = await FlicButtonService.shared.handleGesture(.singlePress)

        XCTAssertFalse(result.success, "Flic must not turn a closed window into a prospective dose action.")
        XCTAssertEqual(result.message, "The Dose 2 window has ended. Record a dose that already occurred, or mark it missed.")
        XCTAssertNil(repo.dose2Time, "A closed-window Flic action must leave Dose 2 unresolved.")
    }

    func test_flicTakeDose_routesAfterSkipCorrectionToApp() async {
        repo.setDose1Time(Date().addingTimeInterval(-160 * 60))
        repo.skipDose2()
        XCTAssertNotNil(repo.dose1Time, "Precondition: Dose 1 should still be present after skip.")
        XCTAssertTrue(repo.dose2Skipped, "Precondition: Dose 2 should be skipped.")

        let result = await FlicButtonService.shared.handleGesture(.singlePress)

        XCTAssertFalse(result.success, "Flic must not convert a skipped record into a prospective dose action.")
        XCTAssertEqual(result.message, "Dose 2 is marked missed. Use Correct Dose 2 Record to add an occurrence that already happened.")
        XCTAssertNil(repo.dose2Time, "After-skip correction should not write from the hardware button.")
        XCTAssertTrue(repo.dose2Skipped, "Skip state should remain until an actual occurrence is confirmed in-app.")
    }

    func test_retrospectiveOccurrence_correctsSkipAndPreservesActualTime() async {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler())
        let coordinator = DoseActionCoordinator(core: core, alarmService: alarm, eventLogger: EventLogger.shared,
                                               undoState: undoState, sessionRepo: repo)
        let dose1Time = Date().addingTimeInterval(-160 * 60)
        let actualDose2Time = Date().addingTimeInterval(-30)
        repo.setDose1Time(dose1Time)
        repo.skipDose2()
        guard let sessionId = repo.activeSessionId,
              let sessionDate = repo.activeSessionDate else {
            return XCTFail("Precondition: an active session must exist after Dose 1.")
        }
        storage.updateTerminalState(
            sessionDate: sessionDate,
            sessionId: sessionId,
            state: "incomplete_slept_through"
        )
        XCTAssertNotNil(repo.dose1Time, "Precondition: Dose 1 should still be present after skip.")
        XCTAssertTrue(repo.dose2Skipped, "Precondition: Dose 2 should be skipped.")

        let result = await coordinator.recordDose2Occurrence(
            at: actualDose2Time,
            warningConfirmed: true,
            surface: .tonightButton
        )

        guard case .success = result else {
            XCTFail("A confirmed retrospective occurrence should correct the skip. Received \(result)")
            return
        }
        XCTAssertEqual(repo.dose2Time, actualDose2Time, "Correction should preserve the actual occurrence time.")
        XCTAssertFalse(repo.dose2Skipped, "Confirmed after-skip correction should clear the skip marker.")
        XCTAssertNil(
            storage.loadCurrentSessionState().terminalState,
            "Correcting a legacy auto-inferred skip must clear its stale terminal marker."
        )
    }

    func test_flicLongHold_failsWhenUndoUnavailable() async {
        let undo = await FlicButtonService.shared.handleGesture(.longHold)

        XCTAssertFalse(undo.success, "Flic long hold must not report success when no undo action exists.")
        XCTAssertEqual(undo.message, "Nothing to undo")
    }

    func test_flicSnooze_doesNotIncrement_whenRescheduleFails() async {
        let now = Date()
        repo.setDose1Time(now.addingTimeInterval(-160 * 60))
        alarm.clearDose2AlarmState()
        alarm.snoozeCount = 0

        let result = await FlicButtonService.shared.handleGesture(.doublePress)

        XCTAssertFalse(result.success, "Flic snooze should fail when no alarm is scheduled.")
        XCTAssertEqual(repo.snoozeCount, 0, "Failed Flic snooze must not consume session snooze count.")
        XCTAssertEqual(alarm.snoozeCount, 0, "Failed Flic snooze must not consume alarm snooze count.")
    }
}

// MARK: - Wave 1 P0 Safety & Data-Integrity Regression Tests (DOSETAP-105, 91, 124, 125)

@MainActor
final class Wave1P0RegressionTests: XCTestCase {

    // MARK: DOSETAP-105 — Siri CheckDoseStatusIntent expired/skipped/unknown-time parity

    func test_siriDoseStatus_reportsClosedAfter240Minutes_neverOpen() {
        let base = Date(timeIntervalSince1970: 1_766_900_000)
        let expired241 = base.addingTimeInterval(241 * 60)
        let expired300 = base.addingTimeInterval(300 * 60)

        let snap = DoseStatusIntentSnapshot(
            dose1Time: base,
            dose2Time: nil,
            dose2Skipped: false,
            snoozeCount: 0,
            wakeFinalTime: nil,
            checkInCompleted: false,
            dose1NonExact: false,
            dose2NonExact: false
        )

        let msg241 = DoseStatusIntentFormatter.dialog(for: snap, now: expired241)
        XCTAssertTrue(msg241.localizedCaseInsensitiveContains("closed"), "At 241m Siri must report closed, got: \(msg241)")
        XCTAssertFalse(msg241.localizedCaseInsensitiveContains("open with"), "At 241m Siri must never say window is open, got: \(msg241)")

        let msg300 = DoseStatusIntentFormatter.dialog(for: snap, now: expired300)
        XCTAssertTrue(msg300.localizedCaseInsensitiveContains("closed"), "At 300m Siri must report closed, got: \(msg300)")
        XCTAssertTrue(msg300.contains("300"), "At 300m Siri should reflect elapsed minutes, got: \(msg300)")
    }

    func test_siriDoseStatus_respectsSkippedAndUnknownTimeStates() {
        let base = Date(timeIntervalSince1970: 1_766_900_000)

        let skippedSnap = DoseStatusIntentSnapshot(
            dose1Time: base,
            dose2Time: nil,
            dose2Skipped: true,
            snoozeCount: 0,
            wakeFinalTime: nil,
            checkInCompleted: false,
            dose1NonExact: false,
            dose2NonExact: false
        )
        let skippedMsg = DoseStatusIntentFormatter.dialog(for: skippedSnap, now: base.addingTimeInterval(180 * 60))
        XCTAssertTrue(skippedMsg.localizedCaseInsensitiveContains("skipped"), "Skipped Dose 2 must never report open window: \(skippedMsg)")

        let unknownBothSnap = DoseStatusIntentSnapshot(
            dose1Time: base,
            dose2Time: base.addingTimeInterval(165 * 60),
            dose2Skipped: false,
            snoozeCount: 0,
            wakeFinalTime: base.addingTimeInterval(420 * 60),
            checkInCompleted: true,
            dose1NonExact: false,
            dose2NonExact: true
        )
        let unknownMsg = DoseStatusIntentFormatter.dialog(for: unknownBothSnap, now: base.addingTimeInterval(480 * 60))
        XCTAssertFalse(unknownMsg.contains("165"), "Unknown-time Dose 2 must not announce a synthetic 165m interval: \(unknownMsg)")
        XCTAssertTrue(unknownMsg.localizedCaseInsensitiveContains("unconfirmed"), "Unknown-time Dose 2 should disclose unconfirmed time: \(unknownMsg)")
    }

    // MARK: DOSETAP-91 — SetupWizard target & maxSnoozes match live command policy

    func test_setupWizard_rejectsOffGridTargetsAndExcessSnoozes_acceptsAllValidOptions() {
        let service = SetupWizardService()
        service.currentStep = 3 // Dose Timing step

        // Off-grid slider value (170m) must fail validation
        service.userConfig.doseWindow.defaultTargetMinutes = 170
        service.userConfig.doseWindow.maxSnoozes = 3
        service.validateCurrentStep()
        XCTAssertFalse(service.canProceed, "Off-grid target 170m must be rejected during setup.")

        // Excess maxSnoozes (5) must fail validation
        service.userConfig.doseWindow.defaultTargetMinutes = 165
        service.userConfig.doseWindow.maxSnoozes = 5
        service.validateCurrentStep()
        XCTAssertFalse(service.canProceed, "maxSnoozes=5 must be rejected during setup.")

        // Every canonical target option with maxSnoozes in 1...3 must pass
        for target in UserSettingsManager.shared.validTargetOptions {
            for maxSnooze in 1...3 {
                service.userConfig.doseWindow.defaultTargetMinutes = target
                service.userConfig.doseWindow.maxSnoozes = maxSnooze
                service.validateCurrentStep()
                XCTAssertTrue(service.canProceed, "Valid target \(target)m with maxSnoozes \(maxSnooze) must pass setup validation.")
            }
        }
    }

    // MARK: DOSETAP-124 — Unknown medication times excluded from exact intervals & supply timestamps

    func test_supplyNightDoseRecords_omitsOccurredAtForUnknownTime_whileKeepingTakenFlag() throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p0-124-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: dbPath) }

        let storage = EventStorage(dbPath: dbPath)
        let sessionId = UUID().uuidString
        let sessionDate = "2026-12-20"
        let d1 = Date(timeIntervalSince1970: 1_766_270_000)
        let d2Synthetic = d1.addingTimeInterval(165 * 60)

        storage.insertDoseEvent(
            eventType: "dose1",
            timestamp: d1,
            sessionDate: sessionDate,
            sessionId: sessionId,
            metadata: "{\"amount_mg\":4500}"
        )
        storage.insertDoseEvent(
            eventType: "dose2",
            timestamp: d2Synthetic,
            sessionDate: sessionDate,
            sessionId: sessionId,
            metadata: "{\"amount_mg\":4500,\"time_precision\":\"unknown\"}"
        )

        let records = try storage.supplyNightDoseRecords()
        let night = try XCTUnwrap(records.first { $0.sessionDay == sessionDate })
        XCTAssertTrue(night.dose1Taken)
        XCTAssertNotNil(night.dose1OccurredAt, "Exact Dose 1 should retain its occurrence timestamp.")
        XCTAssertTrue(night.dose2Taken, "Unknown-time Dose 2 must still count as taken for supply.")
        XCTAssertNil(night.dose2OccurredAt, "Unknown-time Dose 2 must NOT leak synthetic ordering timestamp into supplyOccurredAt.")
    }

    // MARK: DOSETAP-125 — Lossless legacy SQLite dedupe, checkin_submissions migration, and clearAllSleepEvents check

    func test_legacyDeduplication_preservesDistinctSubsecondAndMetadataRows_andMigratesCheckinSubmissions() throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p0-125-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: dbPath + "-wal")
            try? FileManager.default.removeItem(atPath: dbPath + "-shm")
        }

        // Seed a legacy pre-migration SQLite DB reproducing Astra P0-3 (.121Z vs .129Z + distinct notes/metadata)
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &rawDB), SQLITE_OK)
        let seedSQL = """
        CREATE TABLE dose_events (
            id TEXT PRIMARY KEY,
            event_type TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            session_date TEXT NOT NULL,
            session_id TEXT,
            metadata TEXT,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        CREATE TABLE sleep_events (
            id TEXT PRIMARY KEY,
            event_type TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            session_date TEXT NOT NULL,
            session_id TEXT,
            color_hex TEXT,
            notes TEXT,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        CREATE TABLE checkin_submissions (
            id TEXT PRIMARY KEY,
            source_record_id TEXT NOT NULL,
            session_id TEXT,
            session_date TEXT NOT NULL,
            checkin_type TEXT NOT NULL,
            questionnaire_version TEXT NOT NULL,
            user_id TEXT NOT NULL,
            submitted_at_utc TEXT NOT NULL,
            local_offset_minutes INTEGER NOT NULL,
            responses_json TEXT NOT NULL,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP,
            UNIQUE(source_record_id, checkin_type)
        );
        INSERT INTO dose_events (id, event_type, timestamp, session_date, session_id, metadata) VALUES
            ('d-1', 'dose1', '2026-09-01T03:00:00.121Z', '2026-09-01', '2026-09-01', '{"amount_mg":3000}'),
            ('d-2', 'dose1', '2026-09-01T03:00:00.129Z', '2026-09-01', '2026-09-01', '{"amount_mg":4500}'),
            ('d-3', 'dose1', '2026-09-01T03:00:00.121Z', '2026-09-01', '2026-09-01', '{"amount_mg":3000}');
        INSERT INTO sleep_events (id, event_type, timestamp, session_date, session_id, color_hex, notes) VALUES
            ('s-1', 'bathroom', '2026-09-01T04:00:00.121Z', '2026-09-01', '2026-09-01', '#0000FF', 'first note'),
            ('s-2', 'bathroom', '2026-09-01T04:00:00.129Z', '2026-09-01', '2026-09-01', '#0000FF', 'second note'),
            ('s-3', 'bathroom', '2026-09-01T04:00:00.121Z', '2026-09-01', '2026-09-01', '#0000FF', 'first note');
        INSERT INTO checkin_submissions (id, source_record_id, session_id, session_date, checkin_type, questionnaire_version, user_id, submitted_at_utc, local_offset_minutes, responses_json) VALUES
            ('c-1', 'm-1', '2026-09-01', '2026-09-01', 'morning', 'v1', 'u1', '2026-09-01T12:00:00Z', -240, '{}');
        """
        XCTAssertEqual(sqlite3_exec(rawDB, seedSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        // Opening EventStorage triggers migrations (UUID backfill + lossless deduplication)
        let storage = EventStorage(dbPath: dbPath)
        XCTAssertNil(storage.databaseInitializationFailure, "Legacy DB migration must initialize cleanly without errors.")
        let doseEvents = storage.fetchDoseEvents(sessionKey: "2026-09-01")
        let sleepEvents = storage.fetchSleepEvents(forSession: "2026-09-01")

        XCTAssertEqual(doseEvents.count, 2, "Distinct .121Z and .129Z dose events with different metadata must BOTH survive; only exact duplicate d-3 should be removed.")
        XCTAssertEqual(sleepEvents.count, 2, "Distinct .121Z and .129Z sleep events with different notes must BOTH survive; only exact duplicate s-3 should be removed.")

        // Verify checkin_submissions.session_id was migrated from legacy '2026-09-01' to UUID
        var verifyDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &verifyDB), SQLITE_OK)
        defer { sqlite3_close(verifyDB) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(verifyDB, "SELECT session_id FROM checkin_submissions WHERE id = 'c-1'", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        let migratedSessionId = String(cString: sqlite3_column_text(stmt, 0))
        XCTAssertNotEqual(migratedSessionId, "2026-09-01", "checkin_submissions.session_id must migrate from legacy date string to deterministic UUID.")
        XCTAssertNotNil(UUID(uuidString: migratedSessionId), "Migrated checkin_submissions.session_id must be a valid UUID.")

        // Verify clearAllSleepEvents reports true on success and false when DB is unavailable
        XCTAssertTrue(storage.clearAllSleepEvents())
        XCTAssertEqual(storage.fetchSleepEvents(forSession: "2026-09-01").count, 0)

        let brokenStorage = EventStorage(dbPath: "/nonexistent-readonly-dir-\(UUID().uuidString)/db.sqlite")
        XCTAssertFalse(brokenStorage.clearAllSleepEvents(), "clearAllSleepEvents must return false when SQLite database is unavailable.")
    }

    // MARK: DOSETAP-126 — Explicit SQLite FileProtection

    func test_sqliteDatabase_setsExplicitFileProtectionAttributeOnDisk() throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p0-126-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: dbPath + "-wal")
            try? FileManager.default.removeItem(atPath: dbPath + "-shm")
        }

        let storage = EventStorage(dbPath: dbPath)
        XCTAssertNil(storage.databaseInitializationFailure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbPath))
        XCTAssertEqual(
            storage.appliedDatabaseFileProtection,
            FileProtectionType.completeUntilFirstUserAuthentication,
            "EventStorage must apply completeUntilFirstUserAuthentication on DB open."
        )
        #if !targetEnvironment(simulator)
        let attrs = try FileManager.default.attributesOfItem(atPath: dbPath)
        let protection = attrs[.protectionKey] as? FileProtectionType
        XCTAssertEqual(
            protection,
            FileProtectionType.completeUntilFirstUserAuthentication,
            "Physical iPhone filesystem must report completeUntilFirstUserAuthentication."
        )
        #endif
    }

    // MARK: DOSETAP-107 — Encrypted Local Backup & Lossless Restore

    func test_encryptedBackupAndRestore_roundTripsAllRecords_andRejectsWrongPassphraseAndTamper() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dosetap-backup-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcPath = dir.appendingPathComponent("source.sqlite").path
        let dstPath = dir.appendingPathComponent("restored.sqlite").path
        let backupURL = dir.appendingPathComponent("archive.dosetapbackup")

        let source = EventStorage(dbPath: srcPath)
        XCTAssertNil(source.databaseInitializationFailure)
        let sid = UUID().uuidString
        let d1 = Date(timeIntervalSince1970: 1_766_500_000)
        source.insertDoseEvent(eventType: "dose1", timestamp: d1, sessionDate: "2026-12-23", sessionId: sid, metadata: "{\"amount_mg\":4500}")
        source.insertSleepEvent(id: "ev-backup-1", eventType: "bathroom", timestamp: d1.addingTimeInterval(3600), sessionDate: "2026-12-23", sessionId: sid, colorHex: "#0000FF", notes: "backup test")

        // Weak passphrase must be rejected
        XCTAssertThrowsError(try source.createEncryptedBackup(passphrase: "short", to: backupURL)) { err in
            XCTAssertEqual(err as? EncryptedBackupError, .weakPassphrase)
        }

        // Valid encrypted backup succeeds and is ciphertext (not raw SQLite header)
        let meta = try source.createEncryptedBackup(passphrase: "CorrectHorse-2026!", to: backupURL)
        XCTAssertEqual(meta.schemaVersion, EventStorage.schemaUserVersion)
        let rawBytes = try Data(contentsOf: backupURL)
        XCTAssertFalse(String(decoding: rawBytes.prefix(16), as: UTF8.self).hasPrefix("SQLite format 3"), "Backup file must be encrypted, not plaintext SQLite.")

        // Seed target DB with different sentinel record so we verify wrong passphrase leaves target untouched
        let target = EventStorage(dbPath: dstPath)
        target.insertDoseEvent(eventType: "dose1", timestamp: d1.addingTimeInterval(86400), sessionDate: "2026-12-24", sessionId: UUID().uuidString, metadata: nil)

        // Wrong passphrase must fail AND preserve existing target DB
        XCTAssertThrowsError(try target.restoreEncryptedBackup(from: backupURL, passphrase: "WrongPassphrase!")) { err in
            XCTAssertEqual(err as? EncryptedBackupError, .invalidPassphraseOrCorrupted)
        }
        XCTAssertEqual(target.fetchDoseEvents(sessionKey: "2026-12-24").count, 1, "Failed restore must not modify existing target records.")

        // Tampered backup must fail authentication
        var tampered = rawBytes
        tampered[tampered.count - 5] ^= 0xFF
        let tamperedURL = dir.appendingPathComponent("tampered.dosetapbackup")
        try tampered.write(to: tamperedURL)
        XCTAssertThrowsError(try target.restoreEncryptedBackup(from: tamperedURL, passphrase: "CorrectHorse-2026!")) { err in
            XCTAssertTrue(err as? EncryptedBackupError == .invalidPassphraseOrCorrupted || err as? EncryptedBackupError == .invalidEnvelope)
        }

        // Valid passphrase restores source records losslessly onto target
        let restoredMeta = try target.restoreEncryptedBackup(from: backupURL, passphrase: "CorrectHorse-2026!")
        XCTAssertEqual(restoredMeta.plaintextSHA256, meta.plaintextSHA256)
        let restoredDoses = target.fetchDoseEvents(sessionKey: "2026-12-23")
        let restoredEvents = target.fetchSleepEvents(forSession: "2026-12-23")
        XCTAssertEqual(restoredDoses.count, 1)
        XCTAssertEqual(restoredDoses.first?.metadata, "{\"amount_mg\":4500}")
        XCTAssertEqual(restoredEvents.count, 1)
        XCTAssertEqual(restoredEvents.first?.notes, "backup test")
        XCTAssertEqual(target.fetchDoseEvents(sessionKey: "2026-12-24").count, 0, "Restored DB should replace previous target cleanly.")
    }

    // MARK: DOSETAP-127 — Morning pain.any decoupling, explicit answer tracking & WeeklyPlanner target alignment

    func test_morningCheckIn_nonPainPhysicalSymptomsKeepPainAnyFalse_andUntouchedDefaultsAreNotNormalizedAsConfirmed() throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p1-127-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: dbPath + "-wal")
            try? FileManager.default.removeItem(atPath: dbPath + "-shm")
        }

        let storage = EventStorage(dbPath: dbPath)
        let repo = SessionRepository(storage: storage)
        let model = MorningCheckInViewModel(sessionId: "sess-127", sessionDate: "2026-12-25", loadRememberedSettings: false)
        // User explicitly answers ONLY sleepQuality and reports reflux (non-pain physical symptom)
        model.sleepQuality = 4.5
        model.hasPhysicalSymptoms = true
        model.refluxBurden = .moderate

        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: "2026-12-25"))
        let saved = try XCTUnwrap(repo.fetchMorningCheckIn(for: "2026-12-25"))
        let responses = storage.morningResponsesByQuestionID(saved)

        XCTAssertEqual(responses["physical_symptoms.any"] as? Bool, true)
        XCTAssertEqual(responses["pain.any"] as? Bool, false, "Reflux-only physical symptoms must NOT set pain.any=true.")
        XCTAssertEqual(responses["sleep.reflux_burden"] as? String, "moderate")
        XCTAssertEqual(responses["sleep.quality"] as? Double, 4.5)
        XCTAssertNil(responses["overall.mood"], "Untouched morning default 'mood' must not be normalized as a confirmed observation.")
        XCTAssertNil(responses["mental.clarity"], "Untouched morning default 'mental.clarity' must not be normalized as a confirmed observation.")
        let explicit = responses["questionnaire.explicitly_answered_fields"] as? [String] ?? []
        XCTAssertEqual(explicit, ["sleep.quality"])

        // Now add an actual pain entry and verify pain.any flips to true
        model.upsertPainEntries([.init(area: .lowerBack, side: .both, intensity: 6, sensations: [.aching])], replacingEntryKey: nil)
        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: "2026-12-25"))
        let savedWithPain = try XCTUnwrap(repo.fetchMorningCheckIn(for: "2026-12-25"))
        let responsesWithPain = storage.morningResponsesByQuestionID(savedWithPain)
        XCTAssertEqual(responsesWithPain["pain.any"] as? Bool, true, "Reported pain entry must set pain.any=true.")
    }

    func test_weeklyPlanner_usesConfiguredTargetInsteadOfHardcoded165() {
        let planner = WeeklyPlanner.shared
        let plan = planner.generatePlan(baseline: nil, strategy: .baseline, currentTarget: 210)
        XCTAssertEqual(plan.days.count, 7)
        XCTAssertTrue(plan.days.allSatisfy { $0.targetIntervalMinutes == 210 }, "Baseline fallback without TTFW must respect user's configured target (210m).")
    }

    // MARK: Wave 2C (v0.5.1) — P0-01, P0-02, P0-03, P1-01, P1-04

    func test_unknownDose1Time_blocksProspectiveDose2Guidance_andMarksCoreUnknown() async throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p0-01-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: dbPath + "-wal")
            try? FileManager.default.removeItem(atPath: dbPath + "-shm")
        }

        let base = Date(timeIntervalSince1970: 1_766_900_000)
        let now = base.addingTimeInterval(180 * 60)
        let storage = EventStorage(dbPath: dbPath)
        let repo = SessionRepository(storage: storage, clock: { now })
        let core = DoseTapCore()
        core.setSessionRepository(repo)

        let sessionDate = repo.currentSessionKey
        let sessionId = UUID().uuidString
        storage.insertDoseEvent(
            eventType: "dose1",
            timestamp: base,
            sessionDate: sessionDate,
            sessionId: sessionId,
            metadata: "{\"time_precision\":\"unknown\"}"
        )
        storage.updateCurrentSession(
            sessionDate: sessionDate,
            sessionId: sessionId,
            dose1Time: base,
            dose2Time: nil,
            snoozeCount: 0,
            dose2Skipped: false
        )
        repo.reload()

        XCTAssertTrue(repo.isDose1TimeUnknown, "Unknown-time Dose 1 must set isDose1TimeUnknown=true.")
        XCTAssertTrue(core.isDose1TimeUnknown, "DoseTapCore must propagate isDose1TimeUnknown.")
        XCTAssertNil(repo.measurableDose1Time)
        XCTAssertNil(core.measurableDose1Time)
        XCTAssertEqual(repo.currentContext.phase, .dose1TimeUnknown)
        XCTAssertEqual(core.currentStatus, .dose1TimeUnknown)
        XCTAssertNil(core.windowContext.elapsedSinceDose1)
        XCTAssertNil(core.windowContext.remainingToMax)

        let coordinator = DoseActionCoordinator(
            core: core,
            alarmService: AlarmService.shared,
            dateProvider: FixedDateProvider(date: now),
            sessionRepo: repo
        )
        XCTAssertNil(coordinator.prepareDose1Review(), "Duplicate Dose 1 review must be blocked when Dose 1 time is unknown.")
        if case .blocked = await coordinator.takeDose1() { } else { XCTFail("takeDose1() must block duplicate Dose 1.") }
        let result = await coordinator.takeDose2()
        if case .blocked(let reason) = result {
            XCTAssertTrue(reason.localizedCaseInsensitiveContains("confirmed time"), "Unexpected block reason: \(reason)")
        } else {
            XCTFail("Prospective takeDose2() must block when Dose 1 time is unknown, got: \(result)")
        }
        if case .blocked = await coordinator.snooze() { } else { XCTFail("snooze() must block when Dose 1 time is unknown.") }
        if case .blocked = await coordinator.skipDose(confirmed: true) { } else { XCTFail("Prospective skipDose() must block when Dose 1 time is unknown.") }
    }

    func test_p0_01_unknownDose1AndDose2_endToEndAcrossLiveUITimelineDashboardSummariesCoordinatorSiriAndExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dosetap-p0-01-full-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let utc = TimeZone(identifier: "UTC")!
        let settings = UserSettingsManager.shared
        let previous = (settings.wakeTimeMinutes, settings.prepTimeMinutes, settings.missedCheckInCutoffHours)
        defer { (settings.wakeTimeMinutes, settings.prepTimeMinutes, settings.missedCheckInCutoffHours) = previous }
        settings.wakeTimeMinutes = 7 * 60
        settings.prepTimeMinutes = 18 * 60
        settings.missedCheckInCutoffHours = 4
        let anchor = Date(timeIntervalSince1970: 1_766_959_200) // 2025-12-28T22:00:00Z
        var clockNow = anchor
        let storage = EventStorage(dbPath: dir.appendingPathComponent("test.sqlite").path)
        storage.timeZoneProvider = { utc }
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(), clock: { clockNow }, timeZoneProvider: { utc })
        let core = DoseTapCore(now: { clockNow })
        core.setSessionRepository(repo)

        let sessionDate = repo.currentSessionKey
        let sessionId = UUID().uuidString
        storage.insertDoseEvent(eventType: "dose1", timestamp: anchor, sessionDate: sessionDate, sessionId: sessionId, metadata: #"{"time_precision":"unknown"}"#)
        storage.updateCurrentSession(sessionDate: sessionDate, sessionId: sessionId, dose1Time: anchor, dose2Time: nil, snoozeCount: 0, dose2Skipped: false)
        repo.reload()

        for offsetMin in [30.0, 149.0, 150.0, 180.0, 230.0, 240.0, 300.0] {
            clockNow = anchor.addingTimeInterval(offsetMin * 60)
            XCTAssertEqual(core.currentStatus, .dose1TimeUnknown, "Status drifted at \(offsetMin)m")
            XCTAssertTrue(CompactStatusCard.accessibilityLabel(for: core.currentStatus, isSkipped: false, hasDose2: false).localizedCaseInsensitiveContains("unconfirmed"))
            XCTAssertFalse(CompactStatusCard.accessibilityHint(for: core.currentStatus).localizedCaseInsensitiveContains("Double tap to take Dose 2"))
            for mark in [60, 30, 15, 10, 5, 1] {
                XCTAssertNil(CompactStatusCard.countdownAnnouncement(status: core.currentStatus, isDose1TimeUnknown: true, timeRemaining: TimeInterval(mark * 60), lastAnnouncedMinute: -1))
            }

            let liveCopy = LiveNextActionCard.copy(status: core.currentStatus, isFinalizing: false, isPreDoseLogging: false, wakeLoggedAt: nil, eventCount: 0, awaitingRolloverMessage: nil, measurableDose1Time: core.measurableDose1Time)
            XCTAssertFalse(liveCopy.headline.localizedCaseInsensitiveContains("Take Dose 2"))
            let liveItems = TonightTimelineProgressCard.buildItems(dose1Time: core.dose1Time, isDose1TimeUnknown: core.isDose1TimeUnknown, dose2Time: core.dose2Time, isDose2TimeUnknown: core.isDose2TimeUnknown, events: [], now: clockNow)
            XCTAssertFalse(liveItems.contains { $0.id == "window_open" || $0.id == "window_close" })
            XCTAssertEqual(liveItems.first(where: { $0.id == "dose1" })?.time, nil)

            XCTAssertEqual(DashboardExecutiveSummaryCard.tonightStatusText(for: core.currentStatus), "Tonight: Dose 1 time unconfirmed")
            XCTAssertEqual(DashboardHeroKPIGrid.tonightBanner(for: core.currentStatus).status, "Tonight: Dose 1 time unconfirmed")

            let siriMsg = DoseStatusIntentFormatter.dialog(
                for: DoseStatusIntentSnapshot(dose1Time: repo.measurableDose1Time, dose2Time: repo.measurableDose2Time, dose2Skipped: false, snoozeCount: 0, wakeFinalTime: nil, checkInCompleted: false, dose1NonExact: true, dose2NonExact: false, dose1TimeUnknown: true, dose2TimeUnknown: false),
                now: clockNow
            )
            XCTAssertTrue(siriMsg.localizedCaseInsensitiveContains("unconfirmed"))
            XCTAssertFalse(siriMsg.localizedCaseInsensitiveContains("window is open"))
            XCTAssertFalse(siriMsg.localizedCaseInsensitiveContains("window has closed"))
        }

        // Retrospective Dose 2 validation & bedtime review gating with unknown Dose 1.
        clockNow = anchor.addingTimeInterval(260 * 60)
        let coordinator = DoseActionCoordinator(core: core, alarmService: AlarmService.shared, dateProvider: FixedDateProvider(date: clockNow), sessionRepo: repo)
        XCTAssertNil(coordinator.prepareBedtimeDose2Review(), "BedtimeDose2Review must not open against an unknown-time Dose 1 anchor")
        let earlierThanAnchor = anchor.addingTimeInterval(-30 * 60)
        XCTAssertEqual(repo.activeSessionId, sessionId)
        XCTAssertTrue(repo.isDose1TimeUnknown)
        XCTAssertFalse(repo.setDose2Time(earlierThanAnchor).isCommitted, "No prospective write from an unknown time")
        let pending = await coordinator.recordDose2Occurrence(at: earlierThanAnchor, warningConfirmed: false)
        guard case .needsConfirm(.outsideWindowOccurrence) = pending else {
            return XCTFail("Expected a retrospective confirmation, received \(pending)")
        }
        let confirmed = await coordinator.recordDose2Occurrence(at: earlierThanAnchor, warningConfirmed: true)
        switch confirmed {
        case .success, .attentionRequired: break
        default: return XCTFail("Expected the confirmed retrospective occurrence, received \(confirmed)")
        }
        repo.reload()
        let savedEvents = repo.fetchDoseEventsForActiveSession()
        let savedDose2 = try XCTUnwrap(savedEvents.first { $0.eventType == "dose2" })
        XCTAssertFalse(savedDose2.metadata?.contains("is_early") == true)
        XCTAssertFalse(savedDose2.metadata?.contains("is_late") == true)

        XCTAssertEqual(CompactSessionSummary.dose1DisplayValue(dose1Time: anchor, isUnknown: true), "Time unknown")
        XCTAssertEqual(CompactSessionSummary.dose2DisplayValue(dose2Time: earlierThanAnchor, isUnknown: true, isSkipped: false), "Time unknown")
        let intervalRows = DoseIntervalsCard.intervalRows(for: savedEvents)
        XCTAssertEqual(intervalRows.count, 1)
        XCTAssertNil(intervalRows[0].minutes)
        XCTAssertEqual(intervalRows[0].displayValue, "Time unknown")

        // Editing remains preserved; Studio export omits synthetic dose1/dose2 timestamps while retaining raw rows.
        let review = try repo.historySnapshot(sessionDate: sessionDate)
        let editPlan = NightDoseEditPlan(dose1: .takenUnknownTime(amountMg: nil), dose2: .takenUnknownTime(amountMg: nil), reason: "Both times unknown")
        switch await coordinator.saveNightDoseEditPlan(editPlan, review: review, surface: "tonight_editor", source: "test") {
        case .success, .attentionRequired: break
        default: XCTFail("Editing night doses must remain available")
        }
        repo.reload()
        XCTAssertTrue(repo.isDose1TimeUnknown)
        XCTAssertTrue(repo.isDose2TimeUnknown)
        XCTAssertNil(repo.measurableDose1Time)
        XCTAssertNil(repo.measurableDose2Time)
        XCTAssertEqual(core.currentStatus, .completed)

        let exportDir = dir.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        try StudioBundleExporter().writeLocalStudioExportBundle(using: repo, to: exportDir)
        let bundle = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: exportDir.appendingPathComponent("insights_bundle.json"))) as? [String: Any])
        let nights = try XCTUnwrap(bundle["dateGroups"] as? [[String: Any]])
        let exported = try XCTUnwrap(nights.first { $0["sessionDate"] as? String == sessionDate })
        XCTAssertNil(exported["dose1TimeUTC"], "Studio export must not emit synthetic Dose 1 anchor as dose1TimeUTC")
        XCTAssertNil(exported["dose2TimeUTC"], "Studio export must not emit synthetic Dose 2 anchor as dose2TimeUTC")
        XCTAssertGreaterThanOrEqual((exported["rawEvents"] as? [Any])?.count ?? 0, 2)
        let context = try XCTUnwrap(exported["context"] as? [String: Any])
        let flags = try XCTUnwrap(context["dose2Outcome"] as? [String: Any])
        XCTAssertEqual(flags["takenEarly"] as? Bool, false)
        XCTAssertEqual(flags["takenLate"] as? Bool, false)
    }

    func test_sessionReload_preservesAcknowledgedLongIntervalDose2WithoutDeleting() throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p0-02-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: dbPath + "-wal")
            try? FileManager.default.removeItem(atPath: dbPath + "-shm")
        }

        // 1) Reversed timestamps (d2 < d1) within active window: reload must NOT delete Dose 2 from dose_events.
        let d1 = Date(timeIntervalSince1970: 1_766_900_000)
        let d2Reversed = d1.addingTimeInterval(-30 * 60)
        let now = d1.addingTimeInterval(15 * 60)
        let storage = EventStorage(dbPath: dbPath)
        let repo = SessionRepository(storage: storage, clock: { now })

        let sessionDate = repo.currentSessionKey
        let sessionId = UUID().uuidString
        storage.insertDoseEvent(eventType: "dose1", timestamp: d1, sessionDate: sessionDate, sessionId: sessionId, metadata: nil)
        storage.insertDoseEvent(eventType: "dose2", timestamp: d2Reversed, sessionDate: sessionDate, sessionId: sessionId, metadata: "{\"is_early\":true}")
        storage.updateCurrentSession(
            sessionDate: sessionDate,
            sessionId: sessionId,
            dose1Time: d1,
            dose2Time: d2Reversed,
            snoozeCount: 0,
            dose2Skipped: false
        )

        repo.reload()
        XCTAssertEqual(storage.fetchDoseEvents(sessionKey: sessionDate).filter { $0.eventType == "dose2" }.count, 1, "Reload must preserve reversed-timestamp Dose 2 evidence in dose_events.")
        XCTAssertEqual(repo.dose2Time?.timeIntervalSince1970 ?? 0, d2Reversed.timeIntervalSince1970, accuracy: 1.0, "Reload must keep active reversed-timestamp Dose 2 intact until explicitly corrected.")

        // 2) >12h confirmed late interval: reload must preserve the Dose 2 row in dose_events (never call clearDose2).
        let dbPath2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p0-02-long-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath2)
            try? FileManager.default.removeItem(atPath: dbPath2 + "-wal")
            try? FileManager.default.removeItem(atPath: dbPath2 + "-shm")
        }
        let d2Long = d1.addingTimeInterval(13 * 60 * 60)
        let storage2 = EventStorage(dbPath: dbPath2)
        let repo2 = SessionRepository(storage: storage2, clock: { d2Long.addingTimeInterval(600) })
        let key2 = repo2.currentSessionKey
        let sid2 = UUID().uuidString
        storage2.insertDoseEvent(eventType: "dose1", timestamp: d1, sessionDate: key2, sessionId: sid2, metadata: nil)
        storage2.insertDoseEvent(eventType: "dose2", timestamp: d2Long, sessionDate: key2, sessionId: sid2, metadata: "{\"is_late\":true}")
        storage2.updateCurrentSession(sessionDate: key2, sessionId: sid2, dose1Time: d1, dose2Time: d2Long, snoozeCount: 0, dose2Skipped: false)
        repo2.reload()
        XCTAssertEqual(storage2.fetchDoseEvents(sessionKey: key2).filter { $0.eventType == "dose2" }.count, 1, "Reload must preserve acknowledged >12h Dose 2 evidence in dose_events.")
    }

    func test_siriDoseStatus_handlesStorageUnavailableAndPartialNonExactFinalizing() {
        let base = Date(timeIntervalSince1970: 1_766_900_000)

        let unreadableSnap = DoseStatusIntentSnapshot(
            dose1Time: nil,
            dose2Time: nil,
            dose2Skipped: false,
            snoozeCount: 0,
            wakeFinalTime: nil,
            checkInCompleted: false,
            dose1NonExact: false,
            dose2NonExact: false,
            storageUnavailable: true
        )
        let unreadableMsg = DoseStatusIntentFormatter.dialog(for: unreadableSnap, now: base)
        XCTAssertTrue(unreadableMsg.localizedCaseInsensitiveContains("cannot read"), "Storage failure must not report empty session: \(unreadableMsg)")
        XCTAssertFalse(unreadableMsg.localizedCaseInsensitiveContains("No dose logged"), "Storage failure must not claim no dose logged: \(unreadableMsg)")

        // Non-exact Dose 1 ONLY + wakeFinalTime triggers .finalizing; Siri must NOT claim both doses were logged!
        let partialFinalizingSnap = DoseStatusIntentSnapshot(
            dose1Time: base,
            dose2Time: nil,
            dose2Skipped: false,
            snoozeCount: 0,
            wakeFinalTime: base.addingTimeInterval(420 * 60),
            checkInCompleted: false,
            dose1NonExact: true,
            dose2NonExact: false,
            storageUnavailable: false
        )
        let partialMsg = DoseStatusIntentFormatter.dialog(for: partialFinalizingSnap, now: base.addingTimeInterval(450 * 60))
        XCTAssertFalse(partialMsg.localizedCaseInsensitiveContains("Both doses"), "Partial Dose 1 only finalizing must NEVER claim both doses logged: \(partialMsg)")
        XCTAssertTrue(partialMsg.localizedCaseInsensitiveContains("Dose 2 has not been recorded"), "Partial finalizing should disclose missing Dose 2: \(partialMsg)")
    }

    func test_collectedNightSummary_omitsUnknownDoseTimeFromFoodAndSleepDurations() throws {
        let dbPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dosetap-p1-01-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: dbPath)
            try? FileManager.default.removeItem(atPath: dbPath + "-wal")
            try? FileManager.default.removeItem(atPath: dbPath + "-shm")
        }

        let base = Date(timeIntervalSince1970: 1_766_900_000)
        let storage = EventStorage(dbPath: dbPath)
        let repo = SessionRepository(storage: storage, clock: { base })
        let key = "2026-12-26"
        let sid = UUID().uuidString

        var preAnswers = DoseTap.PreSleepLogAnswers()
        preAnswers.lastFood = .init(finishedAt: base.addingTimeInterval(-3600), kind: .meal, highFat: false, notes: nil)
        storage.savePreSleepLog(sessionId: key, answers: preAnswers, completionState: "complete")

        storage.insertDoseEvent(eventType: "dose1", timestamp: base, sessionDate: key, sessionId: sid, metadata: "{\"time_precision\":\"unknown\"}")
        storage.insertDoseEvent(eventType: "dose2", timestamp: base.addingTimeInterval(165 * 60), sessionDate: key, sessionId: sid, metadata: "{\"time_precision\":\"unknown\"}")

        let summary = try repo.collectedNightSummary(for: key)
        XCTAssertNil(summary.lastFoodToDose1Minutes, "Unknown Dose 1 time must not generate food-to-dose1 duration.")
        XCTAssertNil(summary.lastFoodToDose2Minutes, "Unknown Dose 2 time must not generate food-to-dose2 duration.")
    }

    func test_interruptedRestoreStartupRecovery_restoresPreRestoreSnapshotAutomatically() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dosetap-p0-04-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let livePath = dir.appendingPathComponent("live.sqlite").path
        let backupSnapshotURL = EventStorage.preRestoreRecoveryURL(for: livePath)

        // Create a valid self-contained pre-restore backup file on disk containing a clinical dose event
        do {
            let seed = EventStorage(dbPath: backupSnapshotURL.path)
            let d1 = Date(timeIntervalSince1970: 1_766_950_000)
            seed.insertDoseEvent(eventType: "dose1", timestamp: d1, sessionDate: "2026-12-27", sessionId: UUID().uuidString, metadata: "{\"amount_mg\":4500}")
            if let db = seed.db {
                sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
            }
        }
        try? FileManager.default.removeItem(atPath: backupSnapshotURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: backupSnapshotURL.path + "-shm")

        // Simulate crash mid-restore where live DB is corrupted/truncated while .pre-restore.bak remains intact
        try Data("corrupted-interrupted-bytes".utf8).write(to: URL(fileURLWithPath: livePath))

        // Initializing EventStorage must automatically recover .pre-restore.bak and preserve the dose event
        let recovered = EventStorage(dbPath: livePath)
        XCTAssertNil(recovered.databaseInitializationFailure, "Startup recovery should open cleanly after interrupted restore.")
        XCTAssertEqual(recovered.fetchDoseEvents(sessionKey: "2026-12-27").count, 1, "Recovered DB must preserve pre-restore clinical dose record.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupSnapshotURL.path), "Recovery backup should be consumed once restored.")
    }

    func test_encryptedRestore_rejectsUnboundedKdfIterations() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dosetap-p1-06-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let livePath = dir.appendingPathComponent("live.sqlite").path
        let storage = EventStorage(dbPath: livePath)
        let badURL = dir.appendingPathComponent("excess-iter.dosetapbackup")
        let badJSON = """
        {"formatVersion":1,"appVersion":"0.5.1","schemaVersion":5,"createdAtUTC":"2026-12-28T00:00:00Z","kdf":"pbkdf2-hmac-sha256","iterations":5000000,"saltBase64":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","plaintextSHA256":"00","ciphertextBase64":"AAAA"}
        """
        try Data(badJSON.utf8).write(to: badURL)

        XCTAssertThrowsError(try storage.restoreEncryptedBackup(from: badURL, passphrase: "CorrectHorse-2026!")) { err in
            XCTAssertEqual(err as? EncryptedBackupError, .invalidEnvelope, "Iterations above maxIterations must be rejected before key derivation.")
        }
    }
}

// MARK: - DOSETAP-129 / DOSETAP-107

@MainActor
final class EncryptedRestoreRecoveryTests: XCTestCase {
    private let key = "synthetic-only"
    private let old = "2026-01-02", new = "2026-01-03"

    private func seed(_ url: URL, _ date: String, excluded: Bool? = nil) -> EventStorage {
        let store = EventStorage(dbPath: url.path, medicationFaultInjector: nil, excludeLiveDiaryFromBackup: excluded)
        let id = UUID().uuidString, time = Date(timeIntervalSince1970: 1_767_400_000)
        store.startSession(sessionId: id, sessionDate: date, start: time)
        store.insertDoseEvent(eventType: "dose1", timestamp: time, sessionDate: date, sessionId: id)
        XCTAssertEqual(sqlite3_exec(store.db, "UPDATE current_session SET dose1_time=(SELECT timestamp FROM dose_events)", nil, nil, nil), SQLITE_OK)
        return store
    }

    // Recovery evidence is a standalone SQLite snapshot, never an active
    // WAL-mode store. Build it without manufacturing or deleting sidecars.
    private func seedSnapshot(_ file: URL, _ date: String) throws {
        let source = seed(file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString), date)
        try check(source, date)
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(source.db, "VACUUM INTO ?", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_bind_text(stmt, 1, file.path, -1, SQLITE_TRANSIENT), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
    }

    private func fixture(_ run: (URL, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("fixture.backup")
        _ = try seed(dir.appendingPathComponent("source"), new).createEncryptedBackup(passphrase: key, to: archive)
        try run(dir, archive)
    }

    func testEncodedBackupLimitIncludesExactBoundaryAndRejectsOneByteOver() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("encoded.backup")
        let limit = EncryptedBackupCrypto.maxBackupBytes
        var bytes = Data(count: limit + 1)
        XCTAssertThrowsError(try EventStorage.writeEncodedBackup(bytes, to: file)) {
            XCTAssertEqual($0 as? EncryptedBackupError, .backupTooLarge)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        bytes.removeLast()
        try EventStorage.writeEncodedBackup(bytes, to: file)
        XCTAssertEqual(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, limit)
    }

    func testOversizedSnapshotCannotReplaceARestorableBackup() throws {
        try fixture { dir, archive in
            let previous = try Data(contentsOf: archive)
            let source = seed(dir.appendingPathComponent("oversized.sqlite"), old)
            // Small enough as raw SQLite, too large after Base64 encoding.
            let padding = EncryptedBackupCrypto.maxBackupBytes / 4 * 3
            let sql = "CREATE TABLE test_padding (payload BLOB); INSERT INTO test_padding VALUES (zeroblob(\(padding)))"
            XCTAssertEqual(sqlite3_exec(source.db, sql, nil, nil, nil), SQLITE_OK)
            XCTAssertThrowsError(try source.createEncryptedBackup(passphrase: key, to: archive)) {
                XCTAssertEqual($0 as? EncryptedBackupError, .backupTooLarge)
            }
            try check(source, old)
            let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize
            XCTAssertEqual(size, previous.count)
            guard size == previous.count else { return }
            XCTAssertEqual(try Data(contentsOf: archive), previous)
            let target = seed(dir.appendingPathComponent("target.sqlite"), old)
            try target.restoreEncryptedBackup(from: archive, passphrase: key)
            try check(target, new)
        }
    }

    private func check(_ store: EventStorage, _ date: String) throws {
        XCTAssertNil(store.databaseInitializationFailure)
        _ = try XCTUnwrap(store.db)
        XCTAssertEqual(store.loadCurrentSessionState().sessionDate, date)
        XCTAssertEqual(store.fetchDoseEvents(sessionKey: date).count, 1)
        XCTAssertEqual(store.fetchDoseEvents(sessionKey: date == old ? new : old).count, 0)
        XCTAssertEqual(store.validateActiveDoseStateInvariant(), [])
    }

    func testRejectsHealthySQLiteWithIncompatibleSchemaMigrationOrMedicationRecords() throws {
        try fixture { dir, archive in
            let live = seed(dir.appendingPathComponent("live"), old)
            for sql in [
                "ALTER TABLE morning_checkins RENAME COLUMN sleep_quality TO incompatible",
                "ALTER TABLE schema_migrations RENAME COLUMN id TO incompatible",
                "UPDATE current_session SET dose1_time=NULL",
                "UPDATE current_session SET session_end_utc='unreadable'",
                "UPDATE dose_events SET timestamp='unreadable'",
                "UPDATE dose_events SET metadata='broken'",
                "INSERT INTO dose_events (id,event_type,timestamp,session_date,session_id) VALUES ('historic','dose2','2026-01-01T12:00:00Zbad','2026-01-01','prior')",
                "INSERT INTO dose_events (id,event_type,timestamp,session_date,session_id,metadata) VALUES ('historic','dose1','2026-01-01T12:00:00Z','2026-01-01','prior','broken')",
                "INSERT INTO daytime_checkins VALUES ('bad','id','{}')",
                "INSERT INTO sleep_events (id,event_type,timestamp,session_date) VALUES ('bad','water','bad','2026-01-03')",
                "INSERT INTO medication_preset_revisions VALUES ('bad','id',NULL,'time','{}')"
            ] {
                let source = seed(dir.appendingPathComponent(UUID().uuidString), new)
                XCTAssertEqual(sqlite3_exec(source.db, sql, nil, nil, nil), SQLITE_OK)
                _ = try source.createEncryptedBackup(passphrase: key, to: archive)
                let handle = live.db
                XCTAssertThrowsError(try live.restoreEncryptedBackup(from: archive, passphrase: key)) {
                    XCTAssertEqual($0 as? EncryptedBackupError, .integrityCheckFailed, sql)
                }
                XCTAssertEqual(live.db, handle)
                try check(live, old)
            }
        }
    }
}

extension EncryptedRestoreRecoveryTests {
    private enum Fault: Error { case stop }

    private func assertPolicy(_ file: URL, excluded: Bool = true, temporary: Bool = true) throws {
        let url = URL(fileURLWithPath: file.path)
        XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, excluded, file.lastPathComponent)
        #if !targetEnvironment(simulator)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, temporary ? .complete : .completeUntilFirstUserAuthentication)
        #endif
    }

    private func assertLivePolicy(_ store: EventStorage, excluded: Bool) throws {
        XCTAssertEqual(store.appliedDatabaseFileProtection, .completeUntilFirstUserAuthentication)
        for suffix in ["", "-wal", "-shm"] {
            try assertPolicy(URL(fileURLWithPath: store.dbPath + suffix), excluded: excluded, temporary: false)
        }
    }

    func testStoreOpeningRecognizesTransferredSetupBeforeCreatingDiary() throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let setup = SetupWizardService.setupCompletedKey
        for (prior, legacy, expected) in [(true, false, true), (nil, true, true),
                                          (false, true, false), (nil, false, false)] as [(Bool?, Bool, Bool)] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            if let prior { defaults.set(prior, forKey: setup) }
            if legacy { defaults.set(Data("[]".utf8), forKey: "user_medications_json") }
            let path = dir.appendingPathComponent(suite).path
            let store = EventStorage(dbPath: path, medicationFaultInjector: nil, recoveryNoticeDefaults: defaults)
            XCTAssertNotNil(store.db)
            XCTAssertNil(store.databaseInitializationFailure)
            XCTAssertEqual(defaults.bool(forKey: setup), expected)
            XCTAssertEqual(defaults.bool(forKey: DiaryRecoveryNotice.key), expected)
        }
    }

    func testStoreOpeningAfterInterruptedRollbackDoesNotReportMissingDiary() throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SetupWizardService.setupCompletedKey)
        for marked in [true, false] {
            let files = RestoreFiles(dir.appendingPathComponent(UUID().uuidString).path)
            try seedSnapshot(files.backup, old)
            if marked { try files.writeMarker(files.digest(files.backup)) }
            XCTAssertFalse(try files.exists(files.live))
            let store = EventStorage(dbPath: files.live.path, medicationFaultInjector: nil, recoveryNoticeDefaults: defaults)
            try check(store, old)
            XCTAssertFalse(try files.exists(files.backup))
            XCTAssertFalse(try files.exists(files.marker))
            XCTAssertFalse(defaults.bool(forKey: DiaryRecoveryNotice.key))
        }
    }

    func testStorePolicyReappliesOnOpenAndCoversJournal() throws {
        try fixture { dir, _ in
            let live = dir.appendingPathComponent("live")
            try assertLivePolicy(seed(live, old, excluded: false), excluded: false)
            let store = EventStorage(dbPath: live.path, medicationFaultInjector: nil, excludeLiveDiaryFromBackup: true)
            try check(store, old)
            try assertLivePolicy(store, excluded: true)
            let files = RestoreFiles(dir.appendingPathComponent("standalone").path)
            let journal = URL(fileURLWithPath: files.live.path + "-journal")
            try Data().write(to: journal)
            try files.protect(files.live, protection: .completeUntilFirstUserAuthentication, requirePrimary: false)
            try assertPolicy(journal, temporary: false)
        }
    }

    func testDeniedWALPolicyBlocksInitializationWithoutReplacingDiary() throws {
        try fixture { dir, _ in
            let live = dir.appendingPathComponent("live")
            let store = seed(live, old, excluded: true)
            let files = RestoreFiles(live.path)
            let original = try files.identity(live)
            store.databaseFilePolicyFault = { if $0.path.hasSuffix("-wal") { throw Fault.stop } }
            XCTAssertFalse(store.createTables())
            XCTAssertNil(store.db)
            XCTAssertEqual(store.databaseInitializationFailure?.sqliteCode, SQLITE_IOERR)
            XCTAssertEqual(try files.identity(live), original)
            let reopened = EventStorage(dbPath: live.path, medicationFaultInjector: nil, excludeLiveDiaryFromBackup: true)
            try check(reopened, old)
            try assertLivePolicy(reopened, excluded: true)
        }
    }

    func testLiveAndTransientPolicyAcrossRestoreAndRollback() throws {
        try fixture { dir, archive in
            for excluded in [true, false] {
                for rollback in [false, true] {
                    let store = seed(dir.appendingPathComponent(UUID().uuidString), old, excluded: excluded)
                    let files = RestoreFiles(store.dbPath)
                    try assertLivePolicy(store, excluded: excluded)
                    store.restoreFaultInjector = { point in
                        if point == .checkpoint || point == .rollbackReplace { try self.assertPolicy(files.scratch) }
                        if point == .replace {
                            try self.assertPolicy(files.candidate)
                            try self.assertPolicy(files.backup)
                            try self.assertPolicy(files.marker)
                        }
                        if rollback && point == .readback { throw Fault.stop }
                    }
                    if rollback {
                        XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key)) {
                            XCTAssertEqual($0 as? EncryptedBackupError, .restoreReopenFailed)
                        }
                    } else {
                        try store.restoreEncryptedBackup(from: archive, passphrase: key)
                    }
                    try check(store, rollback ? old : new)
                    try assertLivePolicy(store, excluded: excluded)
                }
            }
        }
    }

    func testPolicyFailureAfterSwapRetainsEvidenceForRestart() throws {
        try fixture { dir, archive in
            for excluded in [true, false] {
                let store = seed(dir.appendingPathComponent(UUID().uuidString), old, excluded: excluded)
                let files = RestoreFiles(store.dbPath)
                var deny = false
                store.restoreFaultInjector = { if $0 == .commit { deny = true } }
                store.databaseFilePolicyFault = { if deny && $0 == files.live { throw Fault.stop } }
                XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key)) {
                    XCTAssertEqual($0 as? EncryptedBackupError, .recoveryRequired)
                }
                XCTAssertNil(store.db)
                try assertPolicy(files.backup)
                try assertPolicy(files.marker)
                let restarted = EventStorage(dbPath: files.live.path, medicationFaultInjector: nil, excludeLiveDiaryFromBackup: excluded)
                try check(restarted, old)
                try assertLivePolicy(restarted, excluded: excluded)
            }
        }
    }

    func testReplacedLiveFileCannotInheritVerifiedCleanupOnRestart() throws {
        try fixture { dir, archive in
            let store = seed(dir.appendingPathComponent("live"), old, excluded: true)
            let files = RestoreFiles(store.dbPath)
            let moved = dir.appendingPathComponent("verified")
            store.restoreFaultInjector = { point in
                guard point == .removeSnapshot else { return }
                try FileManager.default.moveItem(at: files.live, to: moved)
                try FileManager.default.copyItem(at: files.backup, to: files.live)
            }
            XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key)) {
                XCTAssertEqual($0 as? EncryptedBackupError, .recoveryRequired)
            }
            XCTAssertNil(store.db)
            XCTAssertTrue(try files.exists(moved))
            let restart = EventStorage(dbPath: files.live.path, medicationFaultInjector: nil, excludeLiveDiaryFromBackup: true)
            XCTAssertNil(restart.db)
            XCTAssertTrue(restart.restoreRecoveryRequired)
            try assertPolicy(files.marker)
            try assertPolicy(files.backup)
        }
    }

    func testLegacyVerifiedMarkerRechecksPolicyBeforeCleanup() throws {
        try fixture { dir, _ in
            let files = RestoreFiles(dir.appendingPathComponent("live").path)
            try check(seed(files.live, old, excluded: false), old)
            try Data("verified-v1".utf8).write(to: files.marker)
            let reopened = EventStorage(dbPath: files.live.path, medicationFaultInjector: nil, excludeLiveDiaryFromBackup: true)
            try check(reopened, old)
            try assertLivePolicy(reopened, excluded: true)
            XCTAssertFalse(try files.exists(files.marker))
        }
    }

    private func unavailable(_ path: String) -> EventStorage {
        EventStorage(dbPath: path, medicationFaultInjector: {
            $0 == .open ? MedicationStorageInjectedFailure(code: .databaseUnavailable, detail: "test") : nil
        })
    }

    func testMissingHandleOrUnverifiablePriorNeverReplacesLive() throws {
        try fixture { dir, archive in
            let live = dir.appendingPathComponent("live")
            try check(seed(live, old), old)
            let failed = unavailable(live.path)
            XCTAssertNil(failed.db)
            XCTAssertThrowsError(try failed.restoreEncryptedBackup(from: archive, passphrase: key))
            let original = EventStorage(dbPath: live.path)
            try check(original, old)
            XCTAssertEqual(sqlite3_exec(original.db, "UPDATE current_session SET dose1_time=NULL", nil, nil, nil), SQLITE_OK)
            XCTAssertThrowsError(try original.restoreEncryptedBackup(from: archive, passphrase: key))
            XCTAssertEqual(original.fetchDoseEvents(sessionKey: old).count, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: live.path + ".restore-pending"))
        }
    }

    func testFailureBeforePublicationPreservesLiveIncludingBusyWAL() throws {
        try fixture { dir, archive in
            let store = seed(dir.appendingPathComponent("live"), old)
            for point in [RestoreBoundary.snapshot, .checkpoint, .close] {
                store.restoreFaultInjector = { if $0 == point { throw Fault.stop } }
                XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key))
                try check(store, old)
            }
            store.restoreFaultInjector = nil
            var reader: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(store.dbPath, &reader, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
            defer { sqlite3_close(reader) }
            XCTAssertEqual(sqlite3_exec(reader, "BEGIN; SELECT * FROM dose_events", nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(store.db, "UPDATE dose_events SET metadata='{}'", nil, nil, nil), SQLITE_OK)
            XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key))
            try check(store, old)
            XCTAssertEqual(store.fetchDoseEvents(sessionKey: old).first?.metadata, "{}")
        }
    }

    func testOnlyVerifiedRollbackReportsOriginalRestored() throws {
        try fixture { dir, archive in
            for point in [RestoreBoundary.replace, .reopen, .migrate, .readback, .commit] {
                let store = seed(dir.appendingPathComponent(UUID().uuidString), old)
                store.restoreFaultInjector = { if $0 == point { throw Fault.stop } }
                XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key)) {
                    XCTAssertEqual($0 as? EncryptedBackupError, .restoreReopenFailed, "\(point)")
                }
                try check(store, old)
                XCTAssertFalse(FileManager.default.fileExists(atPath: store.dbPath + ".restore-pending"))
            }
        }
    }

    func testRestartAfterEachInterruptedSwapRollbackAndCleanup() throws {
        try fixture { dir, archive in
            for point in [RestoreBoundary.publish, .replace, .reopen, .migrate, .readback, .commit,
                          .rollbackCopy, .rollbackReplace, .rollbackOpen, .rollbackMigrate,
                          .rollbackReadback, .rollbackCommit, .removeSnapshot, .removeMarker] {
                let url = dir.appendingPathComponent(UUID().uuidString)
                let store = seed(url, old)
                let rollback = [RestoreBoundary.rollbackCopy, .rollbackReplace, .rollbackOpen,
                                .rollbackMigrate, .rollbackReadback, .rollbackCommit].contains(point)
                let committed = point == .removeSnapshot || point == .removeMarker
                store.restoreFaultInjector = { step in
                    if step == point || (rollback && step == .readback)
                        || (!rollback && step == .rollbackCopy) { throw Fault.stop }
                }
                XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key)) {
                    XCTAssertEqual($0 as? EncryptedBackupError, .recoveryRequired, "\(point)")
                }
                XCTAssertNil(store.db, "\(point)")
                XCTAssertNotNil(store.databaseInitializationFailure, "\(point)")
                let backup = EventStorage.preRestoreRecoveryURL(for: url.path)
                let marker = url.path + ".restore-pending"
                XCTAssertEqual(FileManager.default.fileExists(atPath: backup.path), point != .removeMarker)
                XCTAssertEqual(FileManager.default.fileExists(atPath: marker), point != .publish)
                try check(EventStorage(dbPath: url.path), committed ? new : old)
                XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
                XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
            }
        }
    }

    func testMissingLiveCannotBecomeEmptyWhenRecoveryEvidenceIsUnavailableOrChanged() throws {
        try fixture { dir, archive in
            let live = dir.appendingPathComponent("live")
            let store = seed(live, old)
            store.restoreFaultInjector = { if $0 == .reopen || $0 == .rollbackCopy { throw Fault.stop } }
            XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key))
            let fm = FileManager.default, backup = EventStorage.preRestoreRecoveryURL(for: live.path)
            let saved = try Data(contentsOf: backup)
            try fm.removeItem(at: live)
            try fm.removeItem(at: backup)
            @MainActor func blocked() {
                let failed = EventStorage(dbPath: live.path)
                XCTAssertNil(failed.db)
                XCTAssertTrue(failed.restoreRecoveryRequired)
                XCTAssertNotNil(failed.databaseInitializationFailure)
                XCTAssertFalse(fm.fileExists(atPath: live.path))
                XCTAssertTrue(fm.fileExists(atPath: live.path + ".restore-pending"))
            }
            blocked()
            try fm.createDirectory(at: backup, withIntermediateDirectories: false)
            blocked()
            try fm.removeItem(at: backup)
            try seedSnapshot(backup, new)
            blocked()
            try saved.write(to: backup, options: .atomic)
            let wal = URL(fileURLWithPath: live.path + "-wal")
            try Data("unresolved".utf8).write(to: wal)
            blocked()
            XCTAssertEqual(try Data(contentsOf: wal), Data("unresolved".utf8))
            try fm.removeItem(at: wal)
            XCTAssertNil(unavailable(live.path).db)
            XCTAssertEqual(try Data(contentsOf: backup), saved)
            try check(EventStorage(dbPath: live.path), old)
        }
    }

    func testLegacyEvidenceOutlivesQuickCheckAndApplicationValidationFailure() throws {
        try fixture { dir, _ in
            let live = dir.appendingPathComponent("live")
            let prior = EventStorage.preRestoreRecoveryURL(for: live.path)
            do {
                let incompatible = seed(live, new)
                XCTAssertEqual(sqlite3_exec(incompatible.db, "UPDATE current_session SET dose1_time=NULL", nil, nil, nil), SQLITE_OK)
            }
            try seedSnapshot(prior, old)
            try check(EventStorage(dbPath: live.path), old)
            XCTAssertFalse(FileManager.default.fileExists(atPath: prior.path))
        }
    }

    func testActualMigrationAndReadbackFailuresLeaveOriginalAvailableAcrossRestart() throws {
        try fixture { dir, archive in
            for point in [RestoreBoundary.migrate, .readback, .rollbackMigrate, .rollbackReadback] {
                let url = dir.appendingPathComponent(UUID().uuidString)
                let rollback = point == .rollbackMigrate || point == .rollbackReadback
                do {
                    let store = seed(url, old)
                    store.restoreFaultInjector = { [weak store] step in
                        if rollback && step == .reopen { throw Fault.stop }
                        guard step == point, let db = store?.db else { return }
                        let sql = step == .migrate || step == .rollbackMigrate
                            ? "ALTER TABLE schema_migrations RENAME COLUMN id TO broken"
                            : "UPDATE current_session SET dose1_time=NULL"
                        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
                    }
                    XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key)) {
                        XCTAssertEqual($0 as? EncryptedBackupError, rollback ? .recoveryRequired : .restoreReopenFailed)
                    }
                    XCTAssertEqual(store.restoreRecoveryRequired, rollback)
                    if rollback { XCTAssertNil(store.db) } else { try check(store, old) }
                }
                try check(EventStorage(dbPath: url.path), old)
            }
        }
    }

    func testReplacingTheVerifiedSnapshotBeforeSwapBlocksReplacement() throws {
        try fixture { dir, archive in
            let live = dir.appendingPathComponent("live")
            let store = seed(live, old)
            let prior = EventStorage.preRestoreRecoveryURL(for: live.path)
            store.restoreFaultInjector = { if $0 == .replace { try Data("bad".utf8).write(to: prior) } }
            XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key)) {
                XCTAssertEqual($0 as? EncryptedBackupError, .recoveryRequired)
            }
            XCTAssertTrue(EventStorage(dbPath: live.path).restoreRecoveryRequired)
            let untouched = dir.appendingPathComponent("inspection")
            try FileManager.default.copyItem(at: live, to: untouched)
            try check(EventStorage(dbPath: untouched.path), old)
        }
    }

    func testLegacyCorrectionNotesArePreservedWithoutChangingMedicationEvidence() throws {
        try fixture { dir, archive in
            let source = seed(dir.appendingPathComponent("legacy"), new)
            XCTAssertEqual(sqlite3_exec(source.db, """
                INSERT INTO dose_events(id,session_id,event_type,timestamp,session_date,metadata)
                SELECT 'original-note',session_id,'history_correction',timestamp,session_date,'old note'
                FROM dose_events WHERE event_type='dose1'
                """, nil, nil, nil), SQLITE_OK)
            _ = try source.createEncryptedBackup(passphrase: key, to: archive)
            let live = seed(dir.appendingPathComponent("live"), old)
            _ = try live.restoreEncryptedBackup(from: archive, passphrase: key)
            let evidence = try live.checkedMedicationEvidence(for: new)
            XCTAssertTrue(evidence.violations.isEmpty)
            XCTAssertEqual(evidence.activeEvents.first { $0.id == "original-note" }?.metadata, "old note")
            XCTAssertEqual(evidence.activeEvents.filter { $0.eventType == "dose1" }.count, 1)
        }
    }

    func testVerifiedMarkerAloneNeverPermitsCreation() throws {
        try fixture { dir, archive in
            let live = dir.appendingPathComponent("live")
            let store = seed(live, old)
            store.restoreFaultInjector = { if $0 == .removeMarker { throw Fault.stop } }
            XCTAssertThrowsError(try store.restoreEncryptedBackup(from: archive, passphrase: key))
            try FileManager.default.removeItem(at: live)
            let restart = EventStorage(dbPath: live.path)
            XCTAssertTrue(restart.restoreRecoveryRequired)
            XCTAssertNil(restart.db)
            XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: live.path + ".restore-pending"))
        }
    }
}
