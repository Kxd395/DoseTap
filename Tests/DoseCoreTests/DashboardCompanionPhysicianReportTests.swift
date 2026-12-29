import XCTest
@testable import DoseCore

final class DashboardCompanionPhysicianReportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func source(_ rows: [[String: Any]] = [], sequence: UInt64 = 4, daytime: [[String: Any]] = []) throws -> CloudDashboardSnapshot {
        .init(sourceID: "synthetic", sequence: sequence, capturedAt: now, sections: try DashboardDataset.allCases.map {
            let values = $0 == .doseEvents ? rows : $0 == .daytimeDiary ? daytime : []
            return .init(dataset: $0, rows: try JSONSerialization.data(withJSONObject: values), rowCount: values.count)
        })
    }
    private func dose(time: String? = "2027-01-15T01:00:00Z") -> [String: Any] {
        var fields = ["id": "dose", "session_id": "night", "session_date": "2027-01-15", "event_type": "dose1"]
        fields["timestamp"] = time
        return ["sourceTable": "dose_events", "columns": fields.mapValues { ["type": "text", "text": $0] }]
    }
    private func period() throws -> PhysicianReportPeriod {
        try .resolve(.sixMonths, ledger: .init(), asOf: now, timeZone: TimeZone(secondsFromGMT: 0)!)
    }
    private func pair(unknown: Set<Int> = [], approximate: Set<Int> = []) throws -> CloudDashboardSnapshot {
        let rows = [1, 2].map { slot -> [String: Any] in
            var fields = ["id": "d\(slot)", "session_id": "night", "session_date": "2027-01-14",
                "event_type": slot == 1 ? "Dose 1 Taken" : "dose2_taken",
                "timestamp": slot == 1 ? "2027-01-14T22:00:00Z" : "2027-01-15T00:45:00Z"]
            if unknown.contains(slot) {
                fields["metadata"] = #"{"time_precision":"unknown","amount_mg":2500}"#
            } else if approximate.contains(slot) {
                fields["metadata"] = #"{"time_precision":"approximate","amount_mg":2500}"#
            }
            return ["sourceTable": "dose_events", "columns": fields.mapValues { ["type": "text", "text": $0] }]
        }
        var raw = try source(rows)
        raw.doseReviews = [.init(version: 1, observationID: "session:night", sessionID: "night",
            treatmentDate: "2027-01-14", revisionID: UUID(), recordedAt: now, confirmedCount: 2,
            historicalPlanCount: nil, secondNotTaken: false, evidenceIDs: ["d1", "d2"])]
        return try JSONDecoder().decode(CloudDashboardSnapshot.self, from: JSONEncoder().encode(raw))
    }

    private func preview(_ raw: CloudDashboardSnapshot, start: Date, end: Date, partial: Bool) throws -> PhysicianReportSnapshot {
        let report = try DashboardCompanionProjection(snapshot: raw, now: now)
        var inspection = DashboardInspectionState()
        inspection.includePartialMetrics = partial
        let period = try PhysicianReportPeriod.resolve(.custom(start: start, endExclusive: end),
            ledger: .init(), asOf: now, timeZone: .gmt)
        let result = try DashboardCompanionPhysicianReport(snapshot: raw, report: report, nights: report.nights,
            period: period, inspection: inspection, filterDescription: "All", appVersion: "test")
        try result.preview.validate()
        return result.preview
    }

    func testStoredUnknownAnchorsRemainAdministrationsWithoutReplayOrPhysicianTiming() throws {
        let cases: [Set<Int>] = [[1], [2], [1, 2]]
        for slots in cases {
            let raw = try pair(unknown: slots)
            let summary = try DashboardReportProjection(snapshot: raw, now: now)
            let day = try XCTUnwrap(summary.doseDays.first)
            XCTAssertEqual(summary.doseEventCount, 2)
            XCTAssertEqual(day.state, .timeUnknown)
            XCTAssertEqual(Set(day.sourceRecordIDs), ["d1", "d2"])
            XCTAssertEqual(day.doseSessionID, "night")
            XCTAssertEqual(day.dose1At == nil, slots.contains(1))
            XCTAssertEqual(day.dose2At == nil, slots.contains(2))
            XCTAssertEqual(summary.validDosePairCount, 0)
            XCTAssertTrue(DashboardReportStatistics(days: [day]).values.isEmpty)
            let projection = try DashboardCompanionProjection(snapshot: raw, now: now)
            let night = try XCTUnwrap(projection.nights.first)
            XCTAssertEqual(night.pattern.pattern, .twoReported)
            XCTAssertEqual(night.pattern.reportedCount, 2)
            XCTAssertTrue(night.pattern.countComplete)
            XCTAssertEqual(night.pattern.interval.reason, "occurrence_time_missing")
            XCTAssertEqual(night.pattern.postDose2State, slots.contains(2) ? .unavailable : .available)
            let replay = projection.replay(for: night, timeZone: .gmt, filterDescription: "All")
            XCTAssertEqual(Set(replay.markers.compactMap(\.sourceRecordID)), Set([1, 2].filter { !slots.contains($0) }.map { "d\($0)" }))
            XCTAssertNil(replay.interval(.dose1ToDose2).minutes)
            let result = try preview(raw, start: now.addingTimeInterval(-86400), end: now, partial: true)
            let interval = try XCTUnwrap(result.observations.first { $0.metricID == "dose.interval" })
            XCTAssertEqual(Set(interval.recordIDs), ["d1", "d2"])
            XCTAssertNil(interval.value)
            XCTAssertEqual(interval.observedAt == nil, slots.contains(1))
            XCTAssertFalse(interval.detail.contains("165"))
            XCTAssertTrue(result.summaries.allSatisfy { $0.numericContributionCount == 0 })
            XCTAssertTrue(result.detailCSV.contains("occurrence_time_missing"))
            XCTAssertNil(day.chartPointAccessibilityLabel)
            XCTAssertEqual(day.summaryIntervalLabel, "Time unknown")
            for slot in [1, 2] {
                let ui = day.doseTimePresentation(slot: slot, timeZone: .gmt, locale: Locale(identifier: "en_US_POSIX"))
                XCTAssertEqual(ui.isUnknown, slots.contains(slot))
                if slots.contains(slot) {
                    XCTAssertEqual(ui.displayValue, "Taken, time unknown")
                    XCTAssertTrue(ui.accessibilityLabel.contains("time unknown"))
                }
            }
        }
    }

    func testApproximateEndpointsPreservePrecisionAndIDsWithoutExactSpacingOrPhysicianTiming() throws {
        let posix = Locale(identifier: "en_US_POSIX")
        for slots in [[1], [2], [1, 2]].map(Set.init) {
            let raw = try pair(approximate: slots)
            let summary = try DashboardReportProjection(snapshot: raw, now: now)
            let day = try XCTUnwrap(summary.doseDays.first)
            XCTAssertEqual(summary.doseEventCount, 2)
            XCTAssertEqual(summary.validDosePairCount, 0)
            XCTAssertEqual(day.state, .approximateTime)
            XCTAssertNil(day.intervalMinutes)
            XCTAssertEqual(Set(day.sourceRecordIDs), ["d1", "d2"])
            XCTAssertEqual(day.doseSessionID, "night")
            XCTAssertNotNil(day.dose1At)
            XCTAssertNotNil(day.dose2At)
            XCTAssertEqual(day.dose1Precision, slots.contains(1) ? .approximate : .exact)
            XCTAssertEqual(day.dose2Precision, slots.contains(2) ? .approximate : .exact)
            XCTAssertEqual(day.dose1TimeApproximate, slots.contains(1))
            XCTAssertEqual(day.dose2TimeApproximate, slots.contains(2))
            XCTAssertFalse(day.dose1TimeUnknown)
            XCTAssertFalse(day.dose2TimeUnknown)
            let stats = DashboardReportStatistics(days: [day])
            XCTAssertTrue(stats.values.isEmpty)
            XCTAssertNil(stats.median)
            XCTAssertNil(stats.mean)
            XCTAssertTrue(stats.months.isEmpty)
            XCTAssertEqual(stats.count(.approximateTime), 1)
            XCTAssertEqual(stats.count(.paired), 0)
            XCTAssertNil(day.chartPointAccessibilityLabel)
            XCTAssertEqual(day.summaryIntervalLabel, "Approximate time")
            XCTAssertTrue(day.detailSpacingHeadline.contains("approximate time"))
            XCTAssertTrue(day.summaryAccessibilityLabel.contains("Excluded from exact spacing"))
            for slot in [1, 2] {
                let ui = day.doseTimePresentation(slot: slot, timeZone: .gmt, locale: posix)
                XCTAssertEqual(ui.precision, slots.contains(slot) ? .approximate : .exact)
                XCTAssertEqual(ui.isApproximate, slots.contains(slot))
                if slots.contains(slot) {
                    XCTAssertTrue(ui.displayValue.hasPrefix("Approximate · "))
                    XCTAssertTrue(ui.accessibilityLabel.contains("approximate time"))
                    XCTAssertTrue(ui.accessibilityLabel.contains("Excluded from exact spacing"))
                } else {
                    XCTAssertFalse(ui.displayValue.contains("Approximate"))
                    XCTAssertTrue(ui.accessibilityLabel.contains("exact time"))
                }
            }
            let projection = try DashboardCompanionProjection(snapshot: raw, now: now)
            let night = try XCTUnwrap(projection.nights.first)
            XCTAssertEqual(night.pattern.pattern, .twoReported)
            XCTAssertEqual(night.pattern.reportedCount, 2)
            XCTAssertTrue(night.pattern.countComplete)
            XCTAssertNil(night.pattern.interval.value)
            XCTAssertEqual(night.pattern.interval.state, .unavailable)
            XCTAssertEqual(night.pattern.interval.reason, "occurrence_time_approximate")
            XCTAssertTrue(night.pattern.pairIDs.isEmpty)
            XCTAssertEqual(Set(night.pattern.evidenceIDs), ["d1", "d2"])
            XCTAssertEqual(Set(night.sourceRecordIDs), ["d1", "d2"])
            XCTAssertEqual(night.pattern.postDose2State, slots.contains(2) ? .unavailable : .available)
            for slot in [1, 2] {
                let admin = try XCTUnwrap(night.administrations.first { $0.slot == slot })
                XCTAssertEqual(admin.id, "d\(slot)")
                XCTAssertNotNil(admin.occurredAt)
                XCTAssertEqual(admin.precision, slots.contains(slot) ? .approximate : .exact)
                XCTAssertEqual(admin.exactOccurredAt == nil, slots.contains(slot))
            }
            let timing = night.doseTimingPresentation(timeZone: .gmt, locale: posix)
            XCTAssertNil(timing.chartIntervalLabel)
            XCTAssertTrue(timing.summary.contains("Approximate · "))
            XCTAssertTrue(timing.summary.contains("approximate time"))
            XCTAssertTrue(timing.accessibilityLabel.contains("approximate time"))
            XCTAssertTrue(timing.accessibilityLabel.contains("excluded from exact spacing"))
            let replay = projection.replay(for: night, timeZone: .gmt, filterDescription: "All")
            XCTAssertEqual(Set(replay.markers.compactMap(\.sourceRecordID)), Set([1, 2].filter { !slots.contains($0) }.map { "d\($0)" }))
            XCTAssertNil(replay.interval(.dose1ToDose2).minutes)
            let work = try DashboardCompanionWorkContext(report: projection, nights: projection.nights, basis: .confirmed, metric: .doseInterval, includePartial: true)
            let workRow = try XCTUnwrap(work.rows.first)
            XCTAssertNil(workRow.eligibleValue(includePartial: true))
            XCTAssertEqual(workRow.metric.reason, "occurrence_time_approximate")
            XCTAssertEqual(Set(workRow.sourceRecordIDs), ["d1", "d2"])
            for partial in [false, true] {
                let result = try preview(raw, start: now.addingTimeInterval(-86400), end: now, partial: partial)
                let interval = try XCTUnwrap(result.observations.first { $0.metricID == "dose.interval" })
                XCTAssertEqual(Set(interval.recordIDs), ["d1", "d2"])
                XCTAssertNil(interval.value)
                XCTAssertEqual(interval.state, .unavailable)
                XCTAssertEqual(interval.observedAt == nil, slots.contains(1))
                XCTAssertFalse(interval.detail.contains("165"))
                XCTAssertTrue(interval.detail.contains("occurrence_time_approximate"))
                XCTAssertTrue(interval.detail.contains("time_precision=approximate"))
                let count = try XCTUnwrap(result.observations.first { $0.metricID == "dose.reported-count" })
                XCTAssertNil(count.value)
                XCTAssertNil(count.observedAt)
                XCTAssertTrue(count.detail.contains("time_precision=approximate"))
                XCTAssertTrue(result.summaries.allSatisfy { $0.numericContributionCount == 0 })
                XCTAssertTrue(result.monthlySummaries.allSatisfy { $0.numericContributionCount == 0 })
                XCTAssertTrue(result.detailCSV.contains("occurrence_time_approximate"))
                XCTAssertTrue(result.detailCSV.contains("time_precision=approximate"))
            }
        }

        // Mixed unknown + approximate retains both precision labels without exact spacing.
        for (unknownSlots, approxSlots): (Set<Int>, Set<Int>) in [([1], [2]), ([2], [1])] {
            let raw = try pair(unknown: unknownSlots, approximate: approxSlots)
            let day = try XCTUnwrap(DashboardReportProjection(snapshot: raw, now: now).doseDays.first)
            XCTAssertEqual(day.state, .timeUnknown)
            XCTAssertNil(day.intervalMinutes)
            XCTAssertEqual(day.dose1Precision, unknownSlots.contains(1) ? .unknown : .approximate)
            XCTAssertEqual(day.dose2Precision, unknownSlots.contains(2) ? .unknown : .approximate)
            XCTAssertNil(day.chartPointAccessibilityLabel)
            let uSlot = try XCTUnwrap(unknownSlots.first)
            let aSlot = try XCTUnwrap(approxSlots.first)
            XCTAssertEqual(day.doseTimePresentation(slot: uSlot, timeZone: .gmt, locale: posix).displayValue, "Taken, time unknown")
            XCTAssertTrue(day.doseTimePresentation(slot: aSlot, timeZone: .gmt, locale: posix).displayValue.hasPrefix("Approximate · "))
            let night = try XCTUnwrap(DashboardCompanionProjection(snapshot: raw, now: now).nights.first)
            XCTAssertEqual(night.pattern.interval.reason, "occurrence_time_missing")
            XCTAssertEqual(night.pattern.postDose2State, .unavailable)
        }

        // Exact control retains numeric eligibility, chart label, and exact accessibility wording.
        let exactRaw = try pair()
        let exactSummary = try DashboardReportProjection(snapshot: exactRaw, now: now)
        let exactDay = try XCTUnwrap(exactSummary.doseDays.first)
        XCTAssertEqual(exactSummary.validDosePairCount, 1)
        XCTAssertEqual(exactDay.state, .paired)
        XCTAssertEqual(exactDay.intervalMinutes, 165)
        XCTAssertEqual(exactDay.dose1Precision, .exact)
        XCTAssertEqual(exactDay.dose2Precision, .exact)
        XCTAssertEqual(exactDay.chartPointAccessibilityLabel, "2027-01-14: exact dose spacing 2h 45m")
        XCTAssertEqual(exactDay.summaryIntervalLabel, "2h 45m")
        XCTAssertFalse(exactDay.doseTimePresentation(slot: 1, timeZone: .gmt, locale: posix).displayValue.contains("Approximate"))
        XCTAssertTrue(exactDay.doseTimePresentation(slot: 2, timeZone: .gmt, locale: posix).accessibilityLabel.contains("exact time"))
        XCTAssertEqual(DashboardReportStatistics(days: [exactDay]).values, [165])
        let exactProjection = try DashboardCompanionProjection(snapshot: exactRaw, now: now)
        let exactNight = try XCTUnwrap(exactProjection.nights.first)
        XCTAssertEqual(exactNight.pattern.interval.value, 165)
        XCTAssertEqual(exactNight.pattern.interval.state, .available)
        XCTAssertEqual(exactNight.doseTimingPresentation(timeZone: .gmt, locale: posix).chartIntervalLabel, "2027-01-14: exact dose spacing 2h 45m")
        let exactPreview = try preview(exactRaw, start: now.addingTimeInterval(-86400), end: now, partial: false)
        let exactInterval = try XCTUnwrap(exactPreview.observations.first { $0.metricID == "dose.interval" })
        XCTAssertEqual(exactInterval.value, 165)
        XCTAssertEqual(exactInterval.state, .available)
        XCTAssertEqual(exactPreview.summaries.first { $0.metricID == "dose.interval" }?.numericContributionCount, 1)
    }

    func testIndependentSleepAndAfterDoseSleepRespectApproximateDoseEndpoints() throws {
        let start = now.addingTimeInterval(-7200), end = now.addingTimeInterval(-3600)
        let packet = DashboardSleepEvidence(queryStart: now.addingTimeInterval(-86400), queryEnd: now,
            completedAt: now, timeZoneID: "UTC", samples: [.init(sampleID: "sample", start: start, end: end,
                rawCategory: 1, stage: .asleep, origin: .init(sourceName: "Watch", bundleIdentifier: nil))])
        for slots in [[1], [2], [1, 2]].map(Set.init) {
            var raw = try pair(approximate: slots)
            let index = try XCTUnwrap(raw.sections.firstIndex { $0.dataset == .appleHealth })
            raw.sections[index] = try packet.section()
            raw.sleepEpisodes = [.init(episodeID: "apple-health:matched", treatmentDate: "2027-01-14", source: "Watch",
                sessionID: "night", associationRevision: UUID(), intervals: [.init(start: start, end: end, asleep: true)],
                bedTime: nil, sleepOnset: start, finalWake: end, observationEnd: end, finalWakeBasis: "last_observed_sleep_end",
                derivationVersion: "primary_episode_boundary_v2", totalSleepMinutes: 60,
                queryStart: packet.queryStart, queryEnd: now, completedAt: now, timeZoneID: "UTC")]
            let report = try preview(raw, start: packet.queryStart, end: now, partial: true)
            let sleep = try XCTUnwrap(report.observations.first { $0.metricID == "sleep.mainProviderEpisode" })
            let after = try XCTUnwrap(report.observations.first { $0.metricID == "sleep.observedAfterDose2" })
            let interval = try XCTUnwrap(report.observations.first { $0.metricID == "dose.interval" })
            XCTAssertEqual(sleep.value, 60)
            XCTAssertNil(interval.value)
            XCTAssertEqual(after.value, slots.contains(2) ? nil : 60)
            XCTAssertEqual(after.observedAt == nil, slots.contains(2))
        }
    }

    func testSplitDosePairUsesBothExclusiveReportEndpointsEvenWithPartialEnabled() throws {
        let raw = try pair()
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-14T22:00:00Z"))
        let second = first.addingTimeInterval(165 * 60)
        for partial in [false, true] {
            for offset in [-2700.0, -1, 0, 1] {
                let result = try preview(raw, start: first, end: second.addingTimeInterval(offset), partial: partial)
                let interval = try XCTUnwrap(result.observations.first { $0.metricID == "dose.interval" })
                XCTAssertEqual(interval.state, offset > 0 ? .available : .partial)
                XCTAssertEqual(interval.value, offset > 0 ? 165 : nil)
                XCTAssertEqual(Set(interval.recordIDs), ["d1", "d2"])
                if offset <= 0 { XCTAssertTrue(interval.detail.contains("165")) }
                for summaries in [result.summaries, result.monthlySummaries] {
                    for metric in ["dose.interval", "dose.reported-count"] {
                        let row = try XCTUnwrap(summaries.first { $0.metricID == metric })
                        XCTAssertEqual(row.numericContributionCount, offset > 0 ? 1 : 0)
                    }
                }
            }
            let clipped = try preview(raw, start: first.addingTimeInterval(1), end: now, partial: partial)
            XCTAssertTrue(clipped.summaries.allSatisfy { $0.numericContributionCount == 0 })
        }
    }

    func testIndependentSleepAndAfterDoseSleepRespectTheirOwnBoundaries() throws {
        let start = now.addingTimeInterval(-7200), end = now.addingTimeInterval(-3600)
        let packet = DashboardSleepEvidence(queryStart: now.addingTimeInterval(-86400), queryEnd: now,
            completedAt: now, timeZoneID: "UTC", samples: [.init(sampleID: "sample", start: start, end: end,
                rawCategory: 1, stage: .asleep, origin: .init(sourceName: "Watch", bundleIdentifier: nil))])
        for unknown in [false, true] {
            var raw = try pair(unknown: unknown ? [2] : [])
            let index = try XCTUnwrap(raw.sections.firstIndex { $0.dataset == .appleHealth })
            raw.sections[index] = try packet.section()
            raw.sleepEpisodes = [.init(episodeID: "apple-health:matched", treatmentDate: "2027-01-14", source: "Watch",
                sessionID: "night", associationRevision: UUID(), intervals: [.init(start: start, end: end, asleep: true)],
                bedTime: nil, sleepOnset: start, finalWake: end, observationEnd: end, finalWakeBasis: "last_observed_sleep_end",
                derivationVersion: "primary_episode_boundary_v2", totalSleepMinutes: 60,
                queryStart: packet.queryStart, queryEnd: now, completedAt: now, timeZoneID: "UTC")]
            for cutoff in [end, end.addingTimeInterval(1)] {
                let report = try preview(raw, start: packet.queryStart, end: cutoff, partial: true)
                let sleep = try XCTUnwrap(report.observations.first { $0.metricID == "sleep.mainProviderEpisode" })
                let after = try XCTUnwrap(report.observations.first { $0.metricID == "sleep.observedAfterDose2" })
                XCTAssertEqual(sleep.value, cutoff > end ? 60 : nil)
                XCTAssertEqual(after.value, !unknown && cutoff > end ? 60 : nil)
                XCTAssertTrue(sleep.recordIDs.contains("apple-health:matched"))
            }
        }
    }

    func testMissingPeriodAndMixedCaptureFailClosed() throws {
        let raw = try source([dose()]), report = try DashboardCompanionProjection(snapshot: raw, now: now)
        XCTAssertThrowsError(try DashboardCompanionPhysicianReport(snapshot: raw, report: report, nights: report.nights,
            period: nil, inspection: .init(), filterDescription: "All", appVersion: "test"))
        XCTAssertThrowsError(try DashboardCompanionPhysicianReport(snapshot: source(sequence: 5), report: report,
            nights: report.nights, period: period(), inspection: .init(), filterDescription: "All", appVersion: "test"))
    }
    func testSelectedIdentityValidationAndNoInventedMidnight() throws {
        let raw = try source([dose(time: nil)]), report = try DashboardCompanionProjection(snapshot: raw, now: now)
        let result = try DashboardCompanionPhysicianReport(snapshot: raw, report: report, nights: report.nights,
            period: period(), inspection: .init(), filterDescription: "All", appVersion: "test")
        XCTAssertTrue(result.preview.observations.allSatisfy { $0.observedAt == nil })
        XCTAssertTrue(result.preview.summaries.allSatisfy { $0.numericContributionCount == 0 })
        XCTAssertThrowsError(try DashboardCompanionPhysicianReport(snapshot: raw, report: report,
            nights: report.nights + report.nights, period: period(), inspection: .init(), filterDescription: "All", appVersion: "test"))
    }
    func testFrozenReportRetainsCoverageAndExportParity() throws {
        let raw = try source([dose()]), report = try DashboardCompanionProjection(snapshot: raw, now: now)
        var inspection = DashboardInspectionState(); inspection.includePartialMetrics = true
        let result = try DashboardCompanionPhysicianReport(snapshot: raw, report: report, nights: report.nights,
            period: period(), inspection: inspection, filterDescription: "Selected nights", appVersion: "test")
        try result.preview.validate()
        XCTAssertEqual(result.preview.includePartialMetrics, true)
        XCTAssertTrue(result.preview.monthlyCoverage.contains { $0.observationCount == 0 })
        XCTAssertTrue(result.preview.coverageDescription.contains("Independent daytime"))
        XCTAssertTrue(result.preview.coverageDescription.contains("WHOOP sleep/recovery metrics are unavailable"))
        XCTAssertTrue(result.preview.contexts!.flatMap(\.lines).contains { $0.contains("sequence 4") })
        XCTAssertTrue(result.preview.notes.isEmpty)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(PhysicianReportSnapshot.self, from: result.preview.jsonData())
        XCTAssertEqual(decoded, result.preview)
        XCTAssertTrue(result.preview.detailCSV.contains("dose.interval"))
        XCTAssertTrue(result.preview.summaryCSV.contains("Selected nights"))
        XCTAssertTrue(result.preview.reviewText.contains(result.preview.id.uuidString))
    }
    func testIndependentDaytimeScopeAndMissingnessArePreserved() throws {
        let entry = try DaytimeCheckIn(assessedAt: now.addingTimeInterval(-100), recordedAt: now,
            timeZoneIdentifier: "UTC", response: 0)
        let event = try DaytimeEvent(kind: .struggling, occurredAt: now.addingTimeInterval(-90), recordedAt: now,
            timeZoneIdentifier: "UTC", note: "Reported struggle, not reported sleep")
        func row(_ table: String, _ fields: [String: String]) -> [String: Any] {
            ["sourceTable": table, "columns": fields.mapValues { ["type": "text", "text": $0] }]
        }
        let raw = try source(daytime: [
            row("daytime_checkins", ["revision_id": entry.revisionID.uuidString, "observation_id": entry.id.uuidString, "payload": entry.encoded()]),
            row("daytime_events", ["revision_id": event.revisionID.uuidString, "event_id": event.id.uuidString, "payload": event.encoded()])])
        let report = try DashboardCompanionProjection(snapshot: raw, now: now)
        var inspection = DashboardInspectionState(); inspection.dosePatternFilter = .twoReported
        let value = try DashboardCompanionPhysicianReport(snapshot: raw, report: report, nights: [], period: period(),
            inspection: inspection, filterDescription: "Two reported doses", appVersion: "test")
        let rating = try XCTUnwrap(value.preview.observations.first { $0.metricID == entry.instrumentID })
        XCTAssertEqual(rating.value, 0); XCTAssertEqual(rating.state, .available)
        XCTAssertEqual(rating.observedAt, entry.assessedAt)
        XCTAssertTrue(rating.detail.hasPrefix("Source JSON timestamps use seconds since 1970."))
        let retained = try XCTUnwrap(value.preview.observations.first { $0.id == "daytime-event:" + event.revisionID.uuidString })
        XCTAssertTrue(retained.detailOnly == true); XCTAssertTrue(retained.detail.contains("not reported sleep"))
        XCTAssertTrue(retained.detail.hasPrefix("Source JSON timestamps use seconds since 1970."))
        XCTAssertFalse(value.preview.summaries.contains { $0.metricID == retained.metricID })
        XCTAssertTrue(value.preview.coverageDescription.contains("origin/protocol filters are not inherited"))
    }
    func testMatchingHeadersCannotHideChangedSourceRows() throws {
        let raw = try source([dose()]), report = try DashboardCompanionProjection(snapshot: raw, now: now)
        XCTAssertThrowsError(try DashboardCompanionPhysicianReport(snapshot: source(), report: report,
            nights: report.nights, period: period(), inspection: .init(), filterDescription: "All", appVersion: "test"))
        let captured = try DashboardCompanionPhysicianReport(snapshot: raw, report: report,
            nights: report.nights, period: period(), inspection: .init(), filterDescription: "All", appVersion: "test")
        XCTAssertTrue(captured.matches(snapshot: raw, nights: report.nights, period: try period(), inspection: .init(), filterDescription: "All"))
        XCTAssertFalse(captured.matches(snapshot: raw, nights: [], period: try period(), inspection: .init(), filterDescription: "All"))
    }

    func testTimedNapEndingAtTheCutoffRetainsOnlySourceEvidence() throws {
        let start = now.addingTimeInterval(-3600), end = now.addingTimeInterval(-1800)
        for upper: Date? in [end, nil] {
            var diary = NapDiaryDocument()
            let nap = NapEpisode(id: "n", day: "2027-01-15", timeZoneID: "UTC", start: start, end: upper,
                estimatedSleepMinutes: 15, recordedAt: now)
            diary.episodes = [nap]
            let payload = String(decoding: try JSONEncoder().encode(diary), as: UTF8.self)
            let raw = try source(daytime: [["sourceTable": "nap_diary", "columns": [
                "id": ["type": "integer", "integer": 1], "payload": ["type": "text", "text": payload]]]])
            for cutoff in [end, now] {
                let report = try preview(raw, start: start, end: cutoff, partial: true)
                let row = try XCTUnwrap(report.observations.first { $0.metricID == "nap.patient-estimated-sleep" })
                XCTAssertEqual(row.value, upper != nil && cutoff == now ? 15 : nil)
                XCTAssertTrue(row.recordIDs.contains("nap_diary:" + nap.revision.uuidString))
                XCTAssertTrue(row.detail.contains("estimatedSleepMinutes"))
            }
        }
    }

    func testDayOnlyNapDoesNotManufactureOccurrenceAndResolvedDuplicateDoesNotContribute() throws {
        var diary = NapDiaryDocument()
        let original = NapEpisode(id: "original", day: "2027-01-15", timeZoneID: "UTC", estimatedSleepMinutes: 0, recordedAt: now)
        var duplicate = NapEpisode(id: "duplicate", day: "2027-01-15", timeZoneID: "UTC", estimatedSleepMinutes: 20, recordedAt: now)
        duplicate.duplicateOf = original.id; duplicate.reason = "Same reported nap"
        diary.episodes = [original, duplicate]
        let payload = String(decoding: try JSONEncoder().encode(diary), as: UTF8.self)
        let raw = try source(daytime: [["sourceTable": "nap_diary", "columns": ["id": ["type": "integer", "integer": 1], "payload": ["type": "text", "text": payload]]]])
        let report = try DashboardCompanionProjection(snapshot: raw, now: now)
        let result = try DashboardCompanionPhysicianReport(snapshot: raw, report: report, nights: [], period: period(),
            inspection: .init(), filterDescription: "All", appVersion: "test")
        let naps = result.preview.observations.filter { $0.metricID == "nap.patient-estimated-sleep" }
        XCTAssertEqual(naps.count, 2)
        XCTAssertTrue(naps.allSatisfy { $0.observedAt == nil })
        XCTAssertEqual(naps.first { $0.id.contains("nap:original:") }?.value, 0)
        XCTAssertEqual(naps.first { $0.id.contains("nap:duplicate:") }?.state, .notApplicable)
        XCTAssertTrue(result.preview.summaries.allSatisfy { $0.numericContributionCount == 0 })
        XCTAssertTrue(result.preview.contexts!.contains { $0.id == "nap-coverage" })
    }

}
