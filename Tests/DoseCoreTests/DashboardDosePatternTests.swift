import XCTest
@testable import DoseCore

final class DashboardDosePatternTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_790_000_000)
    func dose(_ id: String, _ slot: Int, _ offset: Double? = 0, session: String = "s") -> DashboardDosePattern.Administration {
        .init(id: id, sessionID: session, slot: slot, occurredAt: offset.map { t.addingTimeInterval($0) })
    }
    func result(_ doses: [DashboardDosePattern.Administration], count: Int? = nil,
                plan: Int? = nil, omitted: Bool = false, open: Bool = false) -> DashboardDosePattern {
        .derive(sessionID: "s", administrations: doses, confirmedCount: count,
                historicalPlanCount: plan, secondNotTaken: omitted, sessionOpen: open)
    }
    func testSinglePatternsHaveNoIntervalAndDistinctReasons() {
        XCTAssertEqual(result([dose("a",1)], count: 1, plan: 1).pattern, .singlePlanned)
        XCTAssertEqual(result([dose("a",1)], omitted: true).pattern, .singleOmitted)
        let one = result([dose("a",1)], count: 1)
        XCTAssertEqual(one.pattern, .singleUnknownPlan)
        XCTAssertEqual(one.interval.state, .notApplicable)
        XCTAssertNil(one.interval.value)
        XCTAssertEqual(result([dose("a",1)]).pattern, .incomplete)
        XCTAssertEqual(result([dose("a",1)]).interval.reason, "dose_outcome_unknown")
    }
    func testUnknownTimeDoesNotChangeReportedCount() {
        let r = result([dose("a",1),dose("b",2,nil)], count: 2)
        XCTAssertEqual(r.reportedCount, 2)
        XCTAssertEqual(r.pattern, .twoReported)
        XCTAssertEqual(r.interval.state, .unavailable)
        XCTAssertEqual(r.interval.reason, "occurrence_time_missing")
        XCTAssertEqual(result([dose("a",1)], count: 2).reportedCount, 2)
        XCTAssertNil(result([dose("a",1)], count: 2).interval.value)
    }
    func testNoDoseRequiresExplicitCompletedReport() {
        XCTAssertEqual(result([], count: 0).pattern, .noneReported)
        XCTAssertEqual(result([]).pattern, .incomplete)
        XCTAssertEqual(result([], count: 0).postDose2State, .notApplicable)
    }
    func testOpenUnresolvedAndClosedCountRemainDifferent() {
        XCTAssertEqual(result([dose("a",1)], open: true).pattern, .inProgress)
        XCTAssertEqual(result([dose("a",1)]).pattern, .incomplete)
        XCTAssertFalse(result([dose("a",1),dose("b",2,9000)]).countComplete)
        XCTAssertTrue(result([dose("a",1),dose("b",2,9000)], count: 2).countComplete)
    }
    func testValidPairUsesExactUTCDurationAndLineage() {
        let r = result([dose("b",2,9000.5),dose("a",1)])
        XCTAssertEqual(r.interval.value!,9000.5/60,accuracy:0.00001)
        XCTAssertEqual(r.interval.state,.available)
        XCTAssertEqual(r.pairIDs,["a","b"])
    }
    func testCrossSessionExtraDuplicateSlotsAndContradictionRequireReview() {
        for ds in [[dose("a",1),dose("b",2,9000,session:"other")],
                   [dose("a",1),dose("b",2,9000),dose("c",3,18000)],
                   [dose("a",1),dose("b",1,9000)], [dose("b",2)]] {
            XCTAssertEqual(result(ds).pattern,.needsReview)
            XCTAssertNil(result(ds).interval.value)
        }
        XCTAssertEqual(result([dose("a",1),dose("b",2,9000)], omitted:true).pattern,.needsReview)
        XCTAssertEqual(result([dose("a",1)],count:0).pattern,.needsReview)
    }
    func testCanonicalDuplicateDoesNotDoubleCountButConflictingDuplicateDoes() {
        let a=dose("a",1)
        XCTAssertEqual(result([a,a],count:1).reportedCount,1)
        XCTAssertEqual(result([a,dose("a",2,9000)]).pattern,.needsReview)
    }
    func testIdenticalOrReversedTimesStayReviewableNotSingle() {
        for offset in [0.0,-1] {
            let r=result([dose("a",1),dose("b",2,offset)],count:2)
            XCTAssertEqual(r.reportedCount,2)
            XCTAssertEqual(r.pattern,.needsReview)
            XCTAssertEqual(r.interval.reason,"nonpositive_pair")
        }
    }
    func testNonfiniteAndInvalidCountNeverProduceValues() {
        XCTAssertEqual(result([dose("a",1,.infinity)]).pattern,.needsReview)
        XCTAssertEqual(result([],count:-1).pattern,.needsReview)
        XCTAssertEqual(result([],count:3).pattern,.needsReview)
    }
    func testMetricMissingnessDoesNotInventZero() {
        XCTAssertNil(DashboardMetricValue(value:.nan,state:.available,reason:"bad",unit:"minutes").value)
        XCTAssertEqual(DashboardMetricValue(value:.nan,state:.available,reason:"bad",unit:"minutes").state,.needsReview)
        XCTAssertEqual(DashboardMetricValue(value:0,state:.available,reason:"observed",unit:"minutes").value,0)
    }
    func testMetricRejectsContradictoryValueStatesAndPreservesReason() {
        let cases: [(DashboardMetricState, Double?)] = [(.available, nil), (.notApplicable, 0), (.unavailable, 1), (.needsReview, 2)]
        for (state, value) in cases {
            let metric = DashboardMetricValue(value: value, state: state, reason: "original_reason", unit: "minutes")
            XCTAssertNil(metric.value)
            XCTAssertEqual(metric.state, .needsReview)
            XCTAssertEqual(metric.reason, "original_reason")
            XCTAssertEqual(metric.unit, "minutes")
        }
        XCTAssertEqual(DashboardMetricValue(value: nil, state: .partial, reason: "coverage", unit: "minutes").state, .partial)
        XCTAssertEqual(DashboardMetricValue(value: 0, state: .partial, reason: "coverage", unit: "minutes").value, 0)
    }
    func testDecodedMetricUsesTheSameValueStateInvariant() throws {
        let data = Data(#"{"value":4,"state":"notApplicable","reason":"original_reason","unit":"minutes"}"#.utf8)
        let metric = try JSONDecoder().decode(DashboardMetricValue.self, from: data)
        XCTAssertNil(metric.value)
        XCTAssertEqual(metric.state, .needsReview)
        XCTAssertEqual(metric.reason, "original_reason")
        XCTAssertEqual(try JSONDecoder().decode(DashboardMetricValue.self, from: JSONEncoder().encode(metric)), metric)
    }

    func testApproximateAdministrationPreservesPrecisionAndExcludesExactInterval() throws {
        let d1Exact = DashboardDosePattern.Administration(id: "d1", sessionID: "s", slot: 1, occurredAt: t, precision: .exact)
        let d2Approx = DashboardDosePattern.Administration(id: "d2", sessionID: "s", slot: 2, occurredAt: t.addingTimeInterval(9900), precision: .approximate)
        let d1Approx = DashboardDosePattern.Administration(id: "d1", sessionID: "s", slot: 1, occurredAt: t, precision: .approximate)
        let d2Exact = DashboardDosePattern.Administration(id: "d2", sessionID: "s", slot: 2, occurredAt: t.addingTimeInterval(9900), precision: .exact)

        for (pair, expectPost) in [([d1Exact, d2Approx], DashboardMetricState.unavailable),
                                   ([d1Approx, d2Exact], .available),
                                   ([d1Approx, d2Approx], .unavailable)] {
            let derived = result(pair, count: 2)
            XCTAssertEqual(derived.pattern, .twoReported)
            XCTAssertEqual(derived.reportedCount, 2)
            XCTAssertTrue(derived.countComplete)
            XCTAssertNil(derived.interval.value)
            XCTAssertEqual(derived.interval.state, .unavailable)
            XCTAssertEqual(derived.interval.reason, "occurrence_time_approximate")
            XCTAssertEqual(derived.postDose2State, expectPost)
            XCTAssertTrue(derived.pairIDs.isEmpty)
            XCTAssertEqual(derived.evidenceIDs, ["d1", "d2"])
        }

        let reversed = result([d1Exact, .init(id: "d2", sessionID: "s", slot: 2, occurredAt: t.addingTimeInterval(-60), precision: .approximate)], count: 2)
        XCTAssertEqual(reversed.pattern, .needsReview)
        XCTAssertEqual(reversed.interval.reason, "nonpositive_pair")

        let roundTripped = try JSONDecoder().decode(DashboardDosePattern.Administration.self, from: JSONEncoder().encode(d2Approx))
        XCTAssertEqual(roundTripped, d2Approx)
        XCTAssertEqual(roundTripped.precision, .approximate)
        XCTAssertNil(roundTripped.exactOccurredAt)

        let legacyJSON = Data(#"{"id":"legacy","sessionID":"s","slot":1,"occurredAt":0}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(DashboardDosePattern.Administration.self, from: legacyJSON)
        XCTAssertEqual(legacyDecoded.precision, .exact)
        XCTAssertNotNil(legacyDecoded.exactOccurredAt)
    }

}
