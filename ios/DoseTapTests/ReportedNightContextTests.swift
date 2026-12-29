import XCTest
import SQLite3
import DoseCore
@testable import DoseTap

@MainActor
final class MorningWorkPlanTests: XCTestCase {
    private let date = "2026-12-28" // Monday sleep, Tuesday shift.
    private let id = "fictional-monday"

    private func makePlan() -> WorkWakeSchedule {
        var value = WorkWakeSchedule(timeZoneIdentifier: "America/New_York", workingWeekdays: [3, 4])
        value.useForMorningCheckIn = true
        value.shiftHours = [3: .init(startMinutes: 1140, endMinutes: 420)]
        return value
    }

    func testWeeklyPlanRoundTripsAsPlanWithoutReportingAttendanceSafetyOrSymptoms() throws {
        let storage = EventStorage.inMemory()
        storage.startSession(sessionId: id, sessionDate: date, start: Date(timeIntervalSince1970: 1798502400))
        let repo = SessionRepository(storage: storage)
        XCTAssertTrue(repo.saveWorkWakeSchedule(makePlan()).isCommitted)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        XCTAssertEqual(model.nightType, .transitionIntoWorkBlock)
        XCTAssertFalse(model.firstNightOffAfterWorkBlock)
        XCTAssertEqual(model.nextDayDemand, .shift12h)
        XCTAssertEqual(model.morningWorkPlan?.wakeDate, "2026-12-29")
        XCTAssertFalse(model.trackShiftWindow)
        XCTAssertFalse(model.hasWorkSafetyContext)
        XCTAssertEqual(model.wakeType, .unsure)
        XCTAssertEqual(model.dose2WakeMethod, .unsure)
        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: date))
        let saved = try XCTUnwrap(storage.fetchStoredMorningCheckIn(sessionKey: id))
        let answers = storage.morningResponsesByQuestionID(saved)
        for key in ["work.shift_start_utc", "work.shift_end_utc", "safety.driving_confidence",
                    "daytime.sleepiness", "night.type", "day_demand.type", "night.first_off_after_work_block"] {
            XCTAssertNil(answers[key], key)
        }
        var changed = try repo.workWakeSchedule()
        changed.workingWeekdays = []
        changed.shiftHours = nil
        XCTAssertTrue(repo.saveWorkWakeSchedule(changed).isCommitted)
        let reopened = MorningCheckInViewModel(sessionId: id, sessionDate: date, existing: saved, repository: repo)
        XCTAssertEqual(reopened.morningWorkPlan, model.morningWorkPlan)
        XCTAssertEqual(reopened.nightType, .transitionIntoWorkBlock)
        XCTAssertEqual(reopened.nextDayDemand, .shift12h)
        XCTAssertTrue(reopened.usingWorkPlan)
    }

    func testOneCheckInOverrideCanBeRestoredOrClearedAndNeverChangesWeek() throws {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage)
        XCTAssertTrue(repo.saveWorkWakeSchedule(makePlan()).isCommitted)
        let original = try repo.workWakeSchedule()
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        model.wakeType = .alarm
        model.selectDayType(.offNight)
        XCTAssertFalse(model.usingWorkPlan)
        XCTAssertEqual(model.nextDayDemand, .unsure)
        model.setFirstOff(true)
        XCTAssertEqual(model.nightType, .transitionOutOfWorkBlock)
        model.setFirstOff(false)
        XCTAssertEqual(model.nightType, .offNight)
        model.selectDemand(.travel)
        let manual = try XCTUnwrap(model.toStoredCheckIn().timingContextJson)
        XCTAssertTrue(manual.contains("off_night"))
        XCTAssertTrue(manual.contains("travel"))
        XCTAssertFalse(manual.contains("checkInWorkPlan"))
        model.applyWorkPlan()
        XCTAssertTrue(model.usingWorkPlan)
        XCTAssertEqual(model.nextDayDemand, .shift12h)
        model.clearWorkChoice()
        let blank = try XCTUnwrap(model.toStoredCheckIn().timingContextJson)
        XCTAssertFalse(blank.contains("checkInWorkPlan"))
        XCTAssertFalse(blank.contains("nightType"))
        XCTAssertFalse(blank.contains("nextDayDemand"))
        XCTAssertEqual(model.wakeType, .alarm)
        XCTAssertEqual(try repo.workWakeSchedule(), original)
        XCTAssertEqual(MorningCheckInViewModel(sessionId: "next", sessionDate: "2026-12-29", repository: repo).nightType, .workNight)
    }

    func testShiftTimeOverrideIsPlannedOnlyAndRestoresEvenAfterAWeekChange() throws {
        let repo = SessionRepository(storage: .inMemory())
        var weekly = makePlan()
        weekly.workdayDemands = [3: .longDrive]
        XCTAssertTrue(repo.saveWorkWakeSchedule(weekly).isCommitted)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        XCTAssertEqual(model.nextDayDemand, .longDrive)
        model.changePlannedHours(.init(startMinutes: 60, endMinutes: 60))
        XCTAssertNil(model.oneTimeShiftHours)
        let hours = PlannedShiftHours(startMinutes: 1080, endMinutes: 420)
        model.changePlannedHours(hours)
        XCTAssertEqual(model.nextDayDemand, .shift13h)
        XCTAssertFalse(model.hasWorkSafetyContext)
        let json = try XCTUnwrap(model.toStoredCheckIn().timingContextJson)
        for field in ["nightType", "firstNightOffAfterWorkBlock", "nextDayDemand", "wakeType",
                      "shiftStartAtUTC", "shiftEndAtUTC", "drivingConfidence", "dose2WakeMethod"] {
            XCTAssertFalse(json.contains("\"\(field)\""), field)
        }
        XCTAssertEqual(try repo.workWakeSchedule().shiftHours?[3]?.startMinutes, 1140)
        var different = try repo.workWakeSchedule()
        different.useForMorningCheckIn = false
        XCTAssertTrue(repo.saveWorkWakeSchedule(different).isCommitted)
        let saved = DoseTap.StoredMorningCheckIn(id: "saved", sessionId: id, timestamp: Date(),
                                                sessionDate: date, timingContextJson: json)
        let edit = MorningCheckInViewModel(sessionId: id, sessionDate: date, existing: saved, repository: repo)
        XCTAssertEqual(edit.displayedWorkPlan?.hours, hours)
        XCTAssertEqual(edit.nextDayDemand, .shift13h)
        edit.applyWorkPlan()
        XCTAssertEqual(edit.nextDayDemand, .longDrive)
        XCTAssertEqual(edit.displayedWorkPlan?.hours?.startMinutes, 1140)
        XCTAssertNil(MorningCheckInViewModel(sessionId: "new", sessionDate: "2027-01-04", repository: repo).morningWorkPlan)
    }

    func testBadScheduleIsOptionalAndNeverDisablesCheckInOrOverwritesTheSavedPlan() throws {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage)
        XCTAssertTrue(repo.saveWorkWakeSchedule(makePlan()).isCommitted)
        XCTAssertEqual(sqlite3_exec(storage.db, "UPDATE work_wake_schedule SET payload='{}'", nil, nil, nil), SQLITE_OK)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        XCTAssertTrue(model.workPlanUnavailable)
        XCTAssertNil(model.morningWorkPlan)
        model.selectDayType(.workNight)
        XCTAssertTrue(try XCTUnwrap(model.toStoredCheckIn().timingContextJson).contains("work_night"))
        XCTAssertThrowsError(try repo.workWakeSchedule())
    }

    func testDatedExceptionControlsMissedCheckInAndNeverBackfillsHistory() throws {
        let repo = SessionRepository(storage: .inMemory())
        var plan = makePlan()
        plan.exceptions["2026-12-30"] = .init(isWorking: false, wakeMinutes: nil)
        XCTAssertTrue(repo.saveWorkWakeSchedule(plan).isCommitted)
        let closed = ClosedNightReview(id: id, sessionDate: "2026-12-29", events: [], checkIn: nil)
        let missed = MorningCheckInViewModel(closedNight: closed, repository: repo)
        XCTAssertEqual(missed.nightType, .transitionOutOfWorkBlock)
        XCTAssertTrue(missed.firstNightOffAfterWorkBlock)
        XCTAssertEqual(missed.nextDayDemand, .offDay)
        XCTAssertTrue(missed.morningWorkPlan?.usesException == true)
        XCTAssertNil(MorningCheckInViewModel(sessionId: id, sessionDate: date,
            loadRememberedSettings: false, repository: repo).morningWorkPlan)
        let existing = DoseTap.StoredMorningCheckIn(id: "old", sessionId: id, timestamp: Date(), sessionDate: date,
            timingContextJson: "{\"nightType\":\"recovery_night\",\"nextDayDemand\":\"travel\"}")
        let reopened = MorningCheckInViewModel(sessionId: id, sessionDate: date, existing: existing, repository: repo)
        XCTAssertNil(reopened.morningWorkPlan)
        XCTAssertEqual(reopened.nightType, .recoveryNight)
        XCTAssertEqual(reopened.nextDayDemand, .travel)
    }

    func testOffDayChangedToOvernightShiftKeepsOnlyThisCheckInsHours() throws {
        let storage = EventStorage.inMemory()
        storage.startSession(sessionId: id, sessionDate: date, start: Date(timeIntervalSince1970: 1798502400))
        let repo = SessionRepository(storage: storage)
        var plan = makePlan()
        plan.workingWeekdays = []
        plan.shiftHours = nil
        XCTAssertTrue(repo.saveWorkWakeSchedule(plan).isCommitted)
        let savedWeek = try repo.workWakeSchedule()
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        XCTAssertNil(model.shiftForCheckIn)
        model.selectDayType(.offNight)
        let confirmed = try XCTUnwrap(model.toStoredCheckIn().timingContextJson)
        XCTAssertTrue(confirmed.contains("off_night"))
        XCTAssertFalse(confirmed.contains("nextDayDemand"))
        model.selectDayType(.workNight)
        XCTAssertNil(model.shiftForCheckIn?.hours)
        XCTAssertEqual(model.nextDayDemand, .unsure)
        let shift = PlannedShiftHours(startMinutes: 1140, endMinutes: 420)
        model.changePlannedHours(shift)
        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: date))
        let record = try XCTUnwrap(storage.fetchStoredMorningCheckIn(sessionKey: id))
        XCTAssertEqual(record.resolvedTimingContext?.nightType, "work_night")
        XCTAssertFalse(try XCTUnwrap(record.timingContextJson).contains("shiftStartAtUTC"))
        let edit = MorningCheckInViewModel(sessionId: id, sessionDate: date, existing: record, repository: repo)
        XCTAssertEqual(edit.shiftForCheckIn?.hours, shift)
        XCTAssertEqual(edit.nextDayDemand, .shift12h)
        XCTAssertFalse(edit.usingWorkPlan)
        XCTAssertFalse(edit.trackShiftWindow)
        edit.applyWorkPlan()
        XCTAssertEqual(edit.nightType, .offNight)
        XCTAssertNil(edit.shiftForCheckIn)
        XCTAssertEqual(try repo.workWakeSchedule(), savedWeek)
    }

    func testExplicitlyConfirmingTheSuggestedTypePreservesPlannedHours() throws {
        let storage = EventStorage.inMemory()
        storage.startSession(sessionId: id, sessionDate: date, start: Date(timeIntervalSince1970: 1798502400))
        let repo = SessionRepository(storage: storage)
        XCTAssertTrue(repo.saveWorkWakeSchedule(makePlan()).isCommitted)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        XCTAssertFalse(try XCTUnwrap(model.toStoredCheckIn().timingContextJson).contains("\"nightType\""))
        XCTAssertEqual(model.workPlanCaption, "From Weekly Schedule")
        model.selectDayType(.transitionIntoWorkBlock)
        XCTAssertEqual(model.workPlanCaption, "Confirmed for this check-in")
        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: date))
        let saved = try XCTUnwrap(storage.fetchStoredMorningCheckIn(sessionKey: id))
        XCTAssertEqual(saved.resolvedTimingContext?.nightType, NightType.transitionIntoWorkBlock.rawValue)
        let reopened = MorningCheckInViewModel(sessionId: id, sessionDate: date, existing: saved, repository: repo)
        XCTAssertFalse(reopened.usingWorkPlan)
        XCTAssertEqual(reopened.workPlanCaption, "Confirmed for this check-in")
        XCTAssertEqual(reopened.shiftForCheckIn?.hours, makePlan().shiftHours?[3])
        XCTAssertEqual(reopened.nextDayDemand, .shift12h)
        XCTAssertFalse(reopened.hasWorkSafetyContext)
        reopened.applyWorkPlan()
        XCTAssertFalse(try XCTUnwrap(reopened.toStoredCheckIn().timingContextJson).contains("\"nightType\""))
        reopened.selectDayType(.offNight)
        XCTAssertEqual(reopened.workPlanCaption, "For this check-in only")
    }

    func testExplicitUnsureDoesNotDiscardFirstOffFlag() throws {
        let storage = EventStorage.inMemory()
        storage.startSession(sessionId: id, sessionDate: date, start: Date(timeIntervalSince1970: 1798502400))
        let repo = SessionRepository(storage: storage)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        model.selectDayType(.unsure)
        model.setFirstOff(true)
        XCTAssertTrue(repo.saveMorningCheckIn(model.toStoredCheckIn(), sessionDateOverride: date))
        let context = try XCTUnwrap(storage.fetchStoredMorningCheckIn(sessionKey: id)?.resolvedTimingContext)
        XCTAssertEqual(context.nightType, NightType.unsure.rawValue)
        XCTAssertTrue(context.firstNightOffAfterWorkBlock)
    }

    func testCheckInOnlyDemandOverridePersistsWithoutModifyingScheduleOrDoseEvidence() throws {
        let repo = SessionRepository(storage: .inMemory())
        XCTAssertTrue(repo.saveWorkWakeSchedule(makePlan()).isCommitted)
        let model = MorningCheckInViewModel(sessionId: id, sessionDate: date, repository: repo)
        model.selectDemand(.longDrive)
        let json = try XCTUnwrap(model.toStoredCheckIn().timingContextJson)
        let saved = DoseTap.StoredMorningCheckIn(id: "old", sessionId: id, timestamp: Date(), sessionDate: date,
                                                 timingContextJson: json)
        let reopened = MorningCheckInViewModel(sessionId: id, sessionDate: date, existing: saved, repository: repo)
        XCTAssertEqual(reopened.nextDayDemand, .longDrive)
        XCTAssertTrue(reopened.usingWorkPlan)
        XCTAssertTrue(reopened.didOverrideDemand)
        XCTAssertNil(saved.resolvedTimingContext?.shiftStartAtUTC)
        XCTAssertNil(saved.resolvedTimingContext?.drivingConfidence)
        XCTAssertNil(saved.resolvedTimingContext?.dose2TakenReason)
        XCTAssertEqual(NightType.offNight.displayText, "Off Day/Night")
        XCTAssertEqual(NightType.workNight.displayText, "Work Day/Night")
    }
}

final class ReportedNightContextTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_790_791_200)
    func night(type: String = "work_night", session: String = "one", date: String = "2026-09-29",
               timestamp: Date? = nil, firstOff: Bool = false, json: String? = nil) -> DashboardNightAggregate {
        let morning = DoseTap.StoredMorningCheckIn(id: "morning-one", sessionId: session, timestamp: timestamp ?? now,
            sessionDate: date, timingContextJson: json ?? "{\"nightType\":\"\(type)\",\"firstNightOffAfterWorkBlock\":\(firstOff)}")
        var night = DashboardNightAggregate(sessionDate: "2026-09-29", dose1Time: now.addingTimeInterval(-36000),
            dose2Time: now.addingTimeInterval(-25200), dose2Skipped: false, snoozeCount: 0, extraDoseCount: 0,
            events: [], morningCheckIn: morning, preSleepLog: nil, healthSummary: nil, whoopSummary: nil,
            duplicateClusterCount: 0, napSummary: .init(count: 0, totalMinutes: 0))
        night.sessionID = "one"; night.stableID = "session:one"
        return night
    }
    func testEverySavedCategoryKeepsExactSessionAndProvenance() throws {
        for type in NightType.allCases {
            let value = try XCTUnwrap(DashboardReportedNightContext.project(night: night(type: type.rawValue), asOf: now))
            XCTAssertEqual(value.type, type); XCTAssertEqual(value.label, type.displayText)
            XCTAssertEqual(value.recordID, "morning-one"); XCTAssertEqual(value.reportedAt, now)
        }
    }
    func testWrongSessionDateUnresolvedAndFutureCannotSupplyContext() {
        for row in [night(session: "two"), night(date: "2026-09-30"), night(timestamp: now.addingTimeInterval(1)),
                    night(timestamp: Date(timeIntervalSince1970: .infinity)), night(type: "invented")] {
            XCTAssertNil(DashboardReportedNightContext.project(night: row, asOf: now))
        }
        var row = night(); row.identityNeedsReview = true
        XCTAssertNil(DashboardReportedNightContext.project(night: row, asOf: now))
        row = night(); row.sessionID = nil
        XCTAssertNil(DashboardReportedNightContext.project(night: row, asOf: now))
    }
    func testMalformedMissingAndInvalidCutoffStayUnknown() {
        let plannedOnly = night(json: #"{"checkInWorkPlan":{"wakeDate":"2026-12-29"}}"#)
        let report = DashboardReportedNightContext.project(night: plannedOnly, asOf: now)
        XCTAssertNil(report)
        XCTAssertEqual(DashboardReportedNightContext.reportLabel(report), "Morning report: No reported day/night type")
        for json in ["not JSON", "{}", "{\"nightType\":false}", "{\"nightType\":\"\"}"] {
            let row = night(json: json)
            XCTAssertNil(DashboardReportedNightContext.project(night: row, asOf: now))
        }
        XCTAssertNil(DashboardReportedNightContext.project(night: night(), asOf: Date(timeIntervalSince1970: .nan)))
    }
    func testFirstOffRemainsIndependentOfUnsureCategory() throws {
        let value = try XCTUnwrap(DashboardReportedNightContext.project(night: night(type: "unsure", firstOff: true), asOf: now))
        XCTAssertEqual(value.type, .unsure); XCTAssertTrue(value.firstOff)
        XCTAssertTrue(value.label.contains("First day or night off after work block"))
        XCTAssertFalse(try XCTUnwrap(DashboardReportedNightContext.project(night: night(), asOf: now)).firstOff)
    }
    func testCorrectionUpdatesContextWithoutChangingObservationIdentity() throws {
        let old = night(type: "transition_into_work_block"), corrected = night(type: "transition_out_of_work_block")
        XCTAssertEqual(old.id, corrected.id)
        XCTAssertNotEqual(DashboardReportedNightContext.project(night: old, asOf: now)?.type,
                          DashboardReportedNightContext.project(night: corrected, asOf: now)?.type)
    }
}

@MainActor
extension DashboardDosePatternAdapterTests {
    func testMorningWorkContextJoinsPreviousNightPairAndCorrectionByExactIdentity() async throws {
        let storage = EventStorage.inMemory(); seed(storage)
        XCTAssertEqual(sqlite3_exec(storage.db, "INSERT INTO dose_events(id,event_type,timestamp,session_date,session_id) VALUES ('d2','dose2','2026-09-30T01:00:00Z','2026-09-29','a')", nil, nil, nil), SQLITE_OK)
        let dashboard = model(storage)
        func save(_ type: NightType) {
            XCTAssertTrue(storage.saveMorningCheckIn(.init(id: "morning-a", sessionId: "a", timestamp: now,
                sessionDate: "2026-09-29", timingContextJson: "{\"nightType\":\"\(type.rawValue)\"}"), forSession: "2026-09-29"))
        }
        func comparison() throws -> ReplayComparisonRow {
            let row = try XCTUnwrap(dashboard.nights.first { $0.sessionID == "a" })
            return try XCTUnwrap(dashboard.replayComparison(for: dashboard.replaySnapshot(for: row), outcome: .mainSleep, preset: .dose1ToDose2))
        }
        save(.transitionIntoWorkBlock)
        await dashboard.performRefresh(days: 30, includeProviders: false)
        let first = try comparison()
        XCTAssertEqual(first.x, 180); XCTAssertEqual(first.reportedNight?.type, .transitionIntoWorkBlock)
        XCTAssertEqual(first.reportedNight?.recordID, "morning-a"); XCTAssertEqual(first.workBeforeSleep, .unknown)
        XCTAssertTrue(first.csv.contains("transition_into_work_block")); XCTAssertTrue(first.csv.contains("morning-a"))
        var presentation = DashboardReplayPresentation(); presentation.reportedNightFilter = [.transitionIntoWorkBlock]
        XCTAssertTrue(first.matchesTimingContext(presentation))
        presentation.reportedNightFilter = [.transitionOutOfWorkBlock]
        XCTAssertFalse(first.matchesTimingContext(presentation))
        let categories = NightType.allCases
        for mask in 0..<(1 << categories.count) {
            presentation.reportedNightFilter = Set(categories.enumerated().compactMap {
                mask & (1 << $0.offset) != 0 ? $0.element : nil
            })
            for type in categories {
                var row = first
                row.reportedNight = .init(type: type, firstOff: false, recordID: "test", reportedAt: now)
                XCTAssertEqual(row.matchesTimingContext(presentation), presentation.reportedNightFilter.contains(type))
            }
            var unknown = first; unknown.reportedNight = nil
            XCTAssertEqual(unknown.matchesTimingContext(presentation), presentation.reportedNightFilter.contains(.unsure))
        }
        presentation.reportedNightFilter = []
        presentation.timingContextBasis = .reviewed
        XCTAssertTrue(first.matchesTimingContext(presentation), "Morning selection must not affect reviewed shifts")
        presentation.timingWorkFilter = DashboardWorkBeforeSleep.allCases.first { $0 != .unknown }
        XCTAssertFalse(first.matchesTimingContext(presentation))
        presentation.timingContextBasis = .reported
        presentation.reportedNightFilter = [.transitionIntoWorkBlock, .transitionOutOfWorkBlock]
        XCTAssertTrue(first.matchesTimingContext(presentation))
        save(.transitionOutOfWorkBlock)
        await dashboard.performRefresh(days: 30, includeProviders: false)
        let corrected = try comparison()
        XCTAssertEqual(corrected.id, first.id); XCTAssertEqual(corrected.x, 180)
        XCTAssertEqual(corrected.reportedNight?.type, .transitionOutOfWorkBlock)
        XCTAssertTrue(corrected.matchesTimingContext(presentation)); XCTAssertEqual(corrected.workBeforeSleep, .unknown)
        XCTAssertEqual(storage.fetchDoseEvents(sessionKey: "2026-09-29").count, 2)
    }
}
