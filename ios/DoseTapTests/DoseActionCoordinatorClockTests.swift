import Foundation
import XCTest
@testable import DoseTap
import DoseCore

private final class MutableDateProvider: DateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var currentDate: Date
    private var readCountValue = 0

    init(_ date: Date) {
        currentDate = date
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        readCountValue += 1
        return currentDate
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        currentDate = currentDate.addingTimeInterval(interval)
    }

    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return readCountValue
    }

    // Alarm reconciliation reads the same time without counting as another
    // decision-time sample by the coordinator.
    var alarmTime: Date {
        lock.lock()
        defer { lock.unlock() }
        return currentDate
    }
}

@MainActor
final class DoseActionCoordinatorClockTests: XCTestCase {
    func testHistorySaveInvalidatesPendingDoseConsentAndCommitsOnlyReviewedTime() async throws {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let token)) = await coordinator.takeDose2() else {
            return XCTFail("Expected ordinary confirmation")
        }
        let review = try repository.historySnapshot(sessionDate: repository.activeSessionDate!)
        let occurrence = dose1Time.addingTimeInterval(100 * 60)
        let result = await coordinator.saveHistoryDoseChange(
            HistoryDoseChange(eventType: "dose2", timestamp: occurrence, reason: "Entered afterward"),
            review: review, confirmed: true, warningConfirmed: true)
        guard case .success = result else { return XCTFail("Expected saved history: \(result)") }
        XCTAssertEqual(repository.dose2Time, occurrence)
        guard case .blocked = await coordinator.confirmDose2(token) else { return XCTFail("Old consent must be invalid") }
        XCTAssertEqual(repository.dose2Time, occurrence)
        XCTAssertFalse(storage.fetchDoseEvents(sessionId: review.sessionId, sessionDate: review.sessionDate).contains { $0.eventType == "extra_dose" })
    }
    private let dose1Time = Date(timeIntervalSince1970: 1_800_000_000)
    private var storage: EventStorage!
    private var repository: SessionRepository!
    private var core: DoseTapCore!
    private var dateProvider: MutableDateProvider!
    private var coordinator: DoseActionCoordinator!
    private let wakeAlarm = SystemDoseAlarmTests.Native()
    private var previousSoundEnabled = true
    private var previousReminderEnabled = true
    private var previousSchedule: (prep: Int, wake: Int, cutoff: Int)!

    private func makeCoordinator(for repo: SessionRepository, clock: MutableDateProvider) throws -> DoseActionCoordinator {
        // AlarmKit can request permission even when local notifications are off.
        // Keep both delivery paths and their persisted state local to this test.
        let domain = "DoseActionCoordinatorClockTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let alarms = AlarmService(
            notificationClient: SystemDoseAlarmTests.Notifications(),
            defaults: defaults,
            nowProvider: { clock.alarmTime },
            timeZoneProvider: { TimeZone(secondsFromGMT: 0)! },
            configurationProvider: {
                var config = AlarmConfiguration.current
                config.notificationsEnabled = false
                return config
            },
            systemWakeAlarm: wakeAlarm,
            activeSessionIDProvider: { repo.activeSessionId },
            repositoryProvider: { repo }
        )
        return DoseActionCoordinator(core: core, alarmService: alarms, dateProvider: clock, sessionRepo: repo)
    }

    override func setUp() async throws {
        let settings = UserSettingsManager.shared
        previousSchedule = (settings.prepTimeMinutes, settings.wakeTimeMinutes, settings.missedCheckInCutoffHours)
        settings.prepTimeMinutes = 18 * 60
        settings.wakeTimeMinutes = 7 * 60
        settings.missedCheckInCutoffHours = 4
        let beforeWindow = dose1Time.addingTimeInterval(150 * 60 - 30)
        let repositoryNow = beforeWindow

        storage = EventStorage.inMemory()
        repository = SessionRepository(
            storage: storage,
            notificationScheduler: FakeNotificationScheduler(),
            clock: { repositoryNow },
            timeZoneProvider: { TimeZone(secondsFromGMT: 0)! }
        )
        repository.setDose1Time(dose1Time)

        core = DoseTapCore()
        core.setSessionRepository(repository)
        dateProvider = MutableDateProvider(beforeWindow)
        previousReminderEnabled = settings.dose2ReminderEnabled
        previousSoundEnabled = settings.soundEnabled
        settings.soundEnabled = false
        coordinator = try makeCoordinator(for: repository, clock: dateProvider)
    }

    override func tearDown() async throws {
        UserSettingsManager.shared.soundEnabled = previousSoundEnabled
        UserSettingsManager.shared.dose2ReminderEnabled = previousReminderEnabled
        repository?.clearTonight()
        let settings = UserSettingsManager.shared
        settings.prepTimeMinutes = previousSchedule.prep
        settings.wakeTimeMinutes = previousSchedule.wake
        settings.missedCheckInCutoffHours = previousSchedule.cutoff
        coordinator = nil
        core = nil
        repository = nil
        storage = nil
        dateProvider = nil
    }

    func testAdvancingClock_reclassifiesBoundaryAndPersistsOneCapturedInstant() async {
        let earlyResult = await coordinator.takeDose2()

        XCTAssertEqual(earlyResult, .needsConfirm(.earlyDose(minutesRemaining: 1)))
        XCTAssertNil(repository.dose2Time)
        XCTAssertEqual(dateProvider.readCount, 1, "One action must capture the clock exactly once")

        dateProvider.advance(by: 30)
        let windowOpen = dose1Time.addingTimeInterval(150 * 60)
        let allowedResult = await requestAndConfirmDose2()

        XCTAssertEqual(allowedResult, .success(message: "Dose 2 recorded. Dose reminders cancelled."))
        XCTAssertEqual(repository.dose2Time, windowOpen)
        XCTAssertEqual(dateProvider.readCount, 3, "Request and confirmation each use one fresh clock snapshot")
    }

    func testUnconfirmedDose2ActionsNeverPersistAcrossEntrySurfaces() async {
        dateProvider.advance(by: 30)
        for surface: RegistrationSurface in [.tonightButton, .sessionDetail, .deepLink, .flic, .historyButton, .notificationAction, .watch] {
            let result = await coordinator.takeDose2(surface: surface)
            guard case .needsConfirm = result else {
                XCTFail("An initial \(surface.rawValue) request must require confirmation: \(result)")
                continue
            }
            XCTAssertNil(repository.dose2Time, "Opening confirmation must not record a dose")
        }
        XCTAssertNil(storage.loadCurrentSessionState().dose2Time)
        let events = storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: repository.activeSessionDate!)
        XCTAssertFalse(events.contains { $0.eventType == "dose2" || $0.eventType == "extra_dose" })
    }

    func testEarlyOverrideRetainsItsExistingExplicitHoldConfirmation() async {
        let initial = await coordinator.takeDose2()
        XCTAssertEqual(initial, .needsConfirm(.earlyDose(minutesRemaining: 1)))
        XCTAssertNil(repository.dose2Time)
        // The existing warning + three-second hold has already collected
        // explicit consent; it must not end in an unhandled new prompt.
        let confirmed = await coordinator.takeDose2(override: .earlyConfirmed)
        XCTAssertEqual(confirmed, .success(message: "Dose 2 (Early) recorded. Dose reminders cancelled."))
        XCTAssertNotNil(repository.dose2Time)
    }

    func testRepositoryNilDose2DoesNotFallBackToAnotherCoreProjection() async {
        let otherStorage = EventStorage.inMemory()
        let otherRepository = SessionRepository(storage: otherStorage, notificationScheduler: FakeNotificationScheduler(), clock: { self.dose1Time.addingTimeInterval(160 * 60) }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertTrue(otherRepository.setDose1Time(dose1Time).isCommitted)
        XCTAssertTrue(otherRepository.setDose2Time(dose1Time.addingTimeInterval(155 * 60)).isCommitted)
        core.setSessionRepository(otherRepository)
        dateProvider.advance(by: 30)
        let result = await requestAndConfirmDose2()
        XCTAssertEqual(result, .success(message: "Dose 2 recorded. Dose reminders cancelled."))
        XCTAssertNotNil(repository.dose2Time)
        XCTAssertEqual(storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: repository.activeSessionDate!).filter { $0.eventType == "dose2" }.count, 1)
    }

    func testWorkWarningAcknowledgementAndDatedExceptionAreSeparateMutations() async throws {
        let previousTarget = UserSettingsManager.shared.targetIntervalMinutes
        UserSettingsManager.shared.targetIntervalMinutes = 165
        defer { UserSettingsManager.shared.targetIntervalMinutes = previousTarget }
        let plan = WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), wakeMinutes: 420, target: .doseTarget)
        XCTAssertTrue(repository.saveWorkWakeSchedule(plan).isCommitted)
        dateProvider.advance(by: 30 * 60)
        let response = await coordinator.takeDose2()
        guard case .needsConfirm(.workWake(let warning)) = response else { return XCTFail("Expected work warning: \(response)") }
        XCTAssertNil(repository.dose2Time)
        let persisted = try repository.workWakeSchedule()
        XCTAssertTrue(repository.changeWorkWakeDate(warning, isWorking: false).isCommitted)
        XCTAssertNil(repository.dose2Time, "A dated schedule change is not a medication event")
        XCTAssertEqual(try repository.workWakeSchedule().workingWeekdays, persisted.workingWeekdays)
        XCTAssertEqual(try repository.workWakeSchedule().exceptions[warning.wakeDate]?.isWorking, false)
        let recorded = await requestAndConfirmDose2()
        XCTAssertEqual(recorded, .success(message: "Dose 2 recorded. Dose reminders cancelled."))
    }

    func testContinueCommitsAcknowledgementWithDoseAndRejectsStaleSchedule() async throws {
        let previousTarget = UserSettingsManager.shared.targetIntervalMinutes
        UserSettingsManager.shared.targetIntervalMinutes = 165
        defer { UserSettingsManager.shared.targetIntervalMinutes = previousTarget }
        var plan = WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), wakeMinutes: 420, target: .doseTarget)
        XCTAssertTrue(repository.saveWorkWakeSchedule(plan).isCommitted)
        dateProvider.advance(by: 30 * 60)
        guard case .needsConfirm(.workWake(let old)) = await coordinator.takeDose2() else { return XCTFail("Expected warning") }
        plan = try repository.workWakeSchedule()
        plan.wakeMinutes = 450
        XCTAssertTrue(repository.saveWorkWakeSchedule(plan).isCommitted)
        guard case .needsConfirm(.workWake(let current)) = await coordinator.takeDose2(acknowledgedWorkWarning: old) else { return XCTFail("Stale acknowledgement must be rejected") }
        XCTAssertNil(repository.dose2Time)
        let result = await requestAndConfirmDose2(acknowledgedWorkWarning: current)
        XCTAssertEqual(result, .success(message: "Dose 2 recorded. Dose reminders cancelled."))
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: repository.activeSessionDate!).first { $0.eventType == "dose2" })
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(event.metadata).utf8)) as? [String: Any])
        XCTAssertNotNil(metadata["work_warning_acknowledgement"])
    }

    func testInlineWorkAdvisoryNeedsExplicitRecordAndOnlyAppliesToSelectedTime() async throws {
        let prior = UserSettingsManager.shared.targetIntervalMinutes
        UserSettingsManager.shared.targetIntervalMinutes = 165
        defer { UserSettingsManager.shared.targetIntervalMinutes = prior }
        XCTAssertTrue(repository.saveWorkWakeSchedule(WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), target: .doseTarget)).isCommitted)
        dateProvider.advance(by: 30 * 60)
        guard case .needsConfirm(.dose2Record(let review)) = await coordinator.reviewDose2OnTonight() else { return XCTFail("Expected a single review") }
        XCTAssertNotNil(review.workWarning)
        XCTAssertNil(repository.dose2Time)
        let earlier = dose1Time.addingTimeInterval(155 * 60)
        guard case .success = await coordinator.confirmDose2(review, occurrence: earlier) else { return XCTFail("Earlier record") }
        let date = try XCTUnwrap(repository.activeSessionDate)
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: date).first { $0.eventType == "dose2" })
        XCTAssertEqual(event.timestamp, earlier)
        XCTAssertFalse(event.metadata?.contains("work_warning_acknowledgement") == true)
    }

    func testRetrospectiveWorkWarningPreservesOccurrenceAndRequiresSeparateConfirmation() async throws {
        let previousTarget = UserSettingsManager.shared.targetIntervalMinutes
        UserSettingsManager.shared.targetIntervalMinutes = 165
        defer { UserSettingsManager.shared.targetIntervalMinutes = previousTarget }
        XCTAssertTrue(repository.saveWorkWakeSchedule(WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), target: .doseTarget)).isCommitted)
        dateProvider.advance(by: 180 * 60)
        let occurrence = dose1Time.addingTimeInterval(250 * 60)
        guard case .needsConfirm = await coordinator.recordDose2Occurrence(at: occurrence) else { return XCTFail("Timing confirmation must remain required") }
        guard case .needsConfirm(.workWake(let warning)) = await coordinator.recordDose2Occurrence(at: occurrence, warningConfirmed: true) else { return XCTFail("Expected work warning for the actual late occurrence") }
        XCTAssertNil(repository.dose2Time)
        let result = await coordinator.recordDose2Occurrence(at: occurrence, warningConfirmed: true, acknowledgedWorkWarning: warning)
        guard case .success = result else { return XCTFail("Expected committed historical occurrence: \(result)") }
        XCTAssertEqual(repository.dose2Time, occurrence)
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: repository.activeSessionDate!).first { $0.eventType == "dose2" })
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(event.metadata).utf8)) as? [String: Any])
        XCTAssertEqual(metadata["entry_mode"] as? String, "retrospective")
        XCTAssertNotNil(metadata["work_warning_acknowledgement"])
    }

    func testTwoMinutesEarlyUsesOneRetrospectiveRecordAfterHold() async throws {
        dateProvider.advance(by: -90)
        XCTAssertEqual(dateProvider.now().timeIntervalSince(dose1Time), 148 * 60)
        guard case .needsConfirm(.earlyDose) = await coordinator.reviewDose2OnTonight() else {
            return XCTFail("An early entry must show the warning before recording")
        }
        let review = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        XCTAssertNil(repository.dose2Time)
        dateProvider.advance(by: 3)
        let result = await coordinator.confirmBedtimeDose2(review, wakeMethod: .alarm)
        guard case .success = result else { return XCTFail("Early entry failed: \(result)") }
        XCTAssertEqual(repository.dose2Time, dateProvider.now())
        guard case .blocked = await coordinator.confirmBedtimeDose2(review) else { return XCTFail("Replayed hold") }
        let events = storage.fetchDoseEvents(sessionId: review.sessionId, sessionDate: review.sessionDate)
        XCTAssertEqual(events.filter { $0.eventType == "dose2" }.count, 1)
        XCTAssertFalse(events.contains { $0.eventType == "extra_dose" })
        let event = try XCTUnwrap(events.first { $0.eventType == "dose2" })
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(event.metadata).utf8)) as? [String: Any])
        XCTAssertEqual(metadata["entry_mode"] as? String, "retrospective")
        XCTAssertEqual(metadata["is_early"] as? Bool, true)
        XCTAssertNil(metadata["reason"])
        XCTAssertNil(metadata["reason_notes"])
        XCTAssertEqual(try storage.nightOutcomeSnapshot(sessionDate: review.sessionDate).record?.answers.wakeMethod, .alarm)
    }

    func testLateBedtimeNowUsesEndOfHoldAndPreservesUnansweredContext() async throws {
        dateProvider.advance(by: 100 * 60)
        let review = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        XCTAssertNil(repository.dose2Time)
        dateProvider.advance(by: 12)
        let now = dateProvider.now()
        let result = await coordinator.confirmBedtimeDose2(review, wakeMethod: .natural)
        guard case .success = result else { return XCTFail("Expected late log: \(result)") }
        XCTAssertEqual(repository.dose2Time, now)
        let date = try XCTUnwrap(repository.activeSessionDate)
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: review.sessionId, sessionDate: date).first { $0.eventType == "dose2" })
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(event.metadata).utf8)) as? [String: Any])
        XCTAssertEqual(metadata["entry_mode"] as? String, "retrospective")
        XCTAssertEqual(metadata["is_late"] as? Bool, true)
        XCTAssertNil(metadata["reason"])
        XCTAssertNil(metadata["reason_notes"])
        XCTAssertEqual(try storage.nightOutcomeSnapshot(sessionDate: date).record?.answers.wakeMethod, .natural)
        guard case .blocked = await coordinator.confirmBedtimeDose2(review) else { return XCTFail("No replay") }
    }

    func testBedtimeEarlierPreservesOccurrenceAndWorkAcknowledgement() async throws {
        XCTAssertTrue(repository.saveWorkWakeSchedule(WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), target: .doseTarget)).isCommitted)
        dateProvider.advance(by: 180 * 60)
        let review = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        let earlier = dose1Time.addingTimeInterval(250 * 60)
        let warning = try XCTUnwrap(review.warning(at: earlier))
        let saved = await coordinator.confirmBedtimeDose2(review, occurrence: earlier, wakeMethod: .alarm, warning: warning)
        guard case .success = saved else { return XCTFail("Expected previously taken record: \(saved)") }
        XCTAssertEqual(repository.dose2Time, earlier)
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: review.sessionId, sessionDate: review.sessionDate).first { $0.eventType == "dose2" })
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(event.metadata).utf8)) as? [String: Any])
        XCTAssertNotNil(metadata["work_warning_acknowledgement"])
        XCTAssertEqual(try storage.nightOutcomeSnapshot(sessionDate: review.sessionDate).record?.answers.wakeMethod, .alarm)
    }

    func testBedtimeReviewCannotAuthorizeChangedScheduleOrOutcome() async throws {
        dateProvider.advance(by: 160 * 60)
        let review = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        XCTAssertTrue(repository.saveWorkWakeSchedule(WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), target: .doseTarget)).isCommitted)
        guard case .blocked = await coordinator.confirmBedtimeDose2(review) else { return XCTFail("Recheck newly required work notice") }
        let changed = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        XCTAssertTrue(repository.skipDose2().isCommitted)
        guard case .blocked = await coordinator.confirmBedtimeDose2(changed) else { return XCTFail("Skip changed during review") }
        XCTAssertNil(repository.dose2Time)
        XCTAssertTrue(repository.dose2Skipped)
    }

    func testBedtimeReviewBlocksStaleEarlyAndInvalidEarlierTimes() async throws {
        for invalid in [dose1Time, dose1Time.addingTimeInterval(-1), dateProvider.now().addingTimeInterval(60)] {
            let review = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
            guard case .blocked = await coordinator.confirmBedtimeDose2(review, occurrence: invalid) else { return XCTFail("Invalid time") }
        }
        let review = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        XCTAssertTrue(coordinator.isBedtimeReviewActive(review))
        coordinator.cancelDose2Confirmation()
        XCTAssertFalse(coordinator.isBedtimeReviewActive(review))
        guard case .blocked = await coordinator.confirmBedtimeDose2(review) else { return XCTFail("Backgrounded") }
        let crossed = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        dateProvider.advance(by: 30)
        guard case .blocked = await coordinator.confirmBedtimeDose2(crossed) else { return XCTFail("Window opened") }
        XCTAssertNil(repository.dose2Time)
    }

    func testBedtimeSkipRequiresSameSessionAndDoesNotInventAReasonOrDose() async throws {
        dateProvider.advance(by: 60)
        let old = try XCTUnwrap(coordinator.prepareBedtimeDose2Review(skipOnly: true))
        repository.clearTonight()
        XCTAssertTrue(repository.setDose1Time(dose1Time).isCommitted)
        guard case .blocked = await coordinator.markBedtimeDose2Missed(old) else { return XCTFail("Replaced session") }
        let review = try XCTUnwrap(coordinator.prepareBedtimeDose2Review(skipOnly: true, surface: .deepLink))
        guard case .success = await coordinator.markBedtimeDose2Missed(review) else { return XCTFail("Skip") }
        XCTAssertTrue(repository.dose2Skipped)
        XCTAssertNil(repository.dose2Time)
        let events = storage.fetchDoseEvents(sessionId: review.sessionId, sessionDate: review.sessionDate)
        XCTAssertFalse(events.contains { $0.eventType == "dose2" || ($0.metadata?.contains("reason") == true) })
        let correction = try XCTUnwrap(coordinator.prepareBedtimeDose2Review())
        XCTAssertTrue(correction.wasSkipped)
        guard case .success = await coordinator.confirmBedtimeDose2(correction, wakeMethod: .alarm) else { return XCTFail("Explicit skip correction") }
        XCTAssertFalse(repository.dose2Skipped)
        XCTAssertNotNil(repository.dose2Time)
    }

    func testClosedWindow_blocksProspectiveDose2_withoutWritingOutcome() async {
        dateProvider.advance(by: 150 * 60 + 30)

        let result = await coordinator.takeDose2(surface: .deepLink)

        XCTAssertEqual(
            result,
            .blocked(reason: "The Dose 2 window has ended. Record a dose that already occurred, or mark it missed.")
        )
        XCTAssertNil(repository.dose2Time)
        XCTAssertFalse(repository.dose2Skipped)
        XCTAssertEqual(dateProvider.readCount, 1, "The decision must use one captured instant")
    }

    func testRapidConfirmedDose2Submissions_createOneDoseAndNoUnconfirmedExtra() async {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected explicit record confirmation")
        }

        async let tonightResult = coordinator.confirmDose2(confirmation)
        async let deepLinkResult = coordinator.confirmDose2(confirmation)
        let results = await [tonightResult, deepLinkResult]

        XCTAssertEqual(
            results.filter { result in
                if case .success = result { return true }
                return false
            }.count,
            1,
            "Exactly one ordinary submission may commit."
        )

        let sessionId = repository.activeSessionId
        let sessionDate = repository.activeSessionDate ?? ""
        let events = storage.fetchDoseEvents(sessionId: sessionId, sessionDate: sessionDate)
        XCTAssertEqual(events.filter { $0.eventType == "dose2" }.count, 1)
        XCTAssertFalse(
            events.contains { $0.eventType == "extra_dose" },
            "An interleaved ordinary submission must never be promoted to an extra dose."
        )
    }

    func testRetrospectiveOutsideWindowOccurrence_requiresWarningThenPersistsActualTimeAndAuditMetadata() async throws {
        let decisionTime = dose1Time.addingTimeInterval(300 * 60)
        let occurrenceTime = dose1Time.addingTimeInterval(270 * 60)
        dateProvider.advance(by: decisionTime.timeIntervalSince(dateProvider.now()))
        let readsBeforeActions = dateProvider.readCount

        let unconfirmed = await coordinator.recordDose2Occurrence(
            at: occurrenceTime,
            surface: .sessionDetail
        )
        XCTAssertEqual(unconfirmed, .needsConfirm(.outsideWindowOccurrence))
        XCTAssertNil(repository.dose2Time)

        let confirmed = await coordinator.recordDose2Occurrence(
            at: occurrenceTime,
            warningConfirmed: true,
            reason: "schedule_disruption",
            reasonNotes: "Recorded after waking.",
            surface: .sessionDetail
        )

        XCTAssertEqual(confirmed, .success(message: "Dose 2 (Late, Recorded Later) recorded. Dose reminders cancelled."))
        XCTAssertEqual(repository.dose2Time, occurrenceTime)
        XCTAssertFalse(repository.dose2Skipped)
        XCTAssertEqual(
            dateProvider.readCount - readsBeforeActions,
            2,
            "Each retrospective action must capture the decision clock exactly once"
        )

        let sessionId = try XCTUnwrap(repository.activeSessionId)
        let sessionDate = try XCTUnwrap(repository.activeSessionDate)
        let event = try XCTUnwrap(
            storage.fetchDoseEvents(sessionId: sessionId, sessionDate: sessionDate)
                .first { $0.eventType == "dose2" }
        )
        XCTAssertEqual(event.timestamp, occurrenceTime)

        let metadataData = try XCTUnwrap(event.metadata?.data(using: .utf8))
        let metadata = try XCTUnwrap(
            JSONSerialization.jsonObject(with: metadataData) as? [String: Any]
        )
        XCTAssertEqual(metadata["entry_mode"] as? String, DoseEntryMode.retrospective.rawValue)
        XCTAssertEqual(metadata["surface"] as? String, RegistrationSurface.sessionDetail.rawValue)
        let recordedAtString = try XCTUnwrap(metadata["recorded_at_utc"] as? String)
        let recordedAtFormatter = ISO8601DateFormatter()
        recordedAtFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(recordedAtFormatter.date(from: recordedAtString), decisionTime)
        XCTAssertEqual(metadata["is_late"] as? Bool, true)
        XCTAssertEqual(metadata["reason"] as? String, "schedule_disruption")
    }

    func testRetrospectiveOccurrence_rejectsFutureTimestamp() async {
        let futureOccurrence = dose1Time.addingTimeInterval(151 * 60)

        let result = await coordinator.recordDose2Occurrence(
            at: futureOccurrence,
            warningConfirmed: true
        )

        XCTAssertEqual(result, .blocked(reason: "Dose 2 time cannot be in the future"))
        XCTAssertNil(repository.dose2Time)
        XCTAssertFalse(repository.dose2Skipped)
    }

    func testConfirmationCapturesCurrentTimeNotEarlierPromptTime() async throws {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation without a write")
        }
        XCTAssertNil(repository.dose2Time)
        dateProvider.advance(by: 60)
        let result = await coordinator.confirmDose2(confirmation)
        XCTAssertEqual(result, .success(message: "Dose 2 recorded. Dose reminders cancelled."))
        XCTAssertEqual(repository.dose2Time, dose1Time.addingTimeInterval(151 * 60))
    }

    func testConfirmationUsesPersistedDose1PrecisionAfterReload() async {
        XCTAssertTrue(repository.setDose1Time(dose1Time.addingTimeInterval(0.000123)).isCommitted)
        dateProvider.advance(by: 60)
        let result = await requestAndConfirmDose2()
        XCTAssertEqual(result, .success(message: "Dose 2 recorded. Dose reminders cancelled."))
        XCTAssertNotNil(repository.dose2Time, "Real Date values must survive millisecond storage precision without false stale-session rejection")
    }

    func testCancelledOrBackgroundedConfirmationCannotCommit() async {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation")
        }
        coordinator.cancelDose2Confirmation()
        guard case .blocked = await coordinator.confirmDose2(confirmation) else {
            return XCTFail("Cancelled confirmation must fail closed")
        }
        XCTAssertNil(repository.dose2Time)
        repository.reload()
        XCTAssertNil(repository.dose2Time, "No hidden record may appear after reload")
    }

    func testConfirmationCannotBeAppliedToReplacementSession() async {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation")
        }
        repository.clearTonight()
        XCTAssertTrue(repository.setDose1Time(dose1Time).isCommitted)
        guard case .blocked = await coordinator.confirmDose2(confirmation) else {
            return XCTFail("Consent for another session must fail closed")
        }
        XCTAssertNil(repository.dose2Time)
    }

    func testConfirmationRejectsDose1CorrectionInSameSession() async {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation")
        }
        XCTAssertTrue(repository.setDose1Time(dose1Time.addingTimeInterval(-60)).isCommitted)
        guard case .blocked = await coordinator.confirmDose2(confirmation) else {
            return XCTFail("Changed Dose 1 requires a fresh review")
        }
        XCTAssertNil(repository.dose2Time)
    }

    func testConfirmationRechecksClosedWindowWithoutBackdatingOrMarkingMissed() async {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation")
        }
        dateProvider.advance(by: 90 * 60 + 1)
        guard case .blocked = await coordinator.confirmDose2(confirmation) else {
            return XCTFail("An old prompt cannot authorize a later closed-window action")
        }
        XCTAssertNil(repository.dose2Time)
        XCTAssertFalse(repository.dose2Skipped)
    }

    func testConsumedConfirmationCannotBeReplayedAfterUndo() async {
        dateProvider.advance(by: 30)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation")
        }
        let result = await coordinator.confirmDose2(confirmation)
        XCTAssertEqual(result, .success(message: "Dose 2 recorded. Dose reminders cancelled."))
        XCTAssertTrue(repository.clearDose2().isCommitted)
        guard case .blocked = await coordinator.confirmDose2(confirmation) else {
            return XCTFail("Consumed confirmation must never restore an undone dose")
        }
        XCTAssertNil(repository.dose2Time)
    }

    func testDose1EntrySurfacesRequireReviewBeforeWriting() async {
        repository.clearTonight()
        for surface: RegistrationSurface in [.tonightButton, .sessionDetail, .deepLink, .flic, .notificationAction, .watch] {
            guard case .needsConfirm(.dose1Record) = await coordinator.takeDose1(surface: surface) else { return XCTFail("Expected review for \(surface)") }
            XCTAssertNil(repository.dose1Time)
        }
    }

    func testDose1ReviewCancellationAndStaleSessionWriteNothing() async throws {
        repository.clearTonight()
        let token = try XCTUnwrap(coordinator.prepareDose1Review())
        XCTAssertNil(repository.dose1Time)
        coordinator.cancelDose1Review()
        guard case .blocked = await coordinator.confirmDose1(token, targetMinutes: 180) else { return XCTFail("Cancelled review") }
        let next = try XCTUnwrap(coordinator.prepareDose1Review())
        repository.setDose1Time(dateProvider.now())
        guard case .blocked = await coordinator.confirmDose1(next, targetMinutes: 180) else { return XCTFail("Stale review") }
    }

    func testDose1ReviewUsesConfirmationClockAndKeepsUsualPreference() async throws {
        repository.clearTonight()
        let settings = UserSettingsManager.shared, previous = UserSettingsManager.shared.targetIntervalMinutes
        defer { settings.targetIntervalMinutes = previous }
        settings.targetIntervalMinutes = 165
        let token = try XCTUnwrap(coordinator.prepareDose1Review())
        dateProvider.advance(by: 60)
        let confirmed = dateProvider.now()
        _ = await coordinator.confirmDose1(token, targetMinutes: 210)
        XCTAssertEqual(repository.dose1Time, confirmed)
        XCTAssertEqual(settings.targetIntervalMinutes, 165)
        XCTAssertEqual(coordinator.alarmService.targetWakeTime, confirmed.addingTimeInterval(210 * 60))
        guard case .blocked = await coordinator.confirmDose1(token, targetMinutes: 210) else { return XCTFail("Single use") }
        let events = storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: repository.activeSessionDate!)
        XCTAssertEqual(events.filter { $0.eventType == "dose1" }.count, 1)
    }

    func testDose1TonightTargetSurvivesReloadAndControlsWorkAdvisory() async throws {
        let settings = UserSettingsManager.shared, previous = UserSettingsManager.shared.targetIntervalMinutes
        defer { settings.targetIntervalMinutes = previous }
        dateProvider.advance(by: 31 * 60)
        for (usual, tonight, expectsWarning) in [(165, 225, false), (225, 165, true)] {
            repository.clearTonight()
            settings.targetIntervalMinutes = usual
            _ = await coordinator.confirmDose1(try XCTUnwrap(coordinator.prepareDose1Review()), occurrence: dose1Time, targetMinutes: tonight)
            repository.reload()
            var plan = WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), target: .doseTarget)
            plan.revision = try repository.workWakeSchedule().revision
            XCTAssertTrue(repository.saveWorkWakeSchedule(plan).isCommitted)
            XCTAssertEqual(repository.activeDoseTargetMinutes, tonight)
            let result = await coordinator.takeDose2()
            if expectsWarning {
                guard case .needsConfirm(.workWake) = result else { return XCTFail("Tonight's earlier target requires its advisory: \(result)") }
            } else {
                guard case .needsConfirm(.dose2Record) = result else { return XCTFail("The later tonight target must not inherit the usual deadline: \(result)") }
            }
            XCTAssertEqual(settings.targetIntervalMinutes, usual)
        }
    }

    func testDose1EarlierThanPrepIsRejectedBeforeWriteAndBoundaryRemainsActive() async throws {
        repository.clearTonight()
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T21:00:00Z"))
        let settings = UserSettingsManager.shared
        settings.prepTimeMinutes = 20 * 60
        repository = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        core.setSessionRepository(repository)
        dateProvider = MutableDateProvider(now)
        coordinator = try makeCoordinator(for: repository, clock: dateProvider)
        let token = try XCTUnwrap(coordinator.prepareDose1Review())
        let beforePrep = now.addingTimeInterval(-2 * 3600)
        guard case .blocked = await coordinator.confirmDose1(token, occurrence: beforePrep, targetMinutes: 180) else {
            return XCTFail("A time that immediately rolls over must require History before writing")
        }
        XCTAssertNil(repository.dose1Time)
        XCTAssertTrue(storage.fetchDoseEvents(sessionId: nil, sessionDate: "2026-09-11").isEmpty)
        let corrected = try XCTUnwrap(coordinator.prepareDose1Review())
        let atPrep = now.addingTimeInterval(-3600)
        _ = await coordinator.confirmDose1(corrected, occurrence: atPrep, targetMinutes: 180)
        repository.reload()
        XCTAssertEqual(repository.dose1Time, atPrep)
        XCTAssertNotNil(repository.activeSessionId)
    }

    func testDose1EarlierOccurrencePastCheckInCutoffRequiresHistory() throws {
        repository.clearTonight()
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-12T14:00:00Z"))
        let earlier = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-11T21:00:00Z"))
        repository = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler(),
            clock: { now }, timeZoneProvider: { TimeZone(secondsFromGMT: 0)! })
        XCTAssertFalse(repository.dose1OccurrenceIsInCurrentNight(earlier), "Same date key must not bypass the missed-check-in cutoff")
        XCTAssertTrue(repository.dose1OccurrenceIsInCurrentNight(now))
    }

    func testDose1EarlierOccurrencePreservesRecordedTimeAndRejectsInvalidInput() async throws {
        repository.clearTonight()
        for (time, target) in [(dateProvider.now().addingTimeInterval(1), 180), (dose1Time.addingTimeInterval(-86400), 180), (dose1Time, 151)] {
            let token = try XCTUnwrap(coordinator.prepareDose1Review())
            guard case .blocked = await coordinator.confirmDose1(token, occurrence: time, targetMinutes: target) else { return XCTFail("Invalid review") }
            XCTAssertNil(repository.dose1Time)
        }
        let settings = UserSettingsManager.shared, previous = UserSettingsManager.shared.targetIntervalMinutes
        defer { settings.targetIntervalMinutes = previous }
        let token = try XCTUnwrap(coordinator.prepareDose1Review())
        let result = await coordinator.confirmDose1(token, occurrence: dose1Time, targetMinutes: 195, remember: true)
        guard case .success = result else { return XCTFail("Expected a verified wake alarm: \(result)") }
        XCTAssertEqual(wakeAlarm.target, dose1Time.addingTimeInterval(195 * 60))
        XCTAssertEqual(repository.dose1Time, dose1Time)
        XCTAssertEqual(settings.targetIntervalMinutes, 195)
        let event = try XCTUnwrap(storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: repository.activeSessionDate!).first { $0.eventType == "dose1" })
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(event.metadata).utf8)) as? [String: Any])
        XCTAssertEqual(metadata["reminder_interval_minutes"] as? Int, 195)
        XCTAssertNotNil(metadata["recorded_at_utc"])
        XCTAssertEqual(coordinator.savedDose1Review?.recordedAt, dateProvider.now())
        XCTAssertEqual(coordinator.savedDose1Review?.occurrence, dose1Time)
        XCTAssertEqual(event.timestamp, dose1Time)
    }

    func testDose1FailedWriteLeavesPreferenceAndDoseUntouchedThenRetriesSameOccurrence() async throws {
        repository.clearTonight()
        let settings = UserSettingsManager.shared, previous = UserSettingsManager.shared.targetIntervalMinutes
        defer { settings.targetIntervalMinutes = previous }
        settings.targetIntervalMinutes = 165
        let token = try XCTUnwrap(coordinator.prepareDose1Review(surface: .deepLink))
        storage.medicationFaultInjector = { $0 == .insert ? MedicationStorageInjectedFailure(code: .diskFull, sqliteCode: 13, detail: "Injected") : nil }
        guard case .retryRequired = await coordinator.confirmDose1(token, occurrence: dose1Time, targetMinutes: 225, remember: true) else { return XCTFail("Expected save failure") }
        XCTAssertNil(repository.dose1Time)
        XCTAssertEqual(settings.targetIntervalMinutes, 165)
        storage.medicationFaultInjector = nil
        let retry = try XCTUnwrap(coordinator.prepareDose1ReviewForRetry(token))
        _ = await coordinator.confirmDose1(retry, occurrence: dose1Time, targetMinutes: 225, remember: true)
        XCTAssertEqual(repository.dose1Time, dose1Time)
        XCTAssertEqual(settings.targetIntervalMinutes, 225)
        let session = try XCTUnwrap(repository.activeSessionId)
        let dose = try XCTUnwrap(storage.fetchDoseEvents(sessionId: session, sessionDate: repository.activeSessionDate!).first { $0.eventType == "dose1" })
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(dose.metadata).utf8)) as? [String: Any])
        XCTAssertEqual(metadata["source"] as? String, RegistrationSurface.deepLink.rawValue)
        let count = storage.fetchDoseEvents(sessionId: session, sessionDate: repository.activeSessionDate!).count
        _ = await coordinator.retryDose1Alarm(sessionId: session, dose1: dose1Time, targetMinutes: 225)
        XCTAssertEqual(storage.fetchDoseEvents(sessionId: session, sessionDate: repository.activeSessionDate!).count, count)
        repository.setDose2Time(dateProvider.now(), isEarly: false, isExtraDose: false)
        guard case .blocked = await coordinator.retryDose1Alarm(sessionId: session, dose1: dose1Time, targetMinutes: 225) else { return XCTFail("Completed dose must block alarm retry") }
    }


    func testInWindowEarlierTimeErrorPreservesChallengeBlocksHoldBypassAndAllowsNowOrHoldHandoff() async throws {
        // 155 minutes after Dose 1: inside the 150-240m window.
        dateProvider.advance(by: 5 * 60 + 30)
        let now = dateProvider.now()
        let early145 = dose1Time.addingTimeInterval(145 * 60)
        let inWindow150 = dose1Time.addingTimeInterval(150 * 60)

        XCTAssertEqual(
            Dose2RecordConfirmationSheet.validateEarlierOccurrence(early145, dose1Time: dose1Time, now: now),
            .outsideWindow(.early, early145)
        )
        XCTAssertEqual(
            Dose2RecordConfirmationSheet.validateEarlierOccurrence(inWindow150, dose1Time: dose1Time, now: now),
            .valid
        )
        if case .invalidBounds = Dose2RecordConfirmationSheet.validateEarlierOccurrence(dose1Time, dose1Time: dose1Time, now: now) {
        } else {
            XCTFail("Time equal to Dose 1 must fail bounds validation")
        }
        if case .invalidBounds = Dose2RecordConfirmationSheet.validateEarlierOccurrence(now.addingTimeInterval(60), dose1Time: dose1Time, now: now) {
        } else {
            XCTFail("Future time must fail bounds validation")
        }

        // 155m -> 145m (10m ago) -> Now: blocks early write, never bypasses 3s hold, keeps challenge valid.
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected ordinary in-window confirmation")
        }
        XCTAssertTrue(coordinator.isDose2ConfirmationActive(confirmation))
        guard case .blocked = await coordinator.confirmDose2(confirmation, occurrence: early145) else {
            return XCTFail("In-window confirmation must never save an outside-window occurrence")
        }
        XCTAssertNil(repository.dose2Time)
        XCTAssertTrue(coordinator.isDose2ConfirmationActive(confirmation), "Correctable earlier-time error must not silently expire the active challenge")

        // Switching to Now commits one eligible record and consumes single-use consent.
        guard case .success = await coordinator.confirmDose2(confirmation, occurrence: nil) else {
            return XCTFail("Switching back to Now should succeed with the still-active confirmation")
        }
        XCTAssertEqual(repository.dose2Time, now)
        XCTAssertFalse(coordinator.isDose2ConfirmationActive(confirmation))
        let dose2Events = storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: try XCTUnwrap(repository.activeSessionDate))
            .filter { $0.eventType == "dose2" }
        XCTAssertEqual(dose2Events.count, 1)

        // Replay / double-tap after consumption must fail closed with zero extra writes.
        guard case .blocked = await coordinator.confirmDose2(confirmation, occurrence: nil) else {
            return XCTFail("Consumed confirmation must not replay")
        }
        XCTAssertEqual(
            storage.fetchDoseEvents(sessionId: repository.activeSessionId, sessionDate: try XCTUnwrap(repository.activeSessionDate))
                .filter { $0.eventType == "dose2" || $0.eventType == "extra_dose" }.count,
            1
        )
    }

    func testInWindowOutsideTimeHandoffRequiresHoldReviewAndInvalidatesOrdinaryToken() async throws {
        dateProvider.advance(by: 5 * 60 + 30) // 155m
        let early145 = dose1Time.addingTimeInterval(145 * 60)
        guard case .needsConfirm(.dose2Record(let confirmation)) = await coordinator.takeDose2() else {
            return XCTFail("Expected ordinary confirmation")
        }
        let holdReview = try XCTUnwrap(coordinator.transitionToOutsideWindowReview(from: confirmation, occurrence: early145, wakeMethod: .natural))
        XCTAssertFalse(coordinator.isDose2ConfirmationActive(confirmation))
        XCTAssertEqual(holdReview.initialEarlier, early145)
        XCTAssertEqual(holdReview.initialWake, .natural)
        guard case .blocked = await coordinator.confirmDose2(confirmation, occurrence: nil) else {
            return XCTFail("Old ordinary token must be invalid after handoff")
        }
        XCTAssertNil(repository.dose2Time)

        guard case .success = await coordinator.confirmBedtimeDose2(holdReview, occurrence: holdReview.initialEarlier, wakeMethod: .natural) else {
            return XCTFail("3-second hold review should commit retrospective early Dose 2")
        }
        XCTAssertEqual(repository.dose2Time, early145)
        let event = try XCTUnwrap(
            storage.fetchDoseEvents(sessionId: holdReview.sessionId, sessionDate: holdReview.sessionDate)
                .first { $0.eventType == "dose2" }
        )
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(event.metadata).utf8)) as? [String: Any])
        XCTAssertEqual(metadata["is_early"] as? Bool, true)
        XCTAssertEqual(metadata["entry_mode"] as? String, DoseEntryMode.retrospective.rawValue)
        guard case .blocked = await coordinator.confirmBedtimeDose2(holdReview, occurrence: early145) else {
            return XCTFail("Hold review must be single-use")
        }
    }

    func testInWindowConfirmationExpiresOnChangedSessionOrClosedWindowDuringEarlierError() async throws {
        dateProvider.advance(by: 5 * 60 + 30) // 155m
        let early145 = dose1Time.addingTimeInterval(145 * 60)

        guard case .needsConfirm(.dose2Record(let staleSessionToken)) = await coordinator.takeDose2() else {
            return XCTFail("Expected confirmation")
        }
        repository.clearTonight()
        XCTAssertTrue(repository.setDose1Time(dose1Time).isCommitted)
        guard case .blocked = await coordinator.confirmDose2(staleSessionToken, occurrence: early145) else {
            return XCTFail("Changed session must reject confirmation")
        }
        XCTAssertFalse(coordinator.isDose2ConfirmationActive(staleSessionToken))
        XCTAssertNil(coordinator.transitionToOutsideWindowReview(from: staleSessionToken, occurrence: early145))
        XCTAssertNil(repository.dose2Time)

        guard case .needsConfirm(.dose2Record(let expiredWindowToken)) = await coordinator.takeDose2() else {
            return XCTFail("Expected fresh confirmation")
        }
        dateProvider.advance(by: 90 * 60) // 245m -> window closed
        guard case .blocked = await coordinator.confirmDose2(expiredWindowToken, occurrence: early145) else {
            return XCTFail("Closed window must invalidate ordinary confirmation")
        }
        XCTAssertFalse(coordinator.isDose2ConfirmationActive(expiredWindowToken))
        XCTAssertNil(repository.dose2Time)
    }

    private func requestAndConfirmDose2(acknowledgedWorkWarning: WorkWakeWarning? = nil) async -> DoseActionCoordinator.ActionResult {
        let response = await coordinator.takeDose2(acknowledgedWorkWarning: acknowledgedWorkWarning)
        guard case .needsConfirm(.dose2Record(let confirmation)) = response else {
            XCTFail("Expected a separate record confirmation: \(response)")
            return response
        }
        XCTAssertNil(repository.dose2Time)
        return await coordinator.confirmDose2(confirmation)
    }
}
