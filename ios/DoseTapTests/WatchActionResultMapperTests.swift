import XCTest
@testable import DoseTap
import DoseCore

@MainActor
final class WatchActionResultMapperTests: XCTestCase {
    func testMapsAllActionResultsAndConfirmationTypes() throws {
        XCTAssertEqual(
            WatchActionResultMapper.map(.success(message: "Done"), kind: .confirmDose2, decisionPhase: .active, snoozeCount: 0).outcome,
            .committed
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.attentionRequired(message: "Alarm warn"), kind: .confirmDose1, decisionPhase: .noDose1, snoozeCount: 0).outcome,
            .committedAttention
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.retryRequired(message: "Disk full"), kind: .confirmDose2, decisionPhase: .active, snoozeCount: 0).outcome,
            .failed(.persistence)
        )

        let warningJSON = """
        {
            "sessionId": "s-1",
            "revision": "11111111-2222-3333-4444-555555555555",
            "wakeDate": "2026-12-24",
            "timeZoneIdentifier": "UTC",
            "requiredWake": 788252400,
            "targetAt": 788234400,
            "target": "doseTarget"
        }
        """
        let warning = try JSONDecoder().decode(WorkWakeWarning.self, from: Data(warningJSON.utf8))
        XCTAssertEqual(
            WatchActionResultMapper.map(.needsConfirm(.workWake(warning)), kind: .confirmDose2, decisionPhase: .active, snoozeCount: 0).outcome,
            .needsPhone(.workWakeWarning)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.needsConfirm(.earlyDose(minutesRemaining: 12)), kind: .confirmDose2, decisionPhase: .beforeWindow, snoozeCount: 0).outcome,
            .needsPhone(.earlyDose)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.needsConfirm(.extraDose), kind: .confirmDose2, decisionPhase: .completed, snoozeCount: 0).outcome,
            .needsPhone(.extraDose)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.needsConfirm(.outsideWindowOccurrence), kind: .confirmDose2, decisionPhase: .closed, snoozeCount: 0).outcome,
            .needsPhone(.outsideWindowOccurrence)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.needsConfirm(.afterSkip), kind: .confirmDose2, decisionPhase: .completed, snoozeCount: 0).outcome,
            .needsPhone(.afterSkip)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.needsConfirm(.skipDose(surface: .watch)), kind: .skipDose2, decisionPhase: .active, snoozeCount: 0).outcome,
            .failed(.persistence)
        )
    }

    func testMapsBlockedByDecisionPhaseAndCountWithoutStringParsing() {
        XCTAssertEqual(
            WatchActionResultMapper.map(.blocked(reason: "Closed"), kind: .confirmDose2, decisionPhase: .closed, snoozeCount: 0).outcome,
            .needsPhone(.expiredWindowResolution)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.blocked(reason: "Near close"), kind: .snooze, decisionPhase: .nearClose, snoozeCount: 0).outcome,
            .blocked(.snoozeNearClose)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.blocked(reason: "Max"), kind: .snooze, decisionPhase: .active, snoozeCount: 3, maxSnoozes: 3).outcome,
            .blocked(.snoozeLimit)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.blocked(reason: "No alarm"), kind: .snooze, decisionPhase: .active, snoozeCount: 0, maxSnoozes: 3).outcome,
            .blocked(.noAlarmToSnooze)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.blocked(reason: "Early"), kind: .skipDose2, decisionPhase: .beforeWindow, snoozeCount: 0).outcome,
            .blocked(.skipBeforeWindow)
        )
        XCTAssertEqual(
            WatchActionResultMapper.map(.blocked(reason: "Other"), kind: .confirmDose1, decisionPhase: .completed, snoozeCount: 0).outcome,
            .blocked(.policyBlocked)
        )
    }
}
