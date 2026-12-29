import XCTest
import SwiftUI
import DoseCore
@testable import DoseTap

@MainActor
final class TimelineReviewMetricsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_788_912_000)

    private func metrics(_ seconds: Double? = nil, skipped: Bool = false, now: Double = 18_000,
                         events: [DoseTap.StoredSleepEvent] = []) -> TimelineReviewMetrics {
        TimelineReviewMetrics(session: .init(sessionDate: "2026-09-08", dose1Time: start,
            dose2Time: seconds.map { start.addingTimeInterval($0) }, dose2Skipped: skipped),
            events: events, now: start.addingTimeInterval(now))
    }

    func testExactBoundariesIgnoreDisplayRounding() {
        for (seconds, status) in [(8999.0, "Early"), (9000, "In-window"), (14400, "In-window"), (14401, "Late")] {
            XCTAssertEqual(metrics(seconds).statusText, status)
        }
    }

    func testPendingEndsOnlyAfterInclusiveBoundary() {
        XCTAssertEqual(metrics(now: 14400).statusText, "Pending")
        XCTAssertEqual(metrics(now: 14401).statusText, "Not recorded")
        XCTAssertEqual(metrics(skipped: true, now: 14400).statusText, "Skipped")
        XCTAssertEqual(metrics(skipped: true).statusText, "Skipped")
    }

    func testEmptyOrphanInvalidAndContradictoryRecords() {
        XCTAssertEqual(TimelineReviewMetrics(session: .init(sessionDate: "2026-09-08"), events: [], now: start).statusText, "No doses")
        XCTAssertEqual(TimelineReviewMetrics(session: .init(sessionDate: "2026-09-08", dose2Time: start), events: [], now: start).statusText, "Dose 1 missing")
        XCTAssertEqual(metrics(-1).statusText, "Invalid pair")
        XCTAssertEqual(metrics(-1).intervalText, "Unavailable")
        XCTAssertEqual(metrics(9000, skipped: true).statusText, "Conflicting records")
    }

    func testBathroomAndDisruptionValuesAreLogCountsOnly() {
        let events = [event("Bathroom"), event("bathroom"), event("Noise"), event("Water")]
        XCTAssertEqual(metrics(events: events).bathroomText, "2 logged")
        XCTAssertEqual(metrics(events: events).disruptionText, "3 logged")
        XCTAssertEqual(metrics().bathroomText, "0 logged")
        XCTAssertEqual(metrics().disruptionText, "0 logged")
    }

    func testLoggedElapsedRequiresOrderedMarkers() {
        XCTAssertEqual(metrics().loggedRestText, "Unavailable")
        XCTAssertEqual(metrics(events: [event("lights_out", at: 60), event("wake_final", at: 0)]).loggedRestText, "Unavailable")
        XCTAssertEqual(metrics(events: [event("lights_out"), event("wake_final", at: 3660)]).loggedRestText, "1h 1m")
    }

    func testAbsoluteTimeAcrossRepeatedDSTHour() throws {
        let formatter = ISO8601DateFormatter()
        let dose1 = try XCTUnwrap(formatter.date(from: "2026-11-01T00:30:00-04:00"))
        let dose2 = try XCTUnwrap(formatter.date(from: "2026-11-01T02:00:00-05:00"))
        let result = TimelineReviewMetrics(session: .init(sessionDate: "2026-10-31", dose1Time: dose1, dose2Time: dose2), events: [], now: dose2)
        XCTAssertEqual(result.statusText, "In-window")
        XCTAssertEqual(result.intervalText, "2h 30m")
    }

    func testReviewCardRendersStandardAndAccessibilityCapture() throws {
        let session = DoseTap.SessionSummary(sessionDate: "2026-09-08", dose1Time: start,
            dose2Time: start.addingTimeInterval(14401))
        for size in [DynamicTypeSize.large, .accessibility3] {
            let card = ReviewKeyMetricsCard(session: session, events: [event("Bathroom"), event("Bathroom")], now: start.addingTimeInterval(18000))
            XCTAssertEqual(card.metrics.statusText, "Late")
            XCTAssertEqual(card.metrics.bathroomText, "2 logged")
            let renderer = ImageRenderer(content: card.frame(width: 361)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark))
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertGreaterThan(image.size.height, 200)
            let attachment = XCTAttachment(image: image)
            attachment.name = "Review metrics \(size)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func event(_ name: String, at seconds: Double = 0) -> DoseTap.StoredSleepEvent {
        .init(id: UUID().uuidString, eventType: name, timestamp: start.addingTimeInterval(seconds), sessionDate: "2026-09-08")
    }

    func testFullReviewCaptureHasRasterPixels() throws {
        let content = TimelineReviewShareSnapshotView(session: .init(sessionDate: "2026-09-08", dose1Time: start,
            dose2Time: start.addingTimeInterval(14401)), events: [event("Bathroom"), event("Bathroom")],
            nightDate: start, hasMorningCheckIn: false, core: DoseTapCore(), snapshotTimeline: nil, healthSnapshot: nil)
            .frame(width: 361).padding(.vertical, 8)
            .environment(\.colorScheme, .dark)
        let image = try XCTUnwrap(renderTimelineReviewCapture(content, scale: 3))
        let pixels = try XCTUnwrap(image.cgImage)
        XCTAssertGreaterThan(pixels.width, 300)
        XCTAssertGreaterThan(pixels.height, 300)
        let attachment = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
        attachment.name = "Full Review raster \(pixels.width)x\(pixels.height)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testCaptureRejectsTransparentContentButKeepsBlackAndSparseContent() throws {
        XCTAssertNil(renderTimelineReviewCapture(Color.clear.frame(width: 100, height: 100), scale: 1))
        XCTAssertNotNil(renderTimelineReviewCapture(Color.black.frame(width: 100, height: 100), scale: 1))
        XCTAssertNotNil(renderTimelineReviewCapture(
            Color.clear.frame(width: 100, height: 100).overlay(alignment: .bottomTrailing) {
                Color.white.frame(width: 1, height: 1)
            }, scale: 1))
    }

    func testCorrectionDisclosureReadsPriorPrecisionFromSavedAuditRows() throws {
        let storage = EventStorage.inMemory()
        let key = "2026-09-08"
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-08T22:00:00Z"))
        let now = first.addingTimeInterval(8 * 3600)
        let bounds = first.addingTimeInterval(-6 * 3600)...now
        let exact = NightDose1State.taken(at: first, approximate: false, amountMg: nil)
        for (prior, label) in [(NightDose1State.takenUnknownTime(amountMg: nil), "Time unknown"),
                               (.taken(at: first, approximate: true, amountMg: nil), "Approximate time")] {
            for dose in [prior, exact] {
                let plan = NightDoseEditPlan(dose1: dose, dose2: .unrecorded, reason: "Review occurrence")
                let result = storage.saveNightDoseEditPlan(plan, review: try storage.historySnapshot(sessionDate: key),
                    bounds: bounds, recordedAt: now, surface: "history_editor", source: "history_user_review")
                XCTAssertTrue(result.isCommitted, result.failure?.detail ?? "")
            }
            let row = try XCTUnwrap(try storage.historySnapshot(sessionDate: key).events.first)
            let text = HistoryRecordsEditor(sessionDate: key).correctionSummary(row)
            XCTAssertTrue(text.contains(label))
            XCTAssertFalse(text.contains("22:00"))
            XCTAssertEqual(row.exactOccurrenceTime, first)
        }
    }

    func testHistoryMapperPreservesReportedDosesButHidesNonExactTimelineClocks() throws {
        let storage = EventStorage.inMemory()
        let repo = SessionRepository(storage: storage, notificationScheduler: FakeNotificationScheduler())
        let key = "2026-09-08"
        let second = start.addingTimeInterval(9900)
        for slot in ["dose1", "dose2"] {
            for precision in ["unknown", "approximate", "exact"] {
                for (kind, date) in [("dose1", start), ("dose2", second)] {
                    storage.upsertDoseEvent(id: kind, eventType: kind, timestamp: date, sessionDate: key,
                        sessionId: "night", metadata: kind == slot ? #"{"time_precision":"\#(precision)"}"# : nil)
                }
                let summary = try XCTUnwrap(repo.fetchRecentSessions(days: 1).first)
                let week = WeeklyRecordedDoseMetrics(sessions: [summary], currentNight: "2026-09-09")
                XCTAssertEqual(week.recorded, 1)
                XCTAssertEqual(week.missing, 0)
                let metrics = TimelineReviewMetrics(session: summary, events: [], now: second)
                let items = MergedNightTimelineCard.buildItems(session: summary, events: [])
                let item = try XCTUnwrap(items.first { $0.id == slot })
                let events = try repo.historySnapshot(sessionDate: key).events
                let interval = try XCTUnwrap(DoseIntervalsCard.intervalRows(for: events).first)
                if precision == "exact" {
                    XCTAssertEqual(item.time, slot == "dose1" ? start : second)
                    XCTAssertEqual(summary.intervalMinutes, 165)
                    XCTAssertEqual(interval.minutes, 165)
                    XCTAssertEqual(metrics.statusText, "In-window")
                } else {
                    let label = precision == "unknown" ? "Time unknown" : "Approximate time"
                    XCTAssertNil(item.time)
                    XCTAssertEqual(item.timeText, label)
                    XCTAssertNil(summary.intervalMinutes)
                    XCTAssertNil(interval.minutes)
                    XCTAssertEqual(interval.displayValue, label)
                    XCTAssertNil(metrics.timing)
                    XCTAssertEqual(metrics.intervalText, label)
                    XCTAssertEqual(items.contains { $0.id == "window_open" }, slot == "dose2")
                    XCTAssertEqual(items.contains { $0.id == "window_close" }, slot == "dose2")
                }
            }
        }
    }

    func testUnknownDoseTimesSuppressReviewClassificationIntervalsAndTimelineWindowMarkers() {
        let anchorD1 = start
        let anchorD2 = start.addingTimeInterval(180 * 60)

        let unknownD1Only = DoseTap.SessionSummary(sessionDate: "2026-09-08", dose1Time: anchorD1, dose2Time: nil, dose1UnknownTime: true)
        for offset in [30.0, 150.0, 180.0, 240.0, 300.0] {
            let m = TimelineReviewMetrics(session: unknownD1Only, events: [], now: anchorD1.addingTimeInterval(offset * 60))
            XCTAssertNil(m.timing)
            XCTAssertEqual(m.statusText, "Dose 1 time unknown")
        }

        let unknownD1KnownD2 = DoseTap.SessionSummary(sessionDate: "2026-09-08", dose1Time: anchorD1, dose2Time: anchorD2, dose1UnknownTime: true, dose2UnknownTime: false)
        let m1 = TimelineReviewMetrics(session: unknownD1KnownD2, events: [], now: anchorD2.addingTimeInterval(600))
        XCTAssertNil(m1.timing)
        XCTAssertEqual(m1.statusText, "Time unknown")
        XCTAssertEqual(m1.intervalText, "Time unknown")

        let knownD1UnknownD2 = DoseTap.SessionSummary(sessionDate: "2026-09-08", dose1Time: anchorD1, dose2Time: anchorD2, dose1UnknownTime: false, dose2UnknownTime: true)
        let m2 = TimelineReviewMetrics(session: knownD1UnknownD2, events: [], now: anchorD2.addingTimeInterval(600))
        XCTAssertNil(m2.timing)
        XCTAssertEqual(m2.statusText, "Time unknown")
        XCTAssertEqual(m2.intervalText, "Time unknown")

        let mergedUnknownD1 = MergedNightTimelineCard.buildItems(session: unknownD1Only, events: [])
        XCTAssertFalse(mergedUnknownD1.contains { $0.id == "window_open" || $0.id == "window_close" })
        XCTAssertEqual(mergedUnknownD1.first(where: { $0.id == "dose1" })?.time, nil)

        let mergedUnknownD2 = MergedNightTimelineCard.buildItems(session: knownD1UnknownD2, events: [])
        XCTAssertEqual(mergedUnknownD2.first(where: { $0.id == "dose1" })?.time, anchorD1)
        XCTAssertEqual(mergedUnknownD2.first(where: { $0.id == "dose2" })?.time, nil)
    }
}
