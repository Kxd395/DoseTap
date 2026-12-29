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
    private func pair(unknown: Set<Int> = []) throws -> CloudDashboardSnapshot {
        let rows = [1, 2].map { slot -> [String: Any] in
            var fields = ["id": "d\(slot)", "session_id": "night", "session_date": "2027-01-14",
                "event_type": slot == 1 ? "Dose 1 Taken" : "dose2_taken",
                "timestamp": slot == 1 ? "2027-01-14T22:00:00Z" : "2027-01-15T00:45:00Z"]
            if unknown.contains(slot) { fields["metadata"] = #"{"time_precision":"unknown","amount_mg":2500}"# }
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
