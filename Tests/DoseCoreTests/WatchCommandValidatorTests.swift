import XCTest
@testable import DoseCore

final class WatchCommandValidatorTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_798_063_200)

    func testSchemaAndKindPayloadMismatch() {
        let badSchema = WatchCommand(
            schemaVersion: 99,
            kind: .snooze,
            issuedAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .snooze
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(badSchema, transport: .live, receivedAt: baseTime),
            .unsupportedSchema
        )

        let mismatch = WatchCommand(
            kind: .confirmDose1,
            issuedAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .snooze
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(mismatch, transport: .live, receivedAt: baseTime),
            .kindPayloadMismatch
        )
    }

    func testMedicationRequiresLiveTransportAndObeysAgeBounds() {
        let dose2 = WatchCommand(
            kind: .confirmDose2,
            issuedAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .dose2(wakeMethod: .natural)
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(dose2, transport: .queued, receivedAt: baseTime),
            .liveTransportRequired
        )
        XCTAssertNil(
            WatchCommandValidator.validate(dose2, transport: .live, receivedAt: baseTime.addingTimeInterval(120.000))
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(dose2, transport: .live, receivedAt: baseTime.addingTimeInterval(120.001)),
            .expired
        )

        let snooze = WatchCommand(
            kind: .snooze,
            issuedAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .snooze
        )
        XCTAssertNil(
            WatchCommandValidator.validate(snooze, transport: .live, receivedAt: baseTime.addingTimeInterval(60.000))
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(snooze, transport: .live, receivedAt: baseTime.addingTimeInterval(60.001)),
            .expired
        )
    }

    func testFutureSkewAndSkipConfirmationAndSleepOccurrence() {
        let futureCmd = WatchCommand(
            kind: .snooze,
            issuedAt: baseTime.addingTimeInterval(301),
            expectation: WatchCommandExpectation(),
            payload: .snooze
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(futureCmd, transport: .live, receivedAt: baseTime),
            .futureIssuedAt
        )

        let unconfirmedSkip = WatchCommand(
            kind: .skipDose2,
            issuedAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .skipDose2(userConfirmed: false)
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(unconfirmedSkip, transport: .live, receivedAt: baseTime),
            .confirmationMissing
        )

        let missingOccurrence = WatchCommand(
            kind: .logSleepEvent,
            issuedAt: baseTime,
            occurredAt: nil,
            expectation: WatchCommandExpectation(),
            payload: .sleepEvent(.bathroom)
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(missingOccurrence, transport: .queued, receivedAt: baseTime),
            .missingOccurrence
        )

        let validQueuedBathroom = WatchCommand(
            kind: .logSleepEvent,
            issuedAt: baseTime,
            occurredAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .sleepEvent(.bathroom)
        )
        XCTAssertNil(
            WatchCommandValidator.validate(validQueuedBathroom, transport: .queued, receivedAt: baseTime.addingTimeInterval(1800))
        )
    }

    func testDose1TargetsMatchSSOTConstantsJson() throws {
        // Reject invalid target
        let invalid = WatchCommand(
            kind: .confirmDose1,
            issuedAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .dose1(reminder: .interval(minutes: 170))
        )
        XCTAssertEqual(
            WatchCommandValidator.validate(invalid, transport: .live, receivedAt: baseTime),
            .invalidReminderInterval
        )

        for target in [165, 180, 195, 210, 225] {
            let valid = WatchCommand(
                kind: .confirmDose1,
                issuedAt: baseTime,
                expectation: WatchCommandExpectation(),
                payload: .dose1(reminder: .interval(minutes: target))
            )
            XCTAssertNil(WatchCommandValidator.validate(valid, transport: .live, receivedAt: baseTime))
        }

        let noAlarm = WatchCommand(
            kind: .confirmDose1,
            issuedAt: baseTime,
            expectation: WatchCommandExpectation(),
            payload: .dose1(reminder: .noAlarm)
        )
        XCTAssertNil(WatchCommandValidator.validate(noAlarm, transport: .live, receivedAt: baseTime))

        // Pin WatchCompanionSchema.validDose1Targets to docs/SSOT/constants.json
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let constantsURL = repoRoot.appendingPathComponent("docs/SSOT/constants.json")
        let data = try Data(contentsOf: constantsURL)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let doseWindow = json?["doseWindow"] as? [String: Any]
        let validTargetsObj = doseWindow?["validTargets"] as? [String: Any]
        let ssotTargets = validTargetsObj?["value"] as? [Int]
        XCTAssertEqual(WatchCompanionSchema.validDose1Targets, ssotTargets)
    }

    func testOversizePayloadRejected() {
        let hugeData = Data(repeating: 0x41, count: WatchCompanionSchema.maxCommandBytes + 1)
        let envelope: [String: Any] = [
            WatchCompanionSchema.schemaKey: WatchCompanionSchema.version,
            WatchCompanionSchema.typeKey: WatchMessageType.command.rawValue,
            WatchCompanionSchema.payloadKey: hugeData
        ]
        let decoded = WatchWireCodec.decodeCommandEnvelope(envelope)
        if case .failure(let code) = decoded {
            XCTAssertEqual(code, .payloadTooLarge)
        } else {
            XCTFail("Expected payloadTooLarge")
        }
    }
}
