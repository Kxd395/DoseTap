import XCTest
import SwiftUI
import struct DoseCore.NightOutcomeDiary
@testable import DoseTap

@MainActor
final class HistoryBathroomLogTests: XCTestCase {
    private func event(_ type: String) -> StoredSleepEvent {
        .init(id: UUID().uuidString, eventType: type, timestamp: Date(timeIntervalSince1970: 0), sessionDate: "2026-09-08")
    }

    func testEmptyHistoryIsUnavailableRatherThanMeasuredZero() {
        let summary = BathroomLogSummary(nightEvents: [])
        XCTAssertEqual(summary.totalLogs, 0)
        XCTAssertEqual(summary.recordedNights, 0)
        XCTAssertEqual(summary.valueText, "No history")
    }

    func testZeroLogsKeepRecordedNightDenominator() {
        let summary = BathroomLogSummary(nightEvents: [[], [event("Water")]])
        XCTAssertEqual(summary.valueText, "0 logged")
        XCTAssertEqual(summary.nightsWithLogs, 0)
        XCTAssertEqual(summary.recordedNights, 2)
        XCTAssertEqual(summary.coverageText, "0 of 2 recorded nights have bathroom logs.")
    }

    func testMultipleLogsStayCountsAndUseCanonicalTypes() {
        let summary = BathroomLogSummary(nightEvents: [
            [event("Bathroom"), event("bathroom"), event("Water")],
            [event("Bathroom"), event("Noise")], []
        ])
        XCTAssertEqual(summary.totalLogs, 3)
        XCTAssertEqual(summary.nightsWithLogs, 2)
        XCTAssertEqual(summary.recordedNights, 3)
        XCTAssertEqual(summary.valueText, "3 logged")
        XCTAssertEqual(summary.coverageText, "2 of 3 recorded nights have bathroom logs.")
    }

    func testRecalculationAfterCorrectionDoesNotRetainOldCounts() {
        let original = BathroomLogSummary(nightEvents: [[event("Bathroom"), event("Bathroom")]])
        let corrected = BathroomLogSummary(nightEvents: [[event("Water")]])
        XCTAssertEqual(original.totalLogs, 2)
        XCTAssertEqual(corrected.totalLogs, 0)
        XCTAssertEqual(corrected.recordedNights, 1)
    }

    func testRepositorySummaryRefreshesAfterDeletionAndPreservesSourceRows() {
        let storage = EventStorage(dbPath: ":memory:")
        let repository = SessionRepository(storage: storage)
        let calculator = InsightsCalculator(repository: repository)
        for key in ["2026-09-08", "2026-08-30", "2026-08-01"] {
            storage.insertSleepEvent(eventType: "Water", timestamp: Date(timeIntervalSince1970: 0), sessionDate: key)
        }
        for (id, key) in [("a", "2026-09-08"), ("b", "2026-09-08"), ("c", "2026-08-30")] {
            storage.insertSleepEvent(id: id, eventType: "Bathroom", timestamp: Date(timeIntervalSince1970: 0), sessionDate: key)
        }
        calculator.computeInsights()
        XCTAssertEqual(calculator.bathroomLogs.totalLogs, 3)
        XCTAssertEqual(calculator.bathroomLogs.nightsWithLogs, 2)
        XCTAssertEqual(calculator.totalSessions, 3)
        XCTAssertEqual(calculator.recentSessions.map(\.bathroomLogCount), [2, 1, 0])
        XCTAssertEqual(repository.fetchSleepEvents(forSession: "2026-09-08").count, 3)
        storage.deleteSleepEvent(id: "a", recordCloudKitDeletion: false)
        calculator.computeInsights()
        XCTAssertEqual(calculator.bathroomLogs.totalLogs, 2)
        calculator.computeInsights(days: 1)
        XCTAssertEqual(calculator.totalSessions, 1)
        XCTAssertEqual(calculator.bathroomLogs.totalLogs, 1)
        calculator.computeInsights(days: 0)
        XCTAssertEqual(calculator.bathroomLogs.valueText, "No history")
    }

    func testInsightsKeepReportsAndExplicitWakesOutsideExactTimingCoverage() throws {
        let db = EventStorage.inMemory()
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T22:00:00Z"))
        let now = first.addingTimeInterval(7 * 86400)
        let repo = SessionRepository(storage: db, notificationScheduler: FakeNotificationScheduler(), clock: { now })
        let calculator = InsightsCalculator(repository: repo)
        func add(_ day: Int, _ kind: String, _ offset: Double, _ metadata: String? = nil) {
            db.insertDoseEvent(eventType: kind, timestamp: first.addingTimeInterval(Double(day - 1) * 86400 + offset),
                sessionDate: "2026-09-0\(day)", sessionId: "night-\(day)", metadata: metadata)
        }
        add(1, "dose1", 0)
        add(1, "dose2", 9900, #"{"time_precision":"unknown"}"#)
        var answers = NightOutcomeDiary()
        answers.wakeMethod = .natural
        let review = try repo.nightOutcomeSnapshot(sessionDate: "2026-09-01")
        XCTAssertTrue(repo.saveNightOutcome(answers, review: review, reason: "").isCommitted)
        calculator.computeInsights()
        XCTAssertEqual(calculator.totalSessions, 1)
        XCTAssertEqual(calculator.completedSessions, 1)
        XCTAssertEqual(calculator.intervalSampleCount, 0)
        XCTAssertNil(calculator.recentSessions.first?.dose2Time)
        XCTAssertEqual(calculator.formattedOnTimePercentage, "No data yet")
        XCTAssertEqual(calculator.onTimeSummary, "No data yet")
        XCTAssertEqual(calculator.wakeMethodSampleCount, 1)
        XCTAssertEqual(calculator.formattedNaturalWakePercentage, "100%")

        add(2, "dose1", 0, #"{"time_precision":"approximate"}"#)
        add(2, "dose2", 12000)
        add(3, "dose1", 0)
        add(3, "dose2", 9900)
        add(4, "dose2", 9900)
        add(4, "extra_dose", 12000)
        add(5, "extra_dose", 0)
        calculator.computeInsights()
        XCTAssertEqual(calculator.totalSessions, 5)
        XCTAssertEqual(calculator.completedSessions, 3)
        XCTAssertEqual(calculator.intervalSampleCount, 1)
        XCTAssertEqual(calculator.averageIntervalMinutes, 165)
        XCTAssertEqual(calculator.formattedOnTimePercentage, "100%")
        XCTAssertTrue(calculator.onTimeSummary.hasPrefix("1/1 "))
        XCTAssertEqual(calculator.wakeMethodSampleCount, 1)
        for day in [2, 4, 5] {
            let night = try XCTUnwrap(calculator.recentSessions.first { $0.sessionDate == "2026-09-0\(day)" })
            XCTAssertNil(night.dose1Time)
            XCTAssertNil(night.intervalMinutes)
            XCTAssertNil(night.isOnTime)
        }
        add(6, "dose1", 0)
        add(6, "dose2", 14401)
        add(7, "dose1", 0)
        add(7, "dose2", 0)
        calculator.computeInsights()
        XCTAssertEqual(calculator.intervalSampleCount, 2)
        XCTAssertEqual(calculator.onTimeSessionCount, 1)
        XCTAssertEqual(calculator.formattedOnTimePercentage, "50%")
        XCTAssertEqual(calculator.averageIntervalMinutes, (9900.0 + 14401) / 120, accuracy: 0.00001)
    }

    func testStandardAccessibilityAndDetailedCaptureUseSameCount() throws {
        let storage = EventStorage(dbPath: ":memory:")
        for (key, types) in [("2026-09-08", ["Bathroom", "Bathroom"]),
                             ("2026-09-07", ["Bathroom"]), ("2026-09-06", ["Water"])] {
            for type in types {
                storage.insertSleepEvent(eventType: type, timestamp: Date(timeIntervalSince1970: 0), sessionDate: key)
            }
        }
        let calculator = InsightsCalculator(repository: SessionRepository(storage: storage))
        calculator.computeInsights()
        for detailed in [false, true] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let view = InsightsSummaryCard(insights: calculator, showDefinitions: detailed)
                    .frame(width: 361).environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let image = try XCTUnwrap(renderTimelineReviewCapture(view, scale: 2))
                XCTAssertGreaterThan(image.size.height, 100)
                XCTAssertEqual(calculator.bathroomLogs.valueText, "3 logged")
                let attachment = XCTAttachment(image: image)
                attachment.name = "Bathroom counts detailed-\(detailed) \(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
