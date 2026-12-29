import Foundation

struct InsightSessionBuilder {
    /// Reconcile source precision before the raw activity feed and validator consume CSV rows.
    func resolvedEvents(_ events: [DoseEvent], supplements: [String: InsightSessionSupplement]) -> [DoseEvent] {
        let unknown = supplements.mapValues(\.unknownDoseTypes)
        return events.map { event in
            let key = StudioSessionDateIdentity.key(for: event)
            guard event.unknownDoseTime || unknown[key]?.contains(event.eventType) == true else { return event }
            var copy = event
            copy.fallbackSessionDate = StudioSessionDateIdentity.validatedSessionDate(key)
            copy.occurredAtUTC = nil
            copy.timePrecision = "unknown"
            return copy
        }
    }

    func build(
        sessions: [DoseSession],
        events: [DoseEvent],
        supplementsBySessionDate: [String: InsightSessionSupplement] = [:],
        validationFlagsBySessionDate: [String: [String]] = [:]
    ) -> [InsightSession] {
        var sessionsByNight: [String: DoseSession] = [:]
        for session in sessions {
            sessionsByNight[StudioSessionDateIdentity.key(for: session, events: events)] = session
        }

        let groupedEvents = Dictionary(grouping: events) { event in
            StudioSessionDateIdentity.key(for: event)
        }

        let allKeys = Set(sessionsByNight.keys).union(groupedEvents.keys).union(supplementsBySessionDate.keys)
        return allKeys.compactMap { key in
            buildSession(
                key: key,
                session: sessionsByNight[key],
                events: groupedEvents[key] ?? [],
                supplement: supplementsBySessionDate[key],
                validationFlags: validationFlagsBySessionDate[key] ?? []
            )
        }
        .sorted { $0.sessionDate > $1.sessionDate }
    }

    private func buildSession(
        key: String,
        session: DoseSession?,
        events: [DoseEvent],
        supplement: InsightSessionSupplement?,
        validationFlags: [String]
    ) -> InsightSession? {
        // Date-grouped source rows remain imported, but cannot establish one session's facts.
        guard !key.hasPrefix("unplaced:"), supplement?.excludesDerivedAnalytics != true else { return nil }
        var untimed = supplement?.unknownDoseTypes ?? []
        untimed.formUnion(events.filter(\.unknownDoseTime).map(\.eventType))
        if session?.adherenceFlag == "taken_time_unknown" { untimed.insert(.dose2_taken) }
        let unknownFirst = untimed.contains(.dose1_taken), unknownSecond = untimed.contains(.dose2_taken)
        let sortedEvents = events.sorted { ($0.occurredAtUTC ?? .distantFuture) < ($1.occurredAtUTC ?? .distantFuture) }
        let mappedEvents = sortedEvents.map {
            InsightEvent(
                id: $0.id,
                type: $0.eventType,
                kind: InsightDoseEventKind(eventType: $0.eventType),
                timestamp: untimed.contains($0.eventType) ? nil : $0.occurredAtUTC,
                sourceRecordId: $0.sourceRecordId,
                details: $0.details
            )
        }

        let first = mappedEvents.first { $0.kind == .dose1 }?.timestamp
        let second = mappedEvents.first { $0.kind == .dose2 }?.timestamp
        let dose1Time = unknownFirst ? nil : first ?? supplement?.dose1TimeUTC ?? session?.startedUTC
        let dose2Time = unknownSecond ? nil : second ?? supplement?.dose2TimeUTC ?? session?.endedUTC
        let dose2Skipped = mappedEvents.contains(where: { $0.kind == .dose2Skipped })
            || session?.adherenceFlag == "explicitly_skipped"
            || (!unknownSecond && session?.adherenceFlag == "missed")
        let snoozeCount = mappedEvents.filter { $0.kind == .snooze }.count
        let timed = mappedEvents.compactMap(\.timestamp)
        let startedAt = unknownFirst ? nil : session?.startedUTC ?? timed.first
        let endedAt = unknownSecond ? nil : session?.endedUTC ?? timed.last
        // Strip dependent estimates only in the derived session. Preserve the imported bundle verbatim.
        var context = supplement?.context
        var diary = supplement?.collectedNight
        if unknownFirst {
            context?.lateMealMinutesBeforeDose1 = nil
            context?.caffeineMinutesBeforeDose1 = nil
            context?.alcoholMinutesBeforeDose1 = nil
            context?.exerciseMinutesBeforeDose1 = nil
            context?.napMinutesBeforeDose1 = nil
            context?.screenMinutesBeforeDose1 = nil
            diary?.lastFoodToDose1Minutes = nil
        }
        if unknownSecond {
            context?.lateMealMinutesBeforeDose2 = nil
            diary?.lastFoodToDose2Minutes = nil
            diary?.estimatedSleepAfterDose2Minutes = nil
            diary?.sleepAfterDose2CoveredMinutes = nil
            diary?.sleepAfterDose2IntervalMinutes = nil
            diary?.sleepAfterDose2FinalWakeAt = nil
            diary?.sleepAfterDose2Source = nil
        }
        let sleepEfficiency = session?.sleepEfficiency ?? supplement?.whoop?.sleepEfficiency
        let whoopRecovery = session?.whoopRecovery ?? supplement?.whoop?.recoveryScore.map { Int($0.rounded()) }
        let averageHeartRate = session?.avgHR ?? supplement?.healthKit?.averageHeartRate

        guard session != nil || !mappedEvents.isEmpty || supplement != nil else {
            return nil
        }

        var result = InsightSession(
            id: key,
            sessionDate: key,
            startedAt: startedAt,
            endedAt: endedAt,
            dose1Time: dose1Time,
            dose2Time: dose2Time,
            dose2Skipped: dose2Skipped,
            snoozeCount: snoozeCount,
            adherenceFlag: session?.adherenceFlag,
            sleepEfficiency: sleepEfficiency,
            whoopRecovery: whoopRecovery,
            averageHeartRate: averageHeartRate,
            notes: session?.notes,
            events: mappedEvents,
            preSleep: supplement?.preSleep,
            morning: supplement?.morning,
            medications: supplement?.medications ?? [],
            checkInSubmissions: supplement?.checkInSubmissions ?? [],
            context: context,
            collectedNight: diary,
            healthKit: supplement?.healthKit,
            whoop: supplement?.whoop,
            rawEvents: supplement?.rawEvents ?? [],
            normalizedEvents: supplement?.normalizedEvents ?? [],
            sourceAvailability: supplement?.sourceAvailability,
            metricProvenance: supplement?.metricProvenance ?? [:],
            dataQualityFlags: supplement?.dataQualityFlags ?? [],
            exportExclusionReasons: supplement?.exportExclusionReasons ?? [],
            validationFlags: validationFlags + (supplement?.doseTimingReview.map { $0.status == "needs_review" ? ["Dose timing review: " + $0.reason] : [] } ?? [])
        )
        result.dose1TimeUnknown = unknownFirst
        result.dose2TimeUnknown = unknownSecond
        result.doseTimingReview = supplement?.doseTimingReview
        return result
    }

}
