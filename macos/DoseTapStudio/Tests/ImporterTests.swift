import XCTest
import DoseCore
@testable import DoseTapStudio

/// Test suite for data import functionality
final class ImporterTests: XCTestCase {
    func testReviewedCSVPreservesUnavailableTargetAndTreatmentIdentity() throws {
        let csv = "started_utc,ended_utc,window_target_min,window_actual_min,adherence_flag,whoop_recovery,avg_hr,sleep_efficiency,notes,session_date,session_id\n2026-01-02T23:00:00.000Z,,,,explicitly_skipped,,,,,2026-01-01,stable-session\n"
        let row = try XCTUnwrap(Importer().parseSessionsCSV(csv).first)
        XCTAssertNil(row.windowTargetMin)
        XCTAssertEqual(row.sourceSessionID, "stable-session")
        XCTAssertEqual(StudioSessionDateIdentity.key(for: row, events: []), "2026-01-01")
    }

    func testEventJSONProvenancePreservesUnknownTypesAndLegacyMissingness() throws {
        let base = #"{"kind":"sleep","eventType":"custom_unknown","occurredAtUTC":"2026-09-12T02:00:00Z","details":null,"source":null}"#
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let legacy = try decoder.decode(InsightBundleEvent.self, from: Data(base.utf8))
        XCTAssertNil(legacy.id); XCTAssertNil(legacy.sourceTable); XCTAssertNil(legacy.sessionId)
        XCTAssertNil(legacy.sessionDate); XCTAssertNil(legacy.timestampStoredUTC)
        XCTAssertNil(legacy.createdAtStoredUTC); XCTAssertNil(legacy.colorHex)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(base.utf8)) as? [String: Any])
        object.merge(["id": "stable-event", "sourceTable": "sleep_events", "sessionId": "private-session",
                      "sessionDate": "2026-09-11", "timestampStoredUTC": "2026-09-12T02:00:00.123Z",
                      "createdAtStoredUTC": "2026-09-12 08:00:00", "colorHex": "#ABCDEF"]) { _, new in new }
        let event = try decoder.decode(InsightBundleEvent.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(try decoder.decode(InsightBundleEvent.self, from: encoder.encode(event)), event)
        XCTAssertEqual(event.eventType, "custom_unknown"); XCTAssertEqual(event.id, "stable-event")
        XCTAssertEqual(event.sourceTable, "sleep_events"); XCTAssertEqual(event.sessionId, "private-session")
        XCTAssertEqual(event.timestampStoredUTC, "2026-09-12T02:00:00.123Z")
        XCTAssertEqual(event.createdAtStoredUTC, "2026-09-12 08:00:00"); XCTAssertEqual(event.colorHex, "#ABCDEF")
        XCTAssertNil(event.details); XCTAssertNil(event.source)
        let supplement = InsightSessionSupplement(sessionDate: "2026-09-11", rawEvents: [event], normalizedEvents: [event], preSleep: nil, morning: nil, medications: [])
        let nights = InsightSessionBuilder().build(sessions: [], events: [], supplementsBySessionDate: ["2026-09-11": supplement])
        XCTAssertEqual(nights.first?.rawEvents, [event])
        XCTAssertNil(nights.first?.dose1Time); XCTAssertNil(nights.first?.dose2Time)
        let builder = InsightReportBuilder()
        let reports = [builder.buildSessionCSV(sessions: nights, redaction: .clinicianSafe),
                       builder.buildProviderSummary(sessions: nights, redaction: .clinicianSafe)]
            + InsightRecommendationMode.allCases.map { builder.buildRecommendationPackage(sessions: nights, mode: $0, redaction: .clinicianSafe) }
        for report in reports {
            for privateValue in ["stable-event", "private-session", "2026-09-12T02:00:00.123Z", "2026-09-12 08:00:00"] {
                XCTAssertFalse(report.contains(privateValue))
            }
        }
    }

    func testUnknownOccurrenceRoundTripsThroughReviewedBundleLegacyCSVAndStudioReports() throws {
        let day = "2026-09-11"
        let times = ["2026-09-11T22:00:00Z", "2026-09-12T00:45:00Z"]
        let importer = Importer()
        let legacyHeader = "event_type,occurred_at_utc,details,device_time,id,source_table,session_id,session_date,timestamp_stored_utc"
        let unknown = #"{"time_precision":"unknown","amount_mg":2500}"#
        for slot in [0, 1, 2] {
            let raw: [[String: Any]] = [1, 2].map { i in
                ["id": "d\(i)", "sourceTable": "dose_events", "kind": "dose", "sessionId": "s",
                 "sessionDate": day, "eventType": "dose\(i)", "occurredAtUTC": times[i - 1],
                 "timestampStoredUTC": times[i - 1], "details": slot == i ? unknown : "{}"]
            }
            var group: [String: Any] = ["sessionDate": day, "rawEvents": raw, "normalizedEvents": [],
                "medications": [], "identityResolution": ["version": 1, "status": "resolved", "sessionIds": ["s"], "reasons": []]]
            for i in [1, 2] where slot != i { group["dose\(i)TimeUTC"] = times[i - 1] }
            let original = try JSONSerialization.data(withJSONObject: ["schemaVersion": 3,
                "exportedAtUTC": "2026-09-12T10:00:00Z", "dateGroups": [group]])
            let exported = try StudioDoseTimingExport.prepare(bundleData: original)
            let supplement = try XCTUnwrap(importer.parseInsightsBundle(exported.bundleData).sessions.first)
            let sessions = try importer.parseSessionsCSV(exported.sessionsCSV)
            XCTAssertEqual(supplement.doseTimingReview?.reason, slot == 0 ? "available" : "missing_dose_time")
            let legacySessions = try importer.parseSessionsCSV("""
            started_utc,ended_utc,window_target_min,window_actual_min,adherence_flag,session_date
            2026-09-11T22:00:00.000Z,2026-09-12T00:45:00.000Z,165,165,ok,\(day)
            """)
            for mode in ["current", "legacy", "column-only", "bundle-only"] {
                var csv = [legacyHeader + (mode == "legacy" ? "" : ",time_precision")]
                for i in [1, 2] {
                    let hidden = i == slot
                    let occurrence = hidden && mode == "current" ? "" : times[i - 1]
                    let details = hidden && ["current", "legacy"].contains(mode) ? unknown : "{}"
                    var fields = ["dose\(i)_taken", occurrence, details, day, "d\(i)", "dose_events", "s", day, times[i - 1]]
                    if mode != "legacy" { fields.append(hidden && mode != "bundle-only" ? "unknown" : "") }
                    csv.append(ReportCSV.row(fields))
                }
                let events = try importer.parseEventsCSV(csv.joined(separator: "\n"))
                XCTAssertEqual(events.count, 2)
                if slot != 0 && mode != "bundle-only" {
                    let event = try XCTUnwrap(events.first { $0.sourceRecordId == "d\(slot)" })
                    XCTAssertNil(event.occurredAtUTC)
                    XCTAssertEqual(event.timestampStoredUTC, times[slot - 1])
                }
                let useSupplement = mode == "current" || mode == "bundle-only"
                let nights = InsightSessionBuilder().build(sessions: mode == "current" ? sessions : legacySessions,
                    events: events, supplementsBySessionDate: useSupplement ? [day: supplement] : [:])
                let night = try XCTUnwrap(nights.first)
                XCTAssertEqual(nights.count, 1)
                XCTAssertEqual(night.eventCount, 2)
                XCTAssertEqual(night.dose1Time == nil, slot == 1)
                XCTAssertEqual(night.dose2Time == nil, slot == 2)
                XCTAssertFalse(night.dose2Skipped)
                XCTAssertFalse(night.isMissingOutcome)
                XCTAssertEqual(night.intervalMinutes, slot == 0 ? 165 : nil)
                XCTAssertEqual(night.events.compactMap(\.timestamp).count, slot == 0 ? 2 : 1)
                if slot != 0 {
                    XCTAssertNil(night.anchoredIntervalMinutes)
                    XCTAssertFalse(night.isOnTimeDose2)
                    XCTAssertTrue(night.qualityFlags.contains("Dose \(slot) taken, time unknown"))
                }
                let rows = try ReportCSV.rows(InsightReportBuilder().buildSessionCSV(sessions: nights))
                let row = try XCTUnwrap(rows.dropFirst().first)
                for i in [1, 2] {
                    let col = try XCTUnwrap(rows[0].firstIndex(of: "dose\(i)_utc"))
                    XCTAssertEqual(row[col].isEmpty, i == slot)
                }
                XCTAssertEqual(row[try XCTUnwrap(rows[0].firstIndex(of: "interval_minutes"))], slot == 0 ? "165" : "")
            }
        }
    }

    func testEventCSVProvenanceUsesHeadersAndPreservesText() throws {
        let header = "event_type,occurred_at_utc,details,device_time,color_hex,id,source_table,session_id,session_date,timestamp_stored_utc,created_at_stored_utc"
        let notes = "=literal, \"note\"\r\nnext line"
        let first = ["dose1", "2026-09-12T02:00:00Z", notes, "2026-09-11", "#123456", "event-1", "dose_events", "session-1", "2026-09-11", "2026-09-12T02:00:00Z", "2026-09-12 08:00:00"]
        let second = ["bathroom", "2026-09-12T03:00:00.125Z", "", "2026-09-11", "", "event-2", "sleep_events", "", "2026-09-11", "2026-09-12T03:00:00.125Z", ""]
        let events = try Importer().parseEventsCSV(([header] + [first, second].map(ReportCSV.row)).joined(separator: "\r\n"))
        XCTAssertEqual(events.count, 2)
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.eventType, .dose1_taken); XCTAssertEqual(event.sourceRecordId, "event-1")
        XCTAssertEqual(event.sourceTable, "dose_events"); XCTAssertEqual(event.sessionId, "session-1")
        XCTAssertEqual(event.sessionDate, "2026-09-11"); XCTAssertEqual(event.colorHex, "#123456")
        XCTAssertEqual(event.timestampStoredUTC, "2026-09-12T02:00:00Z")
        XCTAssertEqual(event.createdAtStoredUTC, "2026-09-12 08:00:00"); XCTAssertEqual(event.details, notes)
        XCTAssertNil(events.last?.details); XCTAssertNil(events.last?.sessionId); XCTAssertNil(events.last?.createdAtStoredUTC)
        let restored = try JSONDecoder().decode(DoseEvent.self, from: JSONEncoder().encode(event))
        XCTAssertEqual(restored.sourceRecordId, event.sourceRecordId); XCTAssertNotEqual(restored.id, event.id)
        let legacy = try XCTUnwrap(Importer().parseEventsCSV("event_type,occurred_at_utc,details,device_time\nbathroom,2026-09-12T03:00:00Z,,2026-09-11").first)
        XCTAssertNil(legacy.sourceRecordId); XCTAssertNil(legacy.sourceTable); XCTAssertNil(legacy.sessionId)
        XCTAssertNil(legacy.sessionDate); XCTAssertNil(legacy.timestampStoredUTC)
        XCTAssertNil(legacy.createdAtStoredUTC); XCTAssertNil(legacy.colorHex)
    }

    func testIOSDosePrecisionArchiveRoundTrip() async throws {
        guard let root = ProcessInfo.processInfo.environment["DOSETAP_IOS_PRECISION_FIXTURES"] else {
            throw XCTSkip("Point DOSETAP_IOS_PRECISION_FIXTURES at the four extracted dose-precision-N folders.")
        }
        let importer = Importer(), builder = InsightSessionBuilder()
        for slot in 0...3 {
            let folder = URL(fileURLWithPath: root).appendingPathComponent("dose-precision-\(slot)")
            let bundle = try importer.parseInsightsBundle(XCTUnwrap(importer.loadInsightsBundleData(from: folder)))
            let supplements = Dictionary(uniqueKeysWithValues: bundle.sessions.map { ($0.sessionDate, $0) })
            let events = try await importer.loadEvents(from: folder)
            let sessions = try await importer.loadSessions(from: folder)
            let resolved = builder.resolvedEvents(events, supplements: supplements)
            let nights = builder.build(sessions: sessions, events: resolved, supplementsBySessionDate: supplements)
            let night = try XCTUnwrap(nights.first { $0.sessionDate == "2026-09-11" })
            XCTAssertEqual(Set(night.events.compactMap(\.sourceRecordId)), ["d1", "d2"])
            XCTAssertEqual(night.dose1TimeUnknown, (slot & 1) != 0)
            XCTAssertEqual(night.dose2TimeUnknown, (slot & 2) != 0)
            XCTAssertEqual(night.dose1Time == nil, (slot & 1) != 0)
            XCTAssertEqual(night.dose2Time == nil, (slot & 2) != 0)
            XCTAssertEqual(night.recordedIntervalSeconds, slot == 0 ? 9900 : nil)
            XCTAssertFalse(night.isMissingOutcome)
            let csv = try ReportCSV.rows(InsightReportBuilder().buildSessionCSV(sessions: [night]))
            let row = try XCTUnwrap(csv.dropFirst().first)
            XCTAssertEqual(row[try XCTUnwrap(csv[0].firstIndex(of: "interval_minutes"))], slot == 0 ? "165" : "")
            for index in [1, 2] where (slot & index) != 0 {
                XCTAssertEqual(row[try XCTUnwrap(csv[0].firstIndex(of: "dose\(index)_utc"))], "")
                XCTAssertTrue(row[try XCTUnwrap(csv[0].firstIndex(of: "quality_flags"))].contains("time unknown"))
            }
        }
    }

    func testUnplacedUnknownRemainsRawAndLegacyAnchorOnlyGroupsTheRow() throws {
        let csv = """
        event_type,occurred_at_utc,details,device_time,id,time_precision
        dose2,,,,private-source-id,unknown
        dose2,2026-09-12T00:45:00Z,,,legacy,unknown
        """
        let events = try Importer().parseEventsCSV(csv)
        XCTAssertEqual(events.count, 2)
        let builder = InsightSessionBuilder()
        let resolved = builder.resolvedEvents(events, supplements: [:])
        XCTAssertTrue(resolved.allSatisfy { $0.sessionDate == nil && $0.occurredAtUTC == nil })
        let unplaced = try XCTUnwrap(resolved.first { $0.sourceRecordId == "private-source-id" })
        XCTAssertFalse(StudioSessionDateIdentity.key(for: unplaced).contains("private-source-id"))
        let nights = builder.build(sessions: [], events: resolved)
        XCTAssertEqual(nights.map(\.sessionDate), ["2026-09-11"])
        XCTAssertEqual(nights.first?.events.first?.sourceRecordId, "legacy")
        XCTAssertTrue(nights.first?.dose2TimeUnknown == true)
        XCTAssertNil(nights.first?.dose2Time)
    }

    func testTypedSourceOverridesStaleClocksAndAvailableReviewWithoutLosingDiary() throws {
        let day = "2026-09-11", first = Date(timeIntervalSince1970: 1_800_000_000)
        let second = first.addingTimeInterval(9900)
        let event = DoseEvent(sourceRecordId: "d2", eventType: .dose2_taken, occurredAtUTC: second,
            details: nil, deviceTime: day)
        let source = InsightRawSourceRecord(sourceTable: "dose_events", columns: [
            "event_type": .init(type: "text", text: "dose2", integer: nil, real: nil, blobBase64: nil),
            "metadata": .init(type: "text", text: #"{"time_precision":"unknown"}"#, integer: nil, real: nil, blobBase64: nil)])
        var diary = CollectedNightSummary()
        diary.dose2WakeMethod = "natural"
        diary.estimatedSleepAfterDose2Minutes = 33
        diary.lastFoodToDose1Minutes = 12
        diary.lastFoodToDose2Minutes = 177
        var supplement = InsightSessionSupplement(sessionDate: day, rawSourceRecords: [source],
            dose1TimeUTC: first, dose2TimeUTC: second, preSleep: nil, morning: nil, medications: [], collectedNight: diary)
        supplement.doseTimingReview = .init(version: 1, status: "available", reason: "available",
            derivationVersion: nil, rawIntervalSeconds: 9900, intervalSeconds: 9900)
        let builder = InsightSessionBuilder()
        let resolved = builder.resolvedEvents([event], supplements: [day: supplement])
        XCTAssertNil(resolved.first?.occurredAtUTC)
        let night = try XCTUnwrap(builder.build(sessions: [], events: resolved, supplementsBySessionDate: [day: supplement]).first)
        XCTAssertEqual(night.events.first?.sourceRecordId, "d2")
        XCTAssertNil(night.dose2Time)
        XCTAssertNil(night.recordedIntervalSeconds)
        XCTAssertNil(night.anchoredIntervalMinutes)
        XCTAssertEqual(night.recordedDose2Wake, .natural)
        XCTAssertNil(night.collectedNight?.estimatedSleepAfterDose2Minutes)
        XCTAssertNil(night.collectedNight?.lastFoodToDose2Minutes)
        XCTAssertEqual(night.collectedNight?.lastFoodToDose1Minutes, 12)
        XCTAssertEqual(supplement.collectedNight?.estimatedSleepAfterDose2Minutes, 33)
    }

    func testMedicationStoredMetadataRoundTripsAndLegacyRemainsMissing() throws {
        let base = #"{"id":"med-row","medicationId":"test-med","doseMg":25,"doseUnit":"custom-unit","formulation":"custom-form","takenAtUTC":"2026-09-12T02:00:00Z","notes":"recorded later"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let legacy = try decoder.decode(InsightMedicationSummary.self, from: Data(base.utf8))
        XCTAssertNil(legacy.sessionId)
        XCTAssertNil(legacy.sessionDate)
        XCTAssertNil(legacy.localOffsetMinutes)
        XCTAssertNil(legacy.confirmedDuplicate)
        XCTAssertNil(legacy.createdAtStoredUTC)
        XCTAssertNil(legacy.takenAtStoredUTC)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(base.utf8)) as? [String: Any])
        object.merge(["sessionId": "session-stored", "sessionDate": "2026-09-11", "localOffsetMinutes": -240,
                      "confirmedDuplicate": false, "createdAtStoredUTC": "2026-09-12T08:15:00.125Z",
                      "takenAtStoredUTC": "2026-09-12T02:00:00Z"]) { _, new in new }
        let value = try decoder.decode(InsightMedicationSummary.self, from: JSONSerialization.data(withJSONObject: object))
        let restored = try decoder.decode(InsightMedicationSummary.self, from: encoder.encode(value))
        XCTAssertEqual(restored, value)
        XCTAssertEqual(restored.sessionId, "session-stored")
        XCTAssertEqual(restored.sessionDate, "2026-09-11")
        XCTAssertEqual(restored.localOffsetMinutes, -240)
        XCTAssertEqual(restored.confirmedDuplicate, false)
        XCTAssertEqual(restored.createdAtStoredUTC, "2026-09-12T08:15:00.125Z")
        XCTAssertEqual(restored.takenAtStoredUTC, "2026-09-12T02:00:00Z")
        XCTAssertEqual(restored.doseUnit, "custom-unit")
        XCTAssertEqual(restored.formulation, "custom-form")
        let supplement = InsightSessionSupplement(sessionDate: "2026-09-11", preSleep: nil, morning: nil, medications: [restored])
        let nights = InsightSessionBuilder().build(sessions: [], events: [], supplementsBySessionDate: ["2026-09-11": supplement])
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.medications.first, restored)
        let builder = InsightReportBuilder()
        let safeReports = [builder.buildSessionCSV(sessions: nights, redaction: .clinicianSafe),
                           builder.buildProviderSummary(sessions: nights, redaction: .clinicianSafe)]
            + InsightRecommendationMode.allCases.map { builder.buildRecommendationPackage(sessions: nights, mode: $0, redaction: .clinicianSafe) }
        for report in safeReports {
            XCTAssertFalse(report.contains("session-stored"))
            XCTAssertFalse(report.contains("2026-09-12T08:15:00.125Z"))
            XCTAssertFalse(report.contains("2026-09-12T02:00:00Z"))
        }
    }

    func testInventoryStoredMetadataUsesHeadersAndPreservesQuotedText() throws {
        let notes = "=literal, first line\r\n\"second line\""
        let header = "as_of_utc,bottles_remaining,doses_remaining,estimated_days_left,next_refill_date,notes,source,created_at_stored_utc,medication_name,id"
        let row = ["2026-09-12T08:00:00Z", "2", "28", "14", "2026-09-26T08:00:00.125Z", notes,
                   "active_sqlite", "2026-09-12T09:00:00.250Z", "test, \"med\"", "inventory-row"]
        let value = try XCTUnwrap(Importer().parseInventoryCSV(header + "\r\n" + ReportCSV.row(row)).first)
        XCTAssertEqual(value.sourceRecordId, "inventory-row")
        XCTAssertEqual(value.medicationName, "test, \"med\"")
        XCTAssertEqual(value.createdAtStoredUTC, "2026-09-12T09:00:00.250Z")
        XCTAssertEqual(value.source, "active_sqlite")
        XCTAssertEqual(value.notes, notes)
        XCTAssertNotNil(value.nextRefillDate)
        let restored = try JSONDecoder().decode(InventorySnapshot.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(restored.sourceRecordId, value.sourceRecordId)
        XCTAssertEqual(restored.createdAtStoredUTC, value.createdAtStoredUTC)
        XCTAssertEqual(restored.medicationName, value.medicationName)
        XCTAssertEqual(restored.source, value.source)
        XCTAssertEqual(restored.notes, notes)
        XCTAssertNotEqual(restored.id, value.id) // Runtime identity remains independent of source identity.
    }

    func testCaffeineAmountContractKeepsUnitsAndLegacyArchivesSeparate() throws {
        let base = #"{"completionState":"complete","loggedAtUTC":"2026-09-10T20:00:00Z","stressDrivers":[],"caffeineSources":["coffee"],"sleepAids":[]"#
        let legacy = try JSONDecoder().decode(InsightPreSleepSummary.self, from: Data((base + #", "caffeineLastAmountMg":95}"#).utf8))
        XCTAssertEqual(legacy.caffeineLastAmountMg, 95)
        XCTAssertNil(legacy.caffeineAmounts)
        let current = try JSONDecoder().decode(InsightPreSleepSummary.self, from: Data((base + #", "caffeineLegacyLastAmount":95,"caffeineAmounts":{"version":1,"source":"label_reported","lastVolumeUSFlOz":12.5,"lastCaffeineMg":0}}"#).utf8))
        XCTAssertNil(current.caffeineLastAmountMg)
        XCTAssertEqual(current.caffeineLegacyLastAmount, 95)
        XCTAssertEqual(current.caffeineAmounts?.lastVolumeUSFlOz, 12.5)
        XCTAssertEqual(current.caffeineAmounts?.lastCaffeineMg, 0)
        XCTAssertEqual(try JSONDecoder().decode(InsightPreSleepSummary.self, from: JSONEncoder().encode(current)), current)
    }

    func testHealthBoundaryMetadataRoundTripsAndOldArchivesRemainReadable() throws {
        let base = "\"totalSleepMinutes\":300,\"wakeCount\":1,\"sources\":[\"Watch\"]"
        let metadata = "\"finalWakeUTC\":1000,\"observationEndUTC\":2200,\"finalWakeBasis\":\"observed_sleep_to_awake\",\"derivationVersion\":\"primary_episode_boundary_v2\""
        let value = try JSONDecoder().decode(InsightHealthKitSummary.self, from: Data("{\(base),\(metadata)}".utf8))
        XCTAssertEqual(value.observationEndUTC?.timeIntervalSince(value.finalWakeUTC!), 1200)
        XCTAssertEqual(value.finalWakeBasis, "observed_sleep_to_awake")
        XCTAssertEqual(value.derivationVersion, "primary_episode_boundary_v2")
        XCTAssertEqual(try JSONDecoder().decode(InsightHealthKitSummary.self, from: JSONEncoder().encode(value)), value)
        let legacy = try JSONDecoder().decode(InsightHealthKitSummary.self, from: Data("{\(base)}".utf8))
        XCTAssertNil(legacy.observationEndUTC)
        XCTAssertNil(legacy.finalWakeBasis)
        XCTAssertNil(legacy.derivationVersion)
    }

    func testIOSArchiveRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["DOSETAP_IOS_EXPORT_FIXTURE"] else {
            throw XCTSkip("Set DOSETAP_IOS_EXPORT_FIXTURE to the extracted iOS ExportIntegrityTests attachment.")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let importer = Importer()
        let bundle = try XCTUnwrap(try importer.parseInsightsBundle(Data(contentsOf: folder.appendingPathComponent("insights_bundle.json"))))
        let events = try await importer.loadEvents(from: folder)
        let records = try await importer.loadSessions(from: folder)
        let supplements = Dictionary(uniqueKeysWithValues: bundle.sessions.map { ($0.sessionDate, $0) })
        let nights = InsightSessionBuilder().build(sessions: records, events: events, supplementsBySessionDate: supplements)
        let night = try XCTUnwrap(nights.first { $0.sessionDate == "2026-06-16" })
        XCTAssertEqual(night.checkInSubmissions.count, 3)
        let pre = try XCTUnwrap(bundle.sessions.first { $0.sessionDate == "2026-06-16" }?.preSleep)
        XCTAssertEqual(pre.caffeineAmounts?.lastVolumeUSFlOz, 12.5)
        XCTAssertEqual(pre.caffeineAmounts?.lastCaffeineMg, 0)
        XCTAssertEqual(pre.caffeineAmounts?.source, .labelReported)
        XCTAssertEqual(pre.caffeineLegacyLastAmount, 95)
        XCTAssertNil(pre.caffeineLastAmountMg)
        XCTAssertEqual(night.collectedNight?.lastFoodToDose1Minutes, 155)
        XCTAssertEqual(night.collectedNight?.lastFoodHighFat, true)
        XCTAssertEqual(night.collectedNight?.dose2WakeMethod, "natural")
        XCTAssertEqual(night.collectedNight?.sleepiness0To10, 0)
        XCTAssertNil(night.collectedNight?.estimatedSleepAfterDose2Minutes)
        let csv = try ReportCSV.rows(InsightReportBuilder().buildSessionCSV(sessions: [night]))
        XCTAssertEqual(csv[0].count, csv[1].count)
        XCTAssertEqual(csv[1][try XCTUnwrap(csv[0].firstIndex(of: "sleepiness_0_to_10"))], "0")
        if let medicationPath = ProcessInfo.processInfo.environment["DOSETAP_IOS_MEDICATION_EXPORT_FIXTURE"] {
            let medicationURL = URL(fileURLWithPath: medicationPath).appendingPathComponent("insights_bundle.json")
            let medicationBundle = try importer.parseInsightsBundle(Data(contentsOf: medicationURL))
            let medication = try XCTUnwrap(medicationBundle.sessions.first { $0.sessionDate == "2026-09-11" }?
                .medications.first { $0.id == "med-only" })
            XCTAssertEqual(medication.id, "med-only")
            XCTAssertEqual(medication.doseUnit, "mL")
            XCTAssertEqual(medication.formulation, "liquid")
            XCTAssertEqual(medication.takenAtStoredUTC, "2026-09-11T23:00:00.123Z")
            XCTAssertNil(medication.createdAtStoredUTC)
            XCTAssertNil(medication.sessionId)
        }
        if let eventPath = ProcessInfo.processInfo.environment["DOSETAP_IOS_EVENT_EXPORT_FIXTURE"] {
            let eventFolder = URL(fileURLWithPath: eventPath)
            let eventBundle = try importer.parseInsightsBundle(Data(contentsOf: eventFolder.appendingPathComponent("insights_bundle.json")))
            let session = try XCTUnwrap(eventBundle.sessions.first { $0.sessionDate == "2026-09-11" })
            let keys = session.rawEvents.map { "\($0.sourceTable ?? "")/\($0.id ?? "")" }
            XCTAssertEqual(Set(keys), ["dose_events/shared-id", "dose_events/second-session", "sleep_events/shared-id"])
            XCTAssertEqual(session.normalizedEvents.map { "\($0.sourceTable ?? "")/\($0.id ?? "")" }, keys)
            let dose = try XCTUnwrap(session.rawEvents.first { $0.sourceTable == "dose_events" && $0.id == "shared-id" })
            XCTAssertEqual(dose.timestampStoredUTC, "2026-09-11T23:00:00.123Z"); XCTAssertEqual(dose.createdAtStoredUTC, "2026-09-12 07:50:01")
            XCTAssertEqual(dose.sessionId, "session-a")
            let correction = try XCTUnwrap(session.rawEvents.first { $0.id == "second-session" })
            XCTAssertEqual(correction.timestampStoredUTC, "2026-09-12T01:00:00Z"); XCTAssertEqual(correction.details, "unparsed legacy metadata")
            let sleep = try XCTUnwrap(session.rawEvents.first { $0.sourceTable == "sleep_events" })
            XCTAssertEqual(sleep.eventType, "Future Sleep Event"); XCTAssertEqual(sleep.colorHex, "#ABCDEF")
            XCTAssertNil(sleep.sessionId); XCTAssertNil(sleep.createdAtStoredUTC)
            let typedEvents = try await importer.loadEvents(from: eventFolder)
            XCTAssertEqual(typedEvents.count, 1) // Unsupported types remain in raw JSON, outside typed analytics.
            XCTAssertEqual(typedEvents.first?.sourceRecordId, dose.id)
        }
    }

    func testExportedCSVPreservesMultilineNotesAndFormulaText() throws {
        let notes = "=literal, oil\r\n\"cream\""
        let csv = "event_type,occurred_at_utc,details,device_time\r\n" + ReportCSV.row(["bathroom", "2026-09-07T02:48:00.000Z", notes, "2026-09-06"]) + "\r\n"
        let events = try Importer().parseEventsCSV(csv)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.details, notes)
        XCTAssertThrowsError(try Importer().parseEventsCSV("a,b\nc,\"unfinished"))
    }
    
    func testParseEventsCSV() throws {
        let csvContent = """
        event_type,occurred_at_utc,details,device_time
        dose1_taken,2024-09-07T20:00:00.000Z,Manual entry,2024-09-07T16:00:00-04:00
        dose2_taken,2024-09-07T22:45:00.000Z,,2024-09-07T18:45:00-04:00
        bathroom,2024-09-07T21:30:00.000Z,Quick break,2024-09-07T17:30:00-04:00
        """
        
        let importer = Importer()
        let events = try importer.parseEventsCSV(csvContent)
        
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0].eventType, .dose1_taken)
        XCTAssertEqual(events[1].eventType, .dose2_taken)
        XCTAssertEqual(events[2].eventType, .bathroom)
        XCTAssertEqual(events[0].details, "Manual entry")
        XCTAssertNil(events[1].details)
    }

    func testParseEventsCSVNormalizesLegacyAliases() throws {
        let csvContent = """
        event_type,occurred_at_utc,details,device_time
        dose1,2024-09-07T20:00:00.000Z,,2024-09-07
        dose2,2024-09-07T22:45:00.000Z,,2024-09-07
        lightsout,2024-09-07T19:55:00.000Z,ready,2024-09-07
        """

        let importer = Importer()
        let events = try importer.parseEventsCSV(csvContent)

        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0].eventType, .dose1_taken)
        XCTAssertEqual(events[1].eventType, .dose2_taken)
        XCTAssertEqual(events[2].eventType, .lights_out)
    }
    
    func testParseSessionsCSV() throws {
        let csvContent = """
        started_utc,ended_utc,window_target_min,window_actual_min,adherence_flag,whoop_recovery,avg_hr,sleep_efficiency,notes
        2024-09-07T20:00:00.000Z,2024-09-07T22:45:00.000Z,165,165,ok,75,65,85.5,Good session
        2024-09-06T20:00:00.000Z,2024-09-06T23:00:00.000Z,165,180,late,80,70,90.2,
        """
        
        let importer = Importer()
        let sessions = try importer.parseSessionsCSV(csvContent)
        
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0].windowTargetMin, 165)
        XCTAssertEqual(sessions[0].windowActualMin, 165)
        XCTAssertEqual(sessions[0].adherenceFlag, "ok")
        XCTAssertEqual(sessions[0].whoopRecovery, 75)
        XCTAssertEqual(sessions[1].windowActualMin, 180)
        XCTAssertEqual(sessions[1].adherenceFlag, "late")
    }
    
    func testParseInventoryCSV() throws {
        let csvContent = """
        as_of_utc,bottles_remaining,doses_remaining,estimated_days_left,next_refill_date,notes
        2024-09-07T08:00:00.000Z,2,28,14,2024-09-21T08:00:00.000Z,Good supply
        2024-09-01T08:00:00.000Z,3,42,21,,
        """
        
        let importer = Importer()
        let inventory = try importer.parseInventoryCSV(csvContent)
        
        XCTAssertEqual(inventory.count, 2)
        XCTAssertEqual(inventory[0].bottlesRemaining, 2)
        XCTAssertEqual(inventory[0].dosesRemaining, 28)
        XCTAssertEqual(inventory[0].estimatedDaysLeft, 14)
        XCTAssertEqual(inventory[0].notes, "Good supply")
        XCTAssertEqual(inventory[1].bottlesRemaining, 3)
        XCTAssertNil(inventory[1].notes)
        XCTAssertNil(inventory[0].sourceRecordId)
        XCTAssertNil(inventory[0].medicationName)
        XCTAssertNil(inventory[0].createdAtStoredUTC)
        XCTAssertNil(inventory[0].source)
    }
    
    func testCSVLineParsingWithQuotes() {
        let importer = Importer()
        
        // Test quoted field with comma
        let line1 = #"dose1_taken,2024-09-07T20:00:00.000Z,"Manual entry, user initiated",2024-09-07T16:00:00-04:00"#
        let columns1 = importer.parseCSVLine(line1)
        XCTAssertEqual(columns1.count, 4)
        XCTAssertEqual(columns1[2], "Manual entry, user initiated")
        
        // Test escaped quotes
        let line2 = #"bathroom,2024-09-07T21:30:00.000Z,"Said ""quick break""",2024-09-07T17:30:00-04:00"#
        let columns2 = importer.parseCSVLine(line2)
        XCTAssertEqual(columns2[2], #"Said "quick break""#)
    }

    func testParseInsightsBundleV2WithHealthKitAndWHOOP() throws {
        let json = """
        {
          "schemaVersion" : 2,
          "exportVersion" : "2.2",
          "appVersion" : "1.4.0 (207)",
          "exportedAtUTC" : "2026-03-21T10:00:00Z",
          "timeZoneIdentifier" : "America/New_York",
          "localOffsetMinutes" : -240,
          "consent" : {
            "appleHealthEnabled" : true,
            "appleHealthAvailable" : true,
            "appleHealthAuthorized" : true,
            "whoopEnabled" : true,
            "whoopConnected" : true
          },
          "exportWarnings" : [
            "1 night(s) include session-level data-quality flags."
          ],
          "sessions" : [
            {
              "sessionDate" : "2026-03-20",
              "dose1TimeUTC" : "2026-03-21T03:00:00Z",
              "dose2TimeUTC" : "2026-03-21T05:45:00Z",
              "rawEvents" : [
                {
                  "kind" : "dose",
                  "eventType" : "dose2",
                  "occurredAtUTC" : "2026-03-21T05:45:00Z",
                  "details" : "{\\"source\\":\\"manual\\"}",
                  "source" : "manual",
                  "deviceTime" : "2026-03-20"
                }
              ],
              "normalizedEvents" : [
                {
                  "kind" : "dose",
                  "eventType" : "dose2_taken",
                  "occurredAtUTC" : "2026-03-21T05:45:00Z",
                  "details" : "{\\"source\\":\\"manual\\"}",
                  "source" : "manual",
                  "deviceTime" : "2026-03-20"
                }
              ],
              "sourceAvailability" : {
                "doseEvents" : true,
                "sleepEvents" : false,
                "preSleep" : true,
                "morningCheckIn" : false,
                "medications" : false,
                "healthKit" : true,
                "whoop" : true,
                "alarmDiagnostics" : true
              },
              "metricProvenance" : {
                "dose2_time" : "manual",
                "total_sleep_minutes" : "whoop"
              },
              "dataQualityFlags" : [
                "Dose 2 reason mismatch between live and morning logs"
              ],
              "exportExclusionReasons" : [
                "Dose 2 reason mismatch between live and morning logs"
              ],
              "preSleep" : {
                "sessionId" : "night-1",
                "completionState" : "complete",
                "loggedAtUTC" : "2026-03-21T02:40:00Z",
                "stressLevel" : 3,
                "stressDrivers" : ["schedule"],
                "laterReason" : "late_meal",
                "bodyPain" : "mild",
                "caffeineSources" : ["coffee"],
                "caffeineLastIntakeAtUTC" : "2026-03-21T00:15:00Z",
                "caffeineLastAmountMg" : 120,
                "caffeineDailyTotalMg" : 220,
                "alcohol" : "none",
                "alcoholLastDrinkAtUTC" : null,
                "alcoholLastAmountDrinks" : null,
                "alcoholDailyTotalDrinks" : null,
                "exercise" : "light",
                "exerciseLastAtUTC" : "2026-03-20T23:30:00Z",
                "exerciseDurationMinutes" : 35,
                "napToday" : "yes",
                "napCount" : 1,
                "napTotalMinutes" : 20,
                "napLastEndAtUTC" : "2026-03-20T20:10:00Z",
                "lateMeal" : "yes",
                "lateMealEndedAtUTC" : "2026-03-21T01:30:00Z",
                "screensInBed" : "yes",
                "screensLastUsedAtUTC" : "2026-03-21T02:20:00Z",
                "roomTemp" : "cool",
                "noiseLevel" : "quiet",
                "sleepAids" : ["magnesium"],
                "notes" : "Ran late after work."
              },
              "morning" : null,
              "medications" : [],
              "context" : {
                "nextMorningWeekdayIndex" : 7,
                "nextMorningIsWeekend" : true,
                "scheduledWakeByUTC" : "2026-03-21T10:00:00Z",
                "scheduledWakeMinutesAfterMidnight" : 360,
                "scheduleDayType" : "worklike",
                "previousScheduleDayType" : "offlike",
                "nextScheduleDayType" : "offlike",
                "explicitNightType" : "work_night",
                "explicitWakeType" : "alarm_then_snooze",
                "explicitNextDayDemand" : "shift_13h",
                "explicitDose2WakeMethod" : "alarm",
                "explicitBackToSleepDuration" : "15_30m",
                "alarm" : {
                  "scheduledForUTC" : "2026-03-21T05:45:00Z",
                  "firstFireAtUTC" : "2026-03-21T05:45:02Z",
                  "acknowledgedAtUTC" : "2026-03-21T05:46:10Z",
                  "acknowledgementAction" : "snooze",
                  "followUpDeliveredCount" : 1
                },
                "dose2Outcome" : {
                  "takenSource" : "manual",
                  "takenAmountMg" : 4500,
                  "takenEarly" : false,
                  "takenLate" : false,
                  "liveTakenReason" : "ate_too_late",
                  "morningTakenReason" : "pain_disruption",
                  "takenReason" : "pain_disruption",
                  "hasExtraDose" : false,
                  "skipReason" : null,
                  "skipSource" : null,
                  "reasonMismatch" : true
                },
                "wakeSignal" : "alarm_assisted",
                "wakeFinalLoggedAtUTC" : "2026-03-21T10:35:00Z",
                "snoozeCount" : 2,
                "scheduleMarkers" : ["schedule"],
                "wakeRequirement" : "work",
                "shiftStartAtUTC" : "2026-03-21T12:00:00Z",
                "shiftEndAtUTC" : "2026-03-22T01:00:00Z",
                "nextRequiredWakeAtUTC" : "2026-03-21T10:15:00Z",
                "commuteMinutes" : 45,
                "lateMealType" : "heavy",
                "lateMealEndedAtUTC" : "2026-03-21T01:30:00Z",
                "lateMealMinutesBeforeDose1" : 75,
                "lateMealMinutesBeforeDose2" : 250,
                "caffeineLastIntakeAtUTC" : "2026-03-21T00:15:00Z",
                "caffeineMinutesBeforeDose1" : 150,
                "alcoholLastDrinkAtUTC" : null,
                "alcoholMinutesBeforeDose1" : null,
                "exerciseLastAtUTC" : "2026-03-20T23:30:00Z",
                "exerciseMinutesBeforeDose1" : 195,
                "napLastEndAtUTC" : "2026-03-20T20:10:00Z",
                "napMinutesBeforeDose1" : 395,
                "screensLastUsedAtUTC" : "2026-03-21T02:20:00Z",
                "screenMinutesBeforeDose1" : 25
              },
              "healthKit" : {
                "totalSleepMinutes" : 412.5,
                "ttfwMinutes" : 182,
                "wakeCount" : 3,
                "awakeMinutes" : 32,
                "wakeAfterSleepOnsetMinutes" : 21,
                "inBedMinutes" : 452,
                "coreSleepMinutes" : 245,
                "deepSleepMinutes" : 74,
                "remSleepMinutes" : 93.5,
                "bedTimeUTC" : "2026-03-21T03:10:00Z",
                "sleepOnsetUTC" : "2026-03-21T03:25:00Z",
                "finalWakeUTC" : "2026-03-21T10:30:00Z",
                "averageHeartRate" : 61.2,
                "respiratoryRate" : 14.8,
                "hrvMs" : 48.4,
                "restingHeartRate" : 57.0,
                "sources" : ["Apple Watch", "AutoSleep"]
              },
              "whoop" : {
                "sleepId" : "sleep-1",
                "totalSleepMinutes" : 405,
                "remMinutes" : 92,
                "deepMinutes" : 71,
                "lightMinutes" : 242,
                "awakeMinutes" : 28,
                "inBedMinutes" : 433,
                "disturbanceCount" : 5,
                "sleepEfficiency" : 90.5,
                "sleepPerformance" : 92,
                "sleepConsistency" : 84,
                "respiratoryRate" : 14.4,
                "recoveryScore" : 76,
                "hrvMs" : 52.1,
                "restingHeartRate" : 56,
                "sleepNeedBaselineMinutes" : 430,
                "sleepNeedDebtMinutes" : 20,
                "sleepNeedStrainMinutes" : 14,
                "sleepNeedNapMinutes" : 0,
                "spo2Percentage" : 97,
                "skinTempCelsius" : 0.2
              }
            }
          ]
        }
        """

        let importer = Importer()
        let bundle = try importer.parseInsightsBundle(Data(json.utf8))

        XCTAssertEqual(bundle.schemaVersion, 2)
        XCTAssertEqual(bundle.exportVersion, "2.2")
        XCTAssertEqual(bundle.exportWarnings?.count, 1)
        XCTAssertEqual(bundle.appVersion, "1.4.0 (207)")
        XCTAssertEqual(bundle.timeZoneIdentifier, "America/New_York")
        XCTAssertEqual(bundle.localOffsetMinutes, -240)
        XCTAssertEqual(bundle.consent?.appleHealthAuthorized, true)
        XCTAssertEqual(bundle.consent?.whoopConnected, true)
        XCTAssertEqual(bundle.sessions.count, 1)
        XCTAssertNotNil(bundle.sessions[0].dose1TimeUTC)
        XCTAssertEqual(bundle.sessions[0].rawEvents.count, 1)
        XCTAssertEqual(bundle.sessions[0].normalizedEvents.first?.eventType, "dose2_taken")
        XCTAssertEqual(bundle.sessions[0].sourceAvailability?.alarmDiagnostics, true)
        XCTAssertEqual(bundle.sessions[0].metricProvenance?["total_sleep_minutes"], "whoop")
        XCTAssertEqual(bundle.sessions[0].dataQualityFlags, ["Dose 2 reason mismatch between live and morning logs"])
        XCTAssertEqual(bundle.sessions[0].preSleep?.caffeineLastAmountMg, 120)
        XCTAssertEqual(bundle.sessions[0].context?.wakeSignal, "alarm_assisted")
        XCTAssertEqual(bundle.sessions[0].context?.scheduleDayType, "worklike")
        XCTAssertEqual(bundle.sessions[0].context?.explicitNightType, "work_night")
        XCTAssertEqual(bundle.sessions[0].context?.explicitNextDayDemand, "shift_13h")
        XCTAssertEqual(bundle.sessions[0].context?.alarm?.acknowledgementAction, "snooze")
        XCTAssertEqual(bundle.sessions[0].context?.dose2Outcome?.takenAmountMg, 4500)
        XCTAssertEqual(bundle.sessions[0].context?.dose2Outcome?.liveTakenReason, "ate_too_late")
        XCTAssertEqual(bundle.sessions[0].context?.dose2Outcome?.morningTakenReason, "pain_disruption")
        XCTAssertEqual(bundle.sessions[0].context?.dose2Outcome?.takenReason, "pain_disruption")
        XCTAssertEqual(bundle.sessions[0].context?.dose2Outcome?.reasonMismatch, true)
        XCTAssertEqual(bundle.sessions[0].context?.wakeRequirement, "work")
        XCTAssertEqual(bundle.sessions[0].context?.commuteMinutes, 45)
        XCTAssertEqual(bundle.sessions[0].context?.lateMealType, "heavy")
        XCTAssertEqual(bundle.sessions[0].context?.lateMealMinutesBeforeDose1, 75)
        XCTAssertEqual(bundle.sessions[0].healthKit?.wakeCount, 3)
        XCTAssertEqual(bundle.sessions[0].healthKit?.deepSleepMinutes, 74)
        XCTAssertEqual(bundle.sessions[0].healthKit?.sources, ["Apple Watch", "AutoSleep"])
        XCTAssertEqual(bundle.sessions[0].whoop?.sleepId, "sleep-1")
        XCTAssertEqual(bundle.sessions[0].whoop?.recoveryScore, 76)
        XCTAssertEqual(bundle.sessions[0].whoop?.sleepPerformance, 92)
        XCTAssertEqual(bundle.sessions[0].whoop?.spo2Percentage, 97)
    }

    func testParseInsightsBundlePreservesRawCheckInPayloadsAndFractionalSleepQuality() throws {
        let json = """
        {
          "schemaVersion" : 2,
          "exportVersion" : "2.2",
          "exportedAtUTC" : "2026-06-17T10:00:00Z",
          "sessions" : [
            {
              "sessionDate" : "2026-06-16",
              "dose1TimeUTC" : "2026-06-17T01:15:00Z",
              "dose2TimeUTC" : "2026-06-17T04:45:00Z",
              "rawEvents" : [],
              "normalizedEvents" : [],
              "dataQualityFlags" : [],
              "preSleep" : {
                "sessionId" : "night-raw",
                "completionState" : "complete",
                "loggedAtUTC" : "2026-06-17T00:40:00Z",
                "rawAnswersJson" : "{\\"plannedTotalNightlyMg\\":9000,\\"stressProgression\\":\\"worse\\",\\"painEntries\\":[{\\"area\\":\\"neck\\",\\"severity\\":6}]}",
                "stressLevel" : 3,
                "stressDrivers" : ["work"],
                "laterReason" : "work",
                "bodyPain" : "moderate",
                "caffeineSources" : ["coffee"],
                "caffeineLastIntakeAtUTC" : null,
                "caffeineLastAmountMg" : null,
                "caffeineDailyTotalMg" : null,
                "alcohol" : "none",
                "alcoholLastDrinkAtUTC" : null,
                "alcoholLastAmountDrinks" : null,
                "alcoholDailyTotalDrinks" : null,
                "exercise" : "none",
                "exerciseLastAtUTC" : null,
                "exerciseDurationMinutes" : null,
                "napToday" : "no",
                "napCount" : null,
                "napTotalMinutes" : null,
                "napLastEndAtUTC" : null,
                "lateMeal" : "no",
                "lateMealEndedAtUTC" : null,
                "screensInBed" : "yes",
                "screensLastUsedAtUTC" : null,
                "roomTemp" : "cool",
                "noiseLevel" : "quiet",
                "sleepAids" : [],
                "notes" : null
              },
              "morning" : {
                "submittedAtUTC" : "2026-06-17T11:00:00Z",
                "sleepQuality" : 4.25,
                "rawPhysicalSymptomsJson" : "{\\"painEntries\\":[{\\"area\\":\\"neck\\",\\"severity\\":5}],\\"headacheIntensity\\":2}",
                "rawRespiratorySymptomsJson" : "{\\"congestionBurden\\":\\"mild\\",\\"coughBurden\\":\\"none\\"}",
                "rawSleepTherapyJson" : "{\\"device\\":\\"cpap\\",\\"compliance\\":4}",
                "rawSleepEnvironmentJson" : "{\\"roomTemp\\":\\"cool\\",\\"noiseLevel\\":\\"quiet\\"}",
                "rawStressContextJson" : "{\\"stressProgression\\":\\"better\\",\\"stressNotes\\":\\"less pressure\\"}",
                "rawTimingContextJson" : "{\\"nightType\\":\\"work_night\\",\\"wakeType\\":\\"natural\\",\\"nextDayDemand\\":\\"shift_13h\\"}",
                "feelRested" : "mostly",
                "grogginess" : "mild",
                "sleepInertiaDuration" : "fiveToFifteen",
                "dreamRecall" : "some",
                "mentalClarity" : 4,
                "mood" : "steady",
                "anxietyLevel" : "low",
                "stressLevel" : 2,
                "stressDrivers" : ["work"],
                "readinessForDay" : 4,
                "hadSleepParalysis" : false,
                "hadHallucinations" : false,
                "hadAutomaticBehavior" : false,
                "fellOutOfBed" : false,
                "hadConfusionOnWaking" : false,
                "sleepTherapyDevice" : "cpap",
                "sleepTherapyCompliance" : 4,
                "drivingConfidence" : 4,
                "daytimeSleepiness" : 2,
                "cataplexyBurden" : "none",
                "painBurden" : "mild",
                "anxietyBurden" : "low",
                "congestionBurden" : "mild",
                "refluxBurden" : "none",
                "restlessLegsBurden" : "none",
                "bathroomUrgencyBurden" : "none",
                "sleepDisorders" : ["sleep_apnea"],
                "sleepDisorderNotes" : null,
                "coMedicationNotes" : null,
                "pharmacogenomicFastMetabolizer" : false,
                "pharmacogenomicClinicianReviewed" : false,
                "pharmacogenomicNotes" : null,
                "firstNightOffAfterWorkBlock" : false,
                "notes" : null
              },
              "medications" : [],
              "checkInSubmissions" : [
                {
                  "id" : "morning:morning-raw",
                  "sourceRecordId" : "morning-raw",
                  "sessionId" : "night-raw",
                  "sessionDate" : "2026-06-16",
                  "checkInType" : "morning",
                  "questionnaireVersion" : "morning-v2",
                  "submittedAtUTC" : "2026-06-17T11:00:00Z",
                  "localOffsetMinutes" : -240,
                  "responsesJson" : "{\\"sleep.quality\\":4.25,\\"timing.nightType\\":\\"work_night\\"}"
                }
              ]
            }
          ]
        }
        """

        let importer = Importer()
        let bundle = try importer.parseInsightsBundle(Data(json.utf8))
        let session = try XCTUnwrap(bundle.sessions.first)
        let preSleep = try XCTUnwrap(session.preSleep)
        let morning = try XCTUnwrap(session.morning)
        let submission = try XCTUnwrap(session.checkInSubmissions?.first)

        XCTAssertTrue(preSleep.rawAnswersJson?.contains("plannedTotalNightlyMg") == true)
        XCTAssertEqual(morning.sleepQuality, 4.25, accuracy: 0.001)
        XCTAssertTrue(morning.rawPhysicalSymptomsJson?.contains("painEntries") == true)
        XCTAssertTrue(morning.rawTimingContextJson?.contains("work_night") == true)
        XCTAssertEqual(submission.checkInType, "morning")
        XCTAssertTrue(submission.responsesJson.contains("sleep.quality"))
    }

    func testLoadCleanNightFixtureBundleFromDisk() async throws {
        let importer = Importer()
        let folder = try FixtureLoader.folder(named: "clean-nights")

        let events = try await importer.loadEvents(from: folder)
        let sessions = try await importer.loadSessions(from: folder)
        let inventory = try await importer.loadInventory(from: folder)
        let loadedBundle = try await importer.loadInsightsBundle(from: folder)
        let bundle = try XCTUnwrap(loadedBundle)

        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events.map(\.eventType), [.dose1_taken, .lights_out, .dose2_taken, .wake_final])
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].windowActualMin, 170)
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(bundle.schemaVersion, 2)
        XCTAssertEqual(bundle.sessions.count, 1)
        XCTAssertEqual(bundle.sessions[0].normalizedEvents.last?.eventType, "wake_final")
        XCTAssertEqual(bundle.sessions[0].context?.explicitWakeType, "natural")
        XCTAssertNotNil(bundle.importMetadata)
    }

    func testLoadShiftWorkFixturePreservesContext() async throws {
        let importer = Importer()
        let folder = try FixtureLoader.folder(named: "shift-work-nights")
        let loadedBundle = try await importer.loadInsightsBundle(from: folder)
        let bundle = try XCTUnwrap(loadedBundle)

        XCTAssertEqual(bundle.sessions.count, 2)
        XCTAssertEqual(bundle.sessions[0].context?.explicitNightType, "work_night")
        XCTAssertEqual(bundle.sessions[0].context?.explicitNextDayDemand, "shift_13h")
        XCTAssertEqual(bundle.sessions[0].context?.wakeRequirement, "work")
        XCTAssertEqual(bundle.sessions[1].context?.explicitNightType, "transition_out_of_work_block")
    }
}
