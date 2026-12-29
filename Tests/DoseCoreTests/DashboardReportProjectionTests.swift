import XCTest
@testable import DoseCore

final class DashboardReportProjectionTests: XCTestCase {
    func testIntervalFormattingRejectsNonFiniteOrUnrepresentableInputs() {
        for minutes in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude, -10, 0] {
            XCTAssertEqual(DashboardReportDoseDay.formatIntervalMinutes(minutes), "Unavailable")
        }
        XCTAssertEqual(DashboardReportDoseDay.formatIntervalMinutes(165), "2h 45m")
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func text(_ value: String) -> [String: Any] { ["type": "text", "text": value] }
    private func row(_ table: String, _ columns: [String: Any]) -> [String: Any] {
        ["sourceTable": table, "columns": columns]
    }
    private func snapshot(_ values: [DashboardDataset: [[String: Any]]]) throws -> CloudDashboardSnapshot {
        try CloudDashboardSnapshot(sourceID: "exact-phone-id", sequence: 1, capturedAt: now,
            sections: DashboardDataset.allCases.map {
                let rows = values[$0] ?? []
                return DashboardSnapshotSection(dataset: $0, rows: try JSONSerialization.data(withJSONObject: rows), rowCount: rows.count)
            })
    }
    private func dose(_ id: String, _ type: String, _ time: String, session: String? = "night") -> [String: Any] {
        row("dose_events", ["id": text(id), "event_type": text(type), "timestamp": text(time),
            "session_date": text("2026-03-07"), "session_id": session.map { text($0) } ?? ["type": "null"]])
    }
    func testMidnightDSTPairUsesActualElapsedTimeAndExactSource() throws {
        let s = try snapshot([.doseEvents: [dose("a", "dose1", "2026-03-08T01:30:00-05:00"),
            dose("b", "dose2", "2026-03-08T05:30:00-04:00")]])
        let p = try DashboardReportProjection(snapshot: s, now: now)
        XCTAssertEqual(p.sourceID, "exact-phone-id"); XCTAssertEqual(p.doseDays.first?.intervalMinutes, 180)
        XCTAssertEqual(p.doseDays.first?.treatmentDate, "2026-03-07"); XCTAssertEqual(p.validDosePairCount, 1)
        XCTAssertEqual(p.doseDays.first?.dose2At?.timeIntervalSince(p.doseDays.first!.dose1At!), 10800)
        XCTAssertEqual(p.doseDays.first?.state, .paired)
    }
    func testDuplicateSkipIdentityAndNonpositiveIntervalsNeverBecomeZero() throws {
        let first = dose("a", "dose1", "2026-03-08T01:00:00Z")
        let second = dose("b", "dose2", "2026-03-08T04:00:00Z")
        for rows in [[first], [first, dose("skip", "dose2_skipped", "2026-03-08T04:00:00Z")],
                     [first, second, second], [first, second, dose("skip", "skip", "2026-03-08T04:00:00Z")],
                     [first, dose("b", "dose2", "2026-03-08T04:00:00Z", session: "other")],
                     [first, dose("b", "dose2", "2026-03-08T01:00:00Z")]] {
            let p = try DashboardReportProjection(snapshot: snapshot([.doseEvents: rows]), now: now)
            XCTAssertNil(p.doseDays.first?.intervalMinutes); XCTAssertEqual(p.validDosePairCount, 0)
        }
    }
    func testFrozenSnapshotDoesNotGainEligibleFutureDoseOnLaterReload() throws {
        let iso = ISO8601DateFormatter()
        let future = iso.string(from: now.addingTimeInterval(3600))
        let s = try snapshot([.doseEvents: [dose("a", "dose1", iso.string(from: now.addingTimeInterval(-7200))),
            dose("b", "dose2", future)]])
        for validationTime in [now, now.addingTimeInterval(7200)] {
            let p = try DashboardReportProjection(snapshot: s, now: validationTime)
            XCTAssertEqual(p.doseDays.first?.state, .conflict)
            XCTAssertNil(p.doseDays.first?.intervalMinutes)
            XCTAssertNil(p.doseDays.first?.dose1At); XCTAssertNil(p.doseDays.first?.dose2At)
        }
    }
    func testLegacyMedicationUsesOccurrenceOffsetNotTreatmentDateOrRecordedTime() throws {
        let r = row("medication_events", ["id": text("med"), "medication_id": text("custom"),
            "dose_mg": ["type": "integer", "integer": 10], "dose_unit": text("mg"),
            "taken_at_utc": text("2026-09-02T02:00:00Z"), "local_offset_minutes": ["type": "integer", "integer": -240],
            "session_date": text("1900-01-01"), "created_at": text("2026-09-03 12:00:00")])
        let p = try DashboardReportProjection(snapshot: snapshot([.medicationEntries: [r]]), now: now)
        XCTAssertEqual(p.medications.first?.calendarDate, "2026-09-01")
        XCTAssertNotEqual(p.medications.first?.occurredAt, p.medications.first?.recordedAt)
        XCTAssertEqual(p.medications.first?.amount, "10 mg")
    }
    func testCanonicalDecimalAndUnknownOccurrenceArePreserved() throws {
        let amount = Decimal(string: "1.12345678901234567890123456789")!
        let component = try MedicationPresetComponent(id: UUID(), form: .tablet, strengthMilligrams: amount, unitCount: 1)
        let preset = try MedicationPresetRevision(presetID: UUID(), revisionID: UUID(), supersedesRevisionID: nil,
            labelName: "Synthetic", ingredient: "Synthetic", releaseProfile: .unknown, components: [component],
            instructions: "Synthetic", schedule: .asNeeded, effectiveFrom: now, effectiveUntil: nil, recordedAt: now)
        let actual = try ConfirmedMedicationAdministration(id: UUID(), preset: preset, actualComponents: [component],
            occurredAt: nil, precision: .unknown, timeZoneIdentifier: nil, utcOffsetSeconds: nil, confirmedAt: now, recordedAt: now)
        let r = row("confirmed_medication_administrations", ["id": text(actual.id.uuidString),
            "payload": text(try MedicationPresetExportSnapshot.encode(actual))])
        let p = try DashboardReportProjection(snapshot: snapshot([.administrations: [r]]), now: now)
        XCTAssertEqual(p.medications.first?.amount, "\(amount) mg")
        XCTAssertNil(p.medications.first?.occurredAt); XCTAssertNil(p.medications.first?.calendarDate)
        XCTAssertEqual(p.medications.first?.recordedAt, now); XCTAssertEqual(p.unknownMedicationTimeCount, 1)
        let occurred = ISO8601DateFormatter().date(from: "2026-09-02T02:00:00Z")!
        let known = try ConfirmedMedicationAdministration(id: UUID(), preset: preset, actualComponents: [component],
            occurredAt: occurred, precision: .approximate, timeZoneIdentifier: "America/New_York",
            utcOffsetSeconds: -14400, confirmedAt: now, recordedAt: now)
        let knownRow = row("confirmed_medication_administrations", ["id": text(known.id.uuidString),
            "payload": text(try MedicationPresetExportSnapshot.encode(known))])
        let knownProjection = try DashboardReportProjection(snapshot: snapshot([.administrations: [knownRow]]), now: now)
        XCTAssertEqual(knownProjection.medications.first?.calendarDate, "2026-09-01")
        XCTAssertEqual(knownProjection.medications.first?.timePrecision, "approximate")
    }
    func testWrongTableAndCorruptEnvelopeFailInsteadOfEmptySuccess() throws {
        var s = try snapshot([.medicationEntries: [row("dose_events", [:])]])
        XCTAssertThrowsError(try DashboardReportProjection(snapshot: s, now: now))
        s = try snapshot([:]); s.sections[0].rowCount = 9
        XCTAssertThrowsError(try DashboardReportProjection(snapshot: s, now: now))
    }
    func testSessionEvidencePreventsAmbiguousDateOnlyDosePairs() throws {
        func session(_ table: String, _ id: String, date: String = "2026-03-07") -> [String: Any] {
            row(table, ["session_id": text(id), "session_date": text(date)])
        }
        let first = dose("a", "dose1", "2026-03-08T01:00:00Z", session: nil)
        let second = dose("b", "dose2", "2026-03-08T04:00:00Z", session: nil)
        for evidence in [[session("sleep_sessions", "one"), session("sleep_sessions", "two")],
                         [session("sleep_sessions", "one"), session("current_session", "two")],
                         [session("sleep_sessions", "one"), session("current_session", "one", date: "2026-03-08")]] {
            let p = try DashboardReportProjection(snapshot: snapshot([.doseEvents: [first, second], .sessions: evidence]), now: now)
            XCTAssertNil(p.doseDays.first?.intervalMinutes); XCTAssertEqual(p.doseDays.first?.status, "Conflicting records")
            XCTAssertNil(p.doseDays.first?.dose1At); XCTAssertNil(p.doseDays.first?.dose2At)
        }
        let unique = [session("sleep_sessions", "one"), session("current_session", "one"),
                      session("sleep_sessions", "2026-03-07")]
        let p = try DashboardReportProjection(snapshot: snapshot([.doseEvents: [first, second], .sessions: unique]), now: now)
        XCTAssertEqual(p.doseDays.first?.intervalMinutes, 180)
    }
    func testSessionEvidenceCanConflictWithExplicitDoseIdentity() throws {
        let pair = [dose("a", "dose1", "2026-03-08T01:00:00Z"), dose("b", "dose2", "2026-03-08T04:00:00Z")]
        for (identity, date) in [("other", "2026-03-07"), ("night", "2026-03-08")] {
            let evidence = row("sleep_sessions", ["session_id": text(identity), "session_date": text(date)])
            let p = try DashboardReportProjection(snapshot: snapshot([.doseEvents: pair, .sessions: [evidence]]), now: now)
            XCTAssertNil(p.doseDays.first?.intervalMinutes)
        }
    }

    func testEffectiveTopLevelPrecisionOverridesAuditMetadataAndRejectsInvalidApproximateTimes() throws {
        func doseMeta(_ id: String, _ type: String, _ time: String, metadata: String?) -> [String: Any] {
            var cols: [String: Any] = ["id": text(id), "event_type": text(type), "timestamp": text(time),
                "session_date": text("2026-03-07"), "session_id": text("night")]
            if let metadata { cols["metadata"] = text(metadata) }
            return row("dose_events", cols)
        }
        // Corrected exact row with nested prior approximate audit entry remains exact and eligible.
        let correctedExact = try DashboardReportProjection(snapshot: snapshot([.doseEvents: [
            doseMeta("a", "dose1", "2026-03-08T01:00:00Z", metadata: nil),
            doseMeta("b", "dose2", "2026-03-08T04:00:00Z",
                     metadata: #"{"amount_mg":2500,"previous_events":[{"event_type":"dose2","metadata":"{\"time_precision\":\"approximate\"}"}]}"#)
        ]]), now: now)
        XCTAssertEqual(correctedExact.doseDays.first?.state, .paired)
        XCTAssertEqual(correctedExact.doseDays.first?.intervalMinutes, 180)
        XCTAssertEqual(correctedExact.doseDays.first?.dose2Precision, .exact)

        // Effective approximate row with nested prior exact audit entry stays approximate and excluded.
        let correctedApprox = try DashboardReportProjection(snapshot: snapshot([.doseEvents: [
            doseMeta("a", "dose1", "2026-03-08T01:00:00Z", metadata: nil),
            doseMeta("b", "dose2", "2026-03-08T04:00:00Z",
                     metadata: #"{"time_precision":"approximate","previous_events":[{"event_type":"dose2","metadata":"{\"time_precision\":\"exact\"}"}]}"#)
        ]]), now: now)
        XCTAssertEqual(correctedApprox.doseDays.first?.state, .approximateTime)
        XCTAssertNil(correctedApprox.doseDays.first?.intervalMinutes)
        XCTAssertEqual(correctedApprox.doseDays.first?.dose2Precision, .approximate)

        // Reversed approximate pair and future approximate timestamp fail closed to conflict.
        let reversed = try DashboardReportProjection(snapshot: snapshot([.doseEvents: [
            doseMeta("a", "dose1", "2026-03-08T04:00:00Z", metadata: nil),
            doseMeta("b", "dose2", "2026-03-08T01:00:00Z", metadata: #"{"time_precision":"approximate"}"#)
        ]]), now: now)
        XCTAssertEqual(reversed.doseDays.first?.state, .conflict)
        XCTAssertNil(reversed.doseDays.first?.intervalMinutes)

        let iso = ISO8601DateFormatter()
        let future = try DashboardReportProjection(snapshot: snapshot([.doseEvents: [
            doseMeta("a", "dose1", iso.string(from: now.addingTimeInterval(-7200)), metadata: nil),
            doseMeta("b", "dose2", iso.string(from: now.addingTimeInterval(600)), metadata: #"{"time_precision":"approximate"}"#)
        ]]), now: now)
        XCTAssertEqual(future.doseDays.first?.state, .conflict)
        XCTAssertNil(future.doseDays.first?.dose2At)

        // Approximate Dose 1 with explicit Dose 2 skip preserves approximate precision on slot 1.
        let skipped = try DashboardReportProjection(snapshot: snapshot([.doseEvents: [
            doseMeta("a", "dose1", "2026-03-08T01:00:00Z", metadata: #"{"time_precision":"approximate"}"#),
            doseMeta("s", "dose2_skipped", "2026-03-08T04:00:00Z", metadata: nil)
        ]]), now: now)
        let skippedDay = try XCTUnwrap(skipped.doseDays.first)
        XCTAssertEqual(skippedDay.state, .skipped)
        XCTAssertEqual(skippedDay.dose1Precision, .approximate)
        XCTAssertTrue(skippedDay.doseTimePresentation(slot: 1, timeZone: .gmt, locale: Locale(identifier: "en_US_POSIX")).displayValue.hasPrefix("Approximate · "))
    }
}
