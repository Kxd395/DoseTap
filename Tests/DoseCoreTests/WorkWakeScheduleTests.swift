import XCTest
@testable import DoseCore

final class WorkWakeScheduleTests: XCTestCase {
    private let parse = ISO8601DateFormatter()

    func testCivilWakeDateSurvivesASkippedMidnightButMissingClockTimesDoNot() throws {
        for (zone, night, wake) in [("America/Havana", "2026-03-07", "2026-03-08"),
                                    ("America/Santiago", "2026-09-05", "2026-09-06")] {
            var schedule = WorkWakeSchedule(timeZoneIdentifier: zone, workingWeekdays: [1])
            schedule.useForMorningCheckIn = true
            schedule.shiftHours = [1: .init(startMinutes: 540, endMinutes: 1020)]
            let original = try XCTUnwrap(schedule.morningPlan(for: night))
            let plan = try JSONDecoder().decode(MorningWorkPlan.self, from: JSONEncoder().encode(original))
            XCTAssertEqual(plan.wakeDate, wake)
            XCTAssertTrue(plan.belongs(to: night))
            XCTAssertEqual(plan.shiftInterval?.duration, 8 * 3600)
            XCTAssertNil(plan.withShiftHours(.init(startMinutes: 30, endMinutes: 1020))?.shiftInterval)
            XCTAssertEqual(schedule.morningPlan(for: wake)?.phase, .after)
            XCTAssertFalse(plan.belongs(to: wake))
        }
    }

    func testCheckInRequiresOptInAndKnownWeekEvenIfEveryDayIsOff() throws {
        var plan = WorkWakeSchedule(timeZoneIdentifier: "America/New_York")
        XCTAssertNil(plan.morningPlan(for: "2026-12-27"))
        plan.useForMorningCheckIn = true
        XCTAssertNil(plan.morningPlan(for: "2026-12-27"))
        plan.workingWeekdays = []
        XCTAssertEqual(plan.morningPlan(for: "2026-12-27")?.phase, .off)
        plan.useForMorningCheckIn = false
        XCTAssertNil(plan.morningPlan(for: "2026-12-27"))
        plan.useForMorningCheckIn = true
        XCTAssertNil(plan.morningPlan(for: "2026-02-29"))
        XCTAssertNil(plan.morningPlan(for: "2026-2-10"))
    }

    func testWorkBlockUsesWakeDatesIncludesWeekendAndYearChange() throws {
        var plan = WorkWakeSchedule(timeZoneIdentifier: "Pacific/Kiritimati", workingWeekdays: [7, 1, 2, 5])
        plan.useForMorningCheckIn = true
        // Sat to Mon, then a separate Thursday shift.
        let dates = ["2026-12-25", "2026-12-26", "2026-12-27", "2026-12-28", "2026-12-29", "2026-12-30", "2026-12-31"]
        XCTAssertEqual(dates.compactMap { plan.morningPlan(for: $0)?.phase },
                       [.entering, .between, .between, .after, .off, .entering, .after])
        XCTAssertEqual(plan.morningPlan(for: dates[6])?.wakeDate, "2027-01-01")
        plan.showWorkBlockTransitions = false
        XCTAssertEqual(plan.morningPlan(for: dates[0])?.phase, .between)
        XCTAssertEqual(plan.morningPlan(for: dates[3])?.phase, .off)
    }

    func testWorkExceptionAffectsBothSidesOfTheTransitionWithoutLeakingShiftTimes() throws {
        var plan = WorkWakeSchedule(timeZoneIdentifier: "America/New_York", workingWeekdays: [2, 3, 4])
        plan.useForMorningCheckIn = true
        plan.shiftHours = [3: .init(startMinutes: 1140, endMinutes: 420)]
        let initial = try XCTUnwrap(plan.morningPlan(for: "2026-12-28"))
        XCTAssertEqual(initial.hours?.durationMinutes, 720)
        XCTAssertTrue(initial.hours?.endsNextDay == true)
        plan.exceptions["2026-12-29"] = .init(isWorking: false, wakeMinutes: nil)
        let off = try XCTUnwrap(plan.morningPlan(for: "2026-12-28"))
        XCTAssertTrue(off.usesException)
        XCTAssertEqual(off.phase, .after)
        XCTAssertNil(off.hours)
        XCTAssertEqual(plan.morningPlan(for: "2026-12-29")?.phase, .entering)
        XCTAssertEqual(plan.morningPlan(for: "2027-01-04")?.hours, initial.hours)
        XCTAssertEqual(try JSONDecoder().decode(WorkWakeSchedule.self, from: JSONEncoder().encode(plan)), plan)
    }

    func testShiftClockTimesAcrossDSTAndInvalidHours() throws {
        var plan = WorkWakeSchedule(timeZoneIdentifier: "America/New_York", workingWeekdays: [7, 1])
        plan.useForMorningCheckIn = true
        plan.shiftHours = [7: .init(startMinutes: 1140, endMinutes: 480)]
        let spring = try XCTUnwrap(plan.morningPlan(for: "2026-03-06"))
        XCTAssertEqual(spring.hours?.durationMinutes, 780)
        XCTAssertEqual(spring.shiftInterval?.start, parse.date(from: "2026-03-08T00:00:00Z"))
        XCTAssertEqual(spring.shiftInterval?.end, parse.date(from: "2026-03-08T12:00:00Z"))
        XCTAssertEqual(plan.morningPlan(for: "2026-10-30")?.shiftInterval?.duration, 14 * 3600)
        plan.shiftHours = [1: .init(startMinutes: 150, endMinutes: 480)]
        XCTAssertNil(plan.morningPlan(for: "2026-03-07")?.shiftInterval)
        plan.shiftHours = [1: .init(startMinutes: 90, endMinutes: 480)]
        XCTAssertNil(plan.morningPlan(for: "2026-10-31")?.shiftInterval)
        for pair in [(0, 0), (-1, 0), (60, 1440)] {
            plan.shiftHours = [1: .init(startMinutes: pair.0, endMinutes: pair.1)]
            XCTAssertFalse(plan.isValid)
            XCTAssertNil(plan.morningPlan(for: "2026-03-07"))
        }
        plan.shiftHours = [8: .init(startMinutes: 420, endMinutes: 960)]
        XCTAssertFalse(plan.isValid)
    }

    func testRecurringPreviewAndSingleDayExceptionsDoNotInventWorkOrHours() throws {
        var plan = WorkWakeSchedule(timeZoneIdentifier: "America/Los_Angeles", workingWeekdays: [2, 3, 4, 5, 6])
        plan.useForMorningCheckIn = true
        plan.workdayDemands = [1: .recoveryDay, 2: .normalDay, 3: .longDrive, 4: .shift13h]
        XCTAssertEqual([2, 3, 4, 5, 6, 7, 1].compactMap(plan.usualWorkPhase),
                       [.entering, .between, .between, .between, .between, .after, .off])
        XCTAssertEqual(plan.morningPlan(for: "2026-12-27")?.demand, .normalDay)
        XCTAssertEqual(plan.morningPlan(for: "2026-12-28")?.demand, .longDrive)
        plan.exceptions["2026-12-29"] = .init(isWorking: false, wakeMinutes: nil)
        XCTAssertNil(plan.morningPlan(for: "2026-12-28")?.demand)
        plan.exceptions["2026-12-27"] = .init(isWorking: true, wakeMinutes: nil)
        let extra = try XCTUnwrap(plan.morningPlan(for: "2026-12-26"))
        XCTAssertEqual(extra.phase, .entering)
        XCTAssertNil(extra.hours)
        XCTAssertNil(extra.demand)
        XCTAssertEqual(plan.morningPlan(for: "2026-12-27")?.phase, .between)
        XCTAssertTrue(extra.belongs(to: "2026-12-26"))
        XCTAssertFalse(extra.belongs(to: "2026-12-25"))
        XCTAssertFalse(extra.belongs(to: "untracked"))
    }

    func testMorningPlanningAndWorkAdvisoryAreIndependent() throws {
        var plan = WorkWakeSchedule(workingWeekdays: [6])
        let first = try XCTUnwrap(parse.date(from: "2026-09-25T00:30:00Z"))
        func warning() -> WorkWakeWarning? {
            plan.warning(sessionId: "s", sessionDate: "2026-09-24", dose1: first,
                         now: first.addingTimeInterval(180 * 60), doseTargetMinutes: 180)
        }
        let original = try XCTUnwrap(warning())
        XCTAssertNil(plan.morningPlan(for: "2026-09-24"))
        plan.useForMorningCheckIn = true
        XCTAssertEqual(warning(), original)
        plan.workWarningsEnabled = false
        XCTAssertNil(warning())
        XCTAssertEqual(plan.morningPlan(for: "2026-09-24")?.phase, .entering)
    }
    func testUnifiedWeeklyWakeOverridesLegacyTimeAndPreservesDatedExceptions() throws {
        var plan = WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: [6], wakeMinutes: 420, target: .wakeBuffer, bufferMinutes: 120)
        plan.weeklySchedule = TypicalWeekSchedule(entries: (1...7).map {
            TypicalWeekEntry(weekdayIndex: $0, wakeByHour: 5, wakeByMinute: 0)
        })
        let first = parse.date(from: "2026-09-25T00:30:00Z")!
        let now = parse.date(from: "2026-09-25T03:30:00Z")!
        func warning(_ value: WorkWakeSchedule) -> WorkWakeWarning? {
            value.warning(sessionId: "night", sessionDate: "2026-09-24", dose1: first, now: now, doseTargetMinutes: 180)
        }
        XCTAssertEqual(warning(plan)?.requiredWake, parse.date(from: "2026-09-25T05:00:00Z"))
        plan.weeklySchedule?.entries[5].enabled = false
        XCTAssertNil(warning(plan))
        plan.exceptions["2026-09-25"] = WorkWakeException(isWorking: true, wakeMinutes: 300)
        XCTAssertNotNil(warning(plan))
        XCTAssertEqual(try JSONDecoder().decode(WorkWakeSchedule.self, from: JSONEncoder().encode(plan)), plan)
        plan.weeklySchedule?.entries.removeLast()
        XCTAssertFalse(plan.isValid)
    }

    func testLegacyScheduleWithoutWeeklyPayloadStillDecodes() throws {
        let legacy = WorkWakeSchedule(workingWeekdays: [3, 5])
        let restored = try JSONDecoder().decode(WorkWakeSchedule.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(restored.weeklySchedule)
        XCTAssertEqual(restored.workingWeekdays, [3, 5])
    }

    func testEachSelectedModeResolvesFridayWakeDateAndOneDayException() throws {
        let dose1 = try XCTUnwrap(parse.date(from: "2026-09-04T03:10:00Z"))
        let now = try XCTUnwrap(parse.date(from: "2026-09-04T06:10:00Z"))
        for mode in WorkWarningTarget.allCases {
            var plan = WorkWakeSchedule(timeZoneIdentifier: "America/New_York", workingWeekdays: [6], wakeMinutes: 420, target: mode, cutoffMinutes: 115, bufferMinutes: 305)
            let warning = try XCTUnwrap(plan.warning(sessionId: "night", sessionDate: "2026-09-03", dose1: dose1, now: now, doseTargetMinutes: 165))
            XCTAssertEqual(warning.wakeDate, "2026-09-04")
            XCTAssertEqual(warning.target, mode)
            plan.exceptions[warning.wakeDate] = WorkWakeException(isWorking: false, wakeMinutes: nil)
            XCTAssertNil(plan.warning(sessionId: "night", sessionDate: "2026-09-03", dose1: dose1, now: now, doseTargetMinutes: 165))
            XCTAssertEqual(plan.workingWeekdays, [6])
            let restored = try JSONDecoder().decode(WorkWakeSchedule.self, from: JSONEncoder().encode(plan))
            XCTAssertEqual(restored, plan)
        }
    }
    func testDSTGapAndRepeatedHourUseSavedTimezone() throws {
        let plan = WorkWakeSchedule(timeZoneIdentifier: "America/New_York", workingWeekdays: Set(1...7), wakeMinutes: 420, target: .fixedCutoff, cutoffMinutes: 150)
        let gap = try XCTUnwrap(plan.warning(sessionId: "gap", sessionDate: "2026-03-07", dose1: parse.date(from: "2026-03-08T04:45:00Z")!, now: parse.date(from: "2026-03-08T08:00:00Z")!, doseTargetMinutes: 165))
        XCTAssertEqual(gap.targetAt, parse.date(from: "2026-03-08T07:00:00Z"))
        var foldPlan = plan
        foldPlan.cutoffMinutes = 90
        let fold = try XCTUnwrap(foldPlan.warning(sessionId: "fold", sessionDate: "2026-10-31", dose1: parse.date(from: "2026-11-01T03:00:00Z")!, now: parse.date(from: "2026-11-01T06:00:00Z")!, doseTargetMinutes: 165))
        XCTAssertEqual(fold.targetAt, parse.date(from: "2026-11-01T05:30:00Z"))
    }

    func testRetrospectiveWarningUsesActualOccurrenceWithoutReopeningLiveWindow() throws {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), target: .doseTarget)
        let late = first.addingTimeInterval(241 * 60)
        XCTAssertNil(plan.warning(sessionId: "a", sessionDate: "2027-01-14", dose1: first, now: late, doseTargetMinutes: 165))
        XCTAssertNotNil(plan.warning(sessionId: "a", sessionDate: "2027-01-14", dose1: first, now: late, doseTargetMinutes: 165, retrospective: true))
        XCTAssertNil(plan.warning(sessionId: "a", sessionDate: "2027-01-14", dose1: first, now: first.addingTimeInterval(160 * 60), doseTargetMinutes: 165, retrospective: true))
    }

    func testUnknownScheduleAndClosedWindowDoNotProduceWorkAdvisory() throws {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(WorkWakeSchedule().warning(sessionId: "a", sessionDate: "2027-01-14", dose1: first, now: first.addingTimeInterval(180 * 60), doseTargetMinutes: 165))
        let configured = WorkWakeSchedule(timeZoneIdentifier: "UTC", workingWeekdays: Set(1...7), wakeMinutes: 420, target: .doseTarget, cutoffMinutes: 115, bufferMinutes: 60)
        XCTAssertNotNil(configured.warning(sessionId: "a", sessionDate: "2027-01-14", dose1: first, now: first.addingTimeInterval(240 * 60), doseTargetMinutes: 165))
        XCTAssertNil(configured.warning(sessionId: "a", sessionDate: "2027-01-14", dose1: first, now: first.addingTimeInterval(240 * 60 + 1), doseTargetMinutes: 165))
        XCTAssertNil(configured.warning(sessionId: "a", sessionDate: "bad-date", dose1: first, now: first.addingTimeInterval(180 * 60), doseTargetMinutes: 165))
    }
}
