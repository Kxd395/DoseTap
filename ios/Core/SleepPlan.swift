import Foundation

/// Typical wake-by time for a weekday.
/// `weekdayIndex` uses Calendar weekday semantics: 1 = Sunday, 7 = Saturday.
public struct TypicalWeekEntry: Codable, Equatable, Sendable {
    public let weekdayIndex: Int
    public var wakeByHour: Int
    public var wakeByMinute: Int
    public var enabled: Bool
    
    public init(weekdayIndex: Int, wakeByHour: Int, wakeByMinute: Int, enabled: Bool = true) {
        self.weekdayIndex = weekdayIndex
        self.wakeByHour = wakeByHour
        self.wakeByMinute = wakeByMinute
        self.enabled = enabled
    }
}

/// Full typical week schedule (7 entries).
public struct TypicalWeekSchedule: Codable, Equatable, Sendable {
    public var entries: [TypicalWeekEntry]
    
    public init(entries: [TypicalWeekEntry] = Self.defaultEntries) {
        self.entries = entries
    }
    
    public var isValid: Bool {
        entries.count == 7 && Set(entries.map(\.weekdayIndex)) == Set(1...7)
            && entries.allSatisfy { (0..<24).contains($0.wakeByHour) && (0..<60).contains($0.wakeByMinute) }
    }

    public static var defaultEntries: [TypicalWeekEntry] {
        (1...7).map { TypicalWeekEntry(weekdayIndex: $0, wakeByHour: 7, wakeByMinute: 30, enabled: true) }
    }
    
    public func entry(for weekdayIndex: Int) -> TypicalWeekEntry {
        entries.first(where: { $0.weekdayIndex == weekdayIndex }) ?? TypicalWeekEntry(weekdayIndex: weekdayIndex, wakeByHour: 7, wakeByMinute: 30, enabled: true)
    }
}

/// Sleep planning knobs.
public struct SleepPlanSettings: Codable, Equatable {
    public var targetSleepMinutes: Int
    public var sleepLatencyMinutes: Int
    public var windDownMinutes: Int
    
    public init(targetSleepMinutes: Int = 480, sleepLatencyMinutes: Int = 15, windDownMinutes: Int = 20) {
        self.targetSleepMinutes = targetSleepMinutes
        self.sleepLatencyMinutes = sleepLatencyMinutes
        self.windDownMinutes = windDownMinutes
    }
    
    public static var `default`: SleepPlanSettings { SleepPlanSettings() }
}

/// Stateless calculator for sleep planning.
public enum SleepPlanCalculator {
    
    /// Compute wake-by Date for the active night (session key D -> wake on D+1).
    public static func wakeByDateTime(forActiveSessionKey key: String, schedule: TypicalWeekSchedule, tz: TimeZone) -> Date? {
        guard schedule.isValid else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = tz
        formatter.isLenient = false
        guard let sessionDate = formatter.date(from: key), formatter.string(from: sessionDate) == key,
              let nextMorning = calendar.date(byAdding: .day, value: 1, to: sessionDate) else { return nil }
        let entry = schedule.entry(for: calendar.component(.weekday, from: nextMorning))
        guard entry.enabled else { return nil }
        return calendar.date(bySettingHour: entry.wakeByHour, minute: entry.wakeByMinute, second: 0,
                             of: nextMorning, matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }

    public static func recommendedInBedTime(wakeBy: Date, settings: SleepPlanSettings) -> Date {
        let totalMinutes = settings.targetSleepMinutes + settings.sleepLatencyMinutes
        return wakeBy.addingTimeInterval(-Double(totalMinutes) * 60)
    }
    
    public static func windDownStart(recommendedInBed: Date, settings: SleepPlanSettings) -> Date {
        recommendedInBed.addingTimeInterval(-Double(settings.windDownMinutes) * 60)
    }
    
    /// Returns remaining sleep minutes if user went to bed now (after latency).
    public static func expectedSleepIfInBedNow(now: Date, wakeBy: Date, settings: SleepPlanSettings) -> Double {
        let rawMinutes = wakeBy.timeIntervalSince(now) / 60 - Double(settings.sleepLatencyMinutes)
        return max(0, rawMinutes)
    }
}

/// User-selected advisory target. It never changes medication eligibility.
public enum WorkWarningTarget: String, Codable, CaseIterable, Sendable {
    case fixedCutoff, wakeBuffer, doseTarget
    public var title: String {
        switch self {
        case .fixedCutoff: return "Fixed work-night cutoff"
        case .wakeBuffer: return "Wake time minus my buffer"
        case .doseTarget: return "Existing Dose 2 target"
        }
    }
}

public struct WorkWakeException: Codable, Equatable, Sendable {
    public var isWorking: Bool
    public var wakeMinutes: Int?
    public init(isWorking: Bool, wakeMinutes: Int?) {
        self.isWorking = isWorking
        self.wakeMinutes = wakeMinutes
    }
}

public struct WorkWakeWarning: Codable, Equatable, Identifiable, Sendable {
    public let sessionId: String
    public let revision: UUID
    public let wakeDate: String
    public let timeZoneIdentifier: String
    public let requiredWake: Date
    public let targetAt: Date
    public let target: WorkWarningTarget
    public var id: String { "\(sessionId):\(revision):\(wakeDate)" }
    public var dateLabel: String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZoneIdentifier)
        formatter.dateFormat = "EEEE, MMMM d"
        return formatter.string(from: requiredWake)
    }
    public var wakeLabel: String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: timeZoneIdentifier)
        formatter.timeStyle = .short
        return formatter.string(from: requiredWake)
    }
}

public struct WorkWakeSchedule: Codable, Equatable, Sendable {
    public var revision: UUID
    public var timeZoneIdentifier: String
    /// nil means unknown; an empty set means explicitly not working any day.
    public var workingWeekdays: Set<Int>?
    /// Present only after explicit consolidation of the weekly planner.
    public var weeklySchedule: TypicalWeekSchedule?
    /// Older schedules retain their advisories and never start filling answers on upgrade.
    public var useForMorningCheckIn: Bool?
    public var showWorkBlockTransitions: Bool?
    public var shiftHours: [Int: PlannedShiftHours]?
    public var workdayDemands: [Int: NextDayDemand]?
    public var workWarningsEnabled: Bool?
    public var wakeMinutes: Int
    public var target: WorkWarningTarget
    public var cutoffMinutes: Int
    public var bufferMinutes: Int
    public var exceptions: [String: WorkWakeException]

    public init(timeZoneIdentifier: String = "UTC", workingWeekdays: Set<Int>? = nil, wakeMinutes: Int = 420, target: WorkWarningTarget = .fixedCutoff, cutoffMinutes: Int = 120, bufferMinutes: Int = 0) {
        revision = UUID()
        self.timeZoneIdentifier = timeZoneIdentifier
        self.workingWeekdays = workingWeekdays
        self.wakeMinutes = wakeMinutes
        self.target = target
        self.cutoffMinutes = cutoffMinutes
        self.bufferMinutes = bufferMinutes
        exceptions = [:]
    }

    public var isValid: Bool {
        TimeZone(identifier: timeZoneIdentifier) != nil && (weeklySchedule?.isValid ?? true) && (0..<1440).contains(wakeMinutes)
            && (0..<1440).contains(cutoffMinutes) && (0...1440).contains(bufferMinutes)
            && (workingWeekdays?.allSatisfy { (1...7).contains($0) } ?? true)
            && (shiftHours?.allSatisfy { (1...7).contains($0.key) && $0.value.isValid } ?? true)
            && (workdayDemands?.keys.allSatisfy { (1...7).contains($0) } ?? true)
            && exceptions.values.allSatisfy { $0.wakeMinutes.map { (0..<1440).contains($0) } ?? true }
    }

    public func warning(sessionId: String, sessionDate: String, dose1: Date, now: Date, doseTargetMinutes: Int, retrospective: Bool = false) -> WorkWakeWarning? {
        let timing = MedicationTiming.classify(dose1: dose1, dose2: now)
        guard workWarningsEnabled != false, isValid, timing == .inWindow || (retrospective && timing == .late),
              let timezone = TimeZone(identifier: timeZoneIdentifier) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timezone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let night = formatter.date(from: sessionDate), formatter.string(from: night) == sessionDate,
              let wakeDay = calendar.date(byAdding: .day, value: 1, to: night) else { return nil }
        let wakeDate = formatter.string(from: wakeDay)
        let exception = exceptions[wakeDate]
        let working = exception?.isWorking ?? workingWeekdays?.contains(calendar.component(.weekday, from: wakeDay)) ?? false
        guard working else { return nil }
        func localTime(_ minutes: Int, on day: Date) -> Date? {
            calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day, matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        }
        let weekday = calendar.component(.weekday, from: wakeDay)
        let entry = weeklySchedule?.entry(for: weekday)
        let weeklyMinutes: Int? = entry == nil ? wakeMinutes : (entry!.enabled ? entry!.wakeByHour * 60 + entry!.wakeByMinute : nil)
        guard let minutes = exception?.wakeMinutes ?? weeklyMinutes,
              let wake = localTime(minutes, on: wakeDay) else { return nil }
        let targetAt: Date
        switch target {
        case .fixedCutoff:
            guard var cutoff = localTime(cutoffMinutes, on: wakeDay) else { return nil }
            if cutoff > wake {
                guard let priorDay = calendar.date(byAdding: .day, value: -1, to: wakeDay), let previous = localTime(cutoffMinutes, on: priorDay) else { return nil }
                cutoff = previous
            }
            targetAt = cutoff
        case .wakeBuffer:
            targetAt = wake.addingTimeInterval(-Double(bufferMinutes) * 60)
        case .doseTarget:
            targetAt = dose1.addingTimeInterval(Double(doseTargetMinutes) * 60)
        }
        guard now > targetAt else { return nil }
        return WorkWakeWarning(sessionId: sessionId, revision: revision, wakeDate: wakeDate, timeZoneIdentifier: timeZoneIdentifier, requiredWake: wake, targetAt: targetAt, target: target)
    }
}

/// Local clock hours. A shift starting on the wake date can finish the following day.
public struct PlannedShiftHours: Codable, Equatable, Sendable {
    public var startMinutes: Int
    public var endMinutes: Int

    public init(startMinutes: Int, endMinutes: Int) {
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
    }

    public var isValid: Bool {
        (0..<1440).contains(startMinutes) && (0..<1440).contains(endMinutes) && startMinutes != endMinutes
    }
    public var endsNextDay: Bool { endMinutes < startMinutes }
    public var durationMinutes: Int { isValid ? (endMinutes - startMinutes + 1440) % 1440 : 0 }
}

/// Stable values shared with the existing check-in. A schedule may leave this unspecified.
public enum NextDayDemand: String, CaseIterable, Codable, Sendable {
    case offDay = "off_day"
    case normalDay = "normal_day"
    case shift12h = "shift_12h"
    case shift13h = "shift_13h"
    case longDrive = "long_drive"
    case travel = "travel"
    case recoveryDay = "recovery_day"
    case unsure = "unsure"
}

/// Immutable, date-specific context. It is never a reviewed shift or a record of attendance.
public struct MorningWorkPlan: Codable, Equatable, Sendable {
    public let wakeDate: String
    public let timeZoneIdentifier: String
    public let phase: WorkPhase
    public let usesException: Bool
    public let hours: PlannedShiftHours?
    public let demand: NextDayDemand?

    /// A manually selected shift shares the date, never an off-day demand.
    public func selectingShift(entering: Bool) -> Self {
        let wasWorking = phase == .between || phase == .entering
        return Self(wakeDate: wakeDate, timeZoneIdentifier: timeZoneIdentifier,
                    phase: entering ? .entering : .between, usesException: usesException,
                    hours: wasWorking ? hours : nil, demand: wasWorking ? demand : nil)
    }

    // A civil date can start after midnight. Use noon only to identify the date.
    // Strictly resolve the actual start and end clock readings separately.
    fileprivate static func civilDay(_ key: String, in zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard key.count == 10, parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year > 0, (1...12).contains(month), (1...31).contains(day),
              String(format: "%04d-%02d-%02d", year, month, day) == key,
              let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              calendar.component(.day, from: noon) == day else { return nil }
        return noon
    }

    public var wakeDay: Date? {
        guard let zone = TimeZone(identifier: timeZoneIdentifier) else { return nil }
        return Self.civilDay(wakeDate, in: zone)
    }

    public func withShiftHours(_ newHours: PlannedShiftHours) -> Self? {
        guard newHours.isValid, phase == .entering || phase == .between else { return nil }
        return Self(wakeDate: wakeDate, timeZoneIdentifier: timeZoneIdentifier, phase: phase,
                    usesException: usesException, hours: newHours, demand: nil)
    }

    public func belongs(to sessionDate: String) -> Bool {
        guard let zone = TimeZone(identifier: timeZoneIdentifier),
              let night = Self.civilDay(sessionDate, in: zone),
              let wake = wakeDay,
              phase != .unknown, hours?.isValid != false,
              hours == nil || phase == .between || phase == .entering else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(byAdding: .day, value: 1, to: night) == wake
    }

    public var shiftInterval: DateInterval? {
        guard let hours, hours.isValid, let zone = TimeZone(identifier: timeZoneIdentifier),
              let day = wakeDay else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func clock(_ minutes: Int, offset: Int) -> Date? {
            guard let date = calendar.date(byAdding: .day, value: offset, to: day) else { return nil }
            // Never roll a nonexistent clock reading into another hour or day.
            let components = DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0)
            let before = calendar.startOfDay(for: date).addingTimeInterval(-1)
            guard let value = calendar.nextDate(after: before, matching: components, matchingPolicy: .strict,
                                                repeatedTimePolicy: .first),
                  calendar.isDate(value, inSameDayAs: date),
                  value == calendar.nextDate(after: before, matching: components, matchingPolicy: .strict,
                                             repeatedTimePolicy: .last) else { return nil }
            return value
        }
        guard let start = clock(hours.startMinutes, offset: 0),
              let end = clock(hours.endMinutes, offset: hours.endsNextDay ? 1 : 0),
              end > start else { return nil }
        return DateInterval(start: start, end: end)
    }
}

extension WorkWakeSchedule {
    private func workPhase(previous: Bool, current: Bool) -> WorkPhase {
        let transition = showWorkBlockTransitions != false && previous != current
        return current ? (transition ? .entering : .between) : (transition ? .after : .off)
    }

    /// The editor previews the recurring week before dated exceptions are applied.
    public func usualWorkPhase(on weekday: Int) -> WorkPhase? {
        guard let workingWeekdays, (1...7).contains(weekday) else { return nil }
        return workPhase(previous: workingWeekdays.contains(weekday == 1 ? 7 : weekday - 1),
                         current: workingWeekdays.contains(weekday))
    }

    /// Same wake-date convention as the planner and dated work exceptions.
    /// The submission time and the device's current time zone do not determine the workday.
    public func morningPlan(for sessionDate: String) -> MorningWorkPlan? {
        guard useForMorningCheckIn == true, isValid, let workingWeekdays,
              let zone = TimeZone(identifier: timeZoneIdentifier),
              let previous = MorningWorkPlan.civilDay(sessionDate, in: zone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let wake = calendar.date(byAdding: .day, value: 1, to: previous) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: wake)
        guard let year = parts.year, let month = parts.month, let day = parts.day, let weekday = parts.weekday else { return nil }
        let key = String(format: "%04d-%02d-%02d", year, month, day)
        let wasWorking = exceptions[sessionDate]?.isWorking ?? workingWeekdays.contains(calendar.component(.weekday, from: previous))
        let working = exceptions[key]?.isWorking ?? workingWeekdays.contains(weekday)
        let phase = workPhase(previous: wasWorking, current: working)
        let usual = workingWeekdays.contains(weekday) == working
        return MorningWorkPlan(wakeDate: key, timeZoneIdentifier: timeZoneIdentifier, phase: phase,
                               usesException: exceptions[key] != nil || (showWorkBlockTransitions != false && exceptions[sessionDate] != nil),
                               hours: working && usual ? shiftHours?[weekday] : nil,
                               demand: usual ? workdayDemands?[weekday] : nil)
    }
}
