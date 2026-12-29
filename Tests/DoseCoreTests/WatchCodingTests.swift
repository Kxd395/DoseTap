import XCTest
@testable import DoseCore

final class WatchCodingTests: XCTestCase {
    private func fixtureData(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Watch") else {
            throw NSError(domain: "WatchCodingTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing fixture \(name).json"])
        }
        return try Data(contentsOf: url)
    }

    func testGoldenSnapshotDecodesAndRoundTrips() throws {
        let data = try fixtureData("snapshot-v1")
        let decoded = try WatchWireCodec.makeDecoder().decode(WatchSessionSnapshot.self, from: data)
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.snapshotRevision, 42)
        XCTAssertEqual(decoded.bathroomCount, 2)
        XCTAssertEqual(decoded.recentNightEvents.first?.source, .watch)
        XCTAssertEqual(decoded.phoneEvaluatedPhase, .active)

        let envelope = try WatchWireCodec.encodeSnapshotEnvelope(decoded)
        let roundTrip = WatchWireCodec.decodeSnapshotEnvelope(envelope)
        guard case .success(let restored) = roundTrip else {
            XCTFail("Expected round-trip success, got \(roundTrip)")
            return
        }
        XCTAssertEqual(restored, decoded)
    }

    func testGoldenCommandsDecodeAndRoundTrip() throws {
        let data = try fixtureData("commands-v1")
        let commands = try WatchWireCodec.makeDecoder().decode([WatchCommand].self, from: data)
        XCTAssertEqual(commands.count, WatchCommandKind.allCases.count)
        XCTAssertEqual(Set(commands.map(\.kind)), Set(WatchCommandKind.allCases))

        for command in commands {
            let envelope = try WatchWireCodec.encodeCommandEnvelope(command)
            let decoded = WatchWireCodec.decodeCommandEnvelope(envelope)
            guard case .success(let restored) = decoded else {
                XCTFail("Failed to round-trip command \(command.kind)")
                return
            }
            XCTAssertEqual(restored, command)
        }
    }

    func testSnapshotCapsBoundedArraysAt20() {
        let now = Date(timeIntervalSince1970: 1_798_063_200)
        let events = (0..<30).map { i in
            WatchNightEventSummary(id: "e-\(i)", eventType: "bathroom", occurredAt: now.addingTimeInterval(Double(-i)), source: .watch)
        }
        let acks = (0..<30).map { _ in
            WatchCommandAck(commandId: UUID(), kind: .logSleepEvent, outcome: .committed, message: "Saved", decidedAt: now)
        }
        let snap = WatchSessionSnapshot(
            publisherId: UUID(),
            snapshotRevision: 1,
            generatedAt: now,
            phoneSessionKey: "2026-12-23",
            sessionId: "s-1",
            sessionDate: "2026-12-23",
            dose1Recorded: false,
            dose1Time: nil,
            dose1TimeUnknown: false,
            dose2Time: nil,
            dose2Skipped: false,
            snoozeCount: 0,
            maxSnoozes: 3,
            snoozeDurationMinutes: 10,
            targetIntervalMinutes: nil,
            dose2ReminderEnabled: true,
            preferredTargetIntervalMinutes: 165,
            preferredReminderEnabled: true,
            scheduledAlarmTime: nil,
            wakeFinalTime: nil,
            checkInCompleted: false,
            timezoneIdentifier: "UTC",
            timezoneOffsetMinutes: 0,
            bathroomCount: 0,
            lastBathroomTime: nil,
            bathroomCooldownSeconds: 30,
            sleepEventCooldownSeconds: [:],
            nightModeActive: false,
            hapticsEnabled: true,
            recentNightEvents: events,
            isSessionBlockedByPriorReview: false,
            blockedReason: nil,
            phoneEvaluatedPhase: .noDose1,
            recentAcks: acks
        )
        XCTAssertEqual(snap.recentNightEvents.count, WatchCompanionSchema.maxRecentNightEvents)
        XCTAssertEqual(snap.recentAcks.count, WatchCompanionSchema.maxRecentAcks)
    }

    func testMissingRequiredKeyAndAckRoundTrip() throws {
        let missingType: [String: Any] = [
            WatchCompanionSchema.schemaKey: 1,
            WatchCompanionSchema.payloadKey: Data("{}".utf8)
        ]
        if case .failure(let code) = WatchWireCodec.decodeCommandEnvelope(missingType) {
            XCTAssertEqual(code, .malformed)
        } else {
            XCTFail("Expected malformed when type key missing")
        }

        let ack = WatchCommandAck(
            commandId: UUID(),
            kind: .confirmDose2,
            outcome: .committed,
            message: String(repeating: "a", count: 200),
            committedEventId: "ev-1",
            committedSessionId: "s-1",
            decidedAt: Date(timeIntervalSince1970: 1_798_073_100)
        )
        XCTAssertLessThanOrEqual(ack.message.count, WatchCompanionSchema.maxAckMessageLength)

        let envelope = try WatchWireCodec.encodeAckEnvelope(ack, snapshot: nil)
        guard case .success(let decoded) = WatchWireCodec.decodeAckEnvelope(envelope) else {
            XCTFail("Ack envelope round-trip failed")
            return
        }
        XCTAssertEqual(decoded.ack, ack)
        XCTAssertNil(decoded.snapshot)
    }
}
