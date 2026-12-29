import XCTest
@testable import DoseCore

final class WatchPendingQueueTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_798_063_200)

    private func makeBathroomCommand(id: UUID = UUID(), at date: Date) -> WatchCommand {
        WatchCommand(
            commandId: id,
            kind: .logSleepEvent,
            issuedAt: date,
            occurredAt: date,
            expectation: WatchCommandExpectation(sessionId: "s-1", sessionDate: "2026-12-23"),
            payload: .sleepEvent(.bathroom)
        )
    }

    func testEnqueuingMedicationCommandThrows() {
        var queue = WatchPendingQueue()
        let medCommands: [WatchCommand] = [
            WatchCommand(kind: .confirmDose1, issuedAt: baseTime, expectation: .init(), payload: .dose1(reminder: .interval(minutes: 165))),
            WatchCommand(kind: .confirmDose2, issuedAt: baseTime, expectation: .init(), payload: .dose2(wakeMethod: .natural)),
            WatchCommand(kind: .snooze, issuedAt: baseTime, expectation: .init(), payload: .snooze),
            WatchCommand(kind: .skipDose2, issuedAt: baseTime, expectation: .init(), payload: .skipDose2(userConfirmed: true)),
            WatchCommand(kind: .requestSnapshot, issuedAt: baseTime, expectation: .init(), payload: .snapshotRequest)
        ]

        for command in medCommands {
            XCTAssertThrowsError(try queue.enqueue(command, now: baseTime)) { error in
                XCTAssertEqual(error as? WatchQueueError, .medicationCommandNotQueueable)
            }
        }
        XCTAssertTrue(queue.actions.isEmpty)
    }

    func testLifecycleBackoffAckIdempotencyAndRestart() throws {
        var queue = WatchPendingQueue()
        let cmd1 = makeBathroomCommand(at: baseTime)
        let cmd2 = makeBathroomCommand(at: baseTime.addingTimeInterval(60))

        try queue.enqueue(cmd1, now: baseTime)
        try queue.enqueue(cmd2, now: baseTime.addingTimeInterval(60))
        XCTAssertEqual(queue.resendCandidates(now: baseTime).map(\.id), [cmd1.id, cmd2.id])

        // Attempt 1 -> wait 15s
        queue.markSent(cmd1.id, at: baseTime)
        XCTAssertFalse(queue.resendCandidates(now: baseTime.addingTimeInterval(14)).contains(cmd1))
        XCTAssertTrue(queue.resendCandidates(now: baseTime.addingTimeInterval(15)).contains(cmd1))

        // Attempt 2 -> wait 60s
        queue.markSent(cmd1.id, at: baseTime.addingTimeInterval(15))
        XCTAssertFalse(queue.resendCandidates(now: baseTime.addingTimeInterval(74)).contains(cmd1))
        XCTAssertTrue(queue.resendCandidates(now: baseTime.addingTimeInterval(75)).contains(cmd1))

        // Attempt 3 -> wait 300s cap
        queue.markSent(cmd1.id, at: baseTime.addingTimeInterval(75))
        XCTAssertFalse(queue.resendCandidates(now: baseTime.addingTimeInterval(374)).contains(cmd1))
        XCTAssertTrue(queue.resendCandidates(now: baseTime.addingTimeInterval(375)).contains(cmd1))

        // retryLater leaves action pending
        let retryAck = WatchCommandAck(
            commandId: cmd1.id,
            kind: .logSleepEvent,
            outcome: .retryLater(.phoneStorageUnavailable),
            message: "Storage unavailable",
            decidedAt: baseTime.addingTimeInterval(380)
        )
        queue.apply(retryAck)
        XCTAssertEqual(queue.pendingCount, 2)

        // Restart round-trip preserves unacknowledged actions
        let encoded = try WatchWireCodec.makeEncoder().encode(queue)
        var restored = try WatchWireCodec.makeDecoder().decode(WatchPendingQueue.self, from: encoded)
        XCTAssertEqual(restored.resendCandidates(now: baseTime.addingTimeInterval(1000)).map(\.id), [cmd1.id, cmd2.id])

        // Final ack reconciles idempotently
        let committedAck = WatchCommandAck(
            commandId: cmd1.id,
            kind: .logSleepEvent,
            outcome: .committed,
            message: "Saved",
            committedEventId: cmd1.id.uuidString,
            committedSessionId: "s-1",
            decidedAt: baseTime.addingTimeInterval(400)
        )
        restored.apply(committedAck)
        restored.apply(committedAck.asReplay()) // no-op
        XCTAssertEqual(restored.pendingCount, 1)

        // recentAcks reconciles cmd2
        let failedAck = WatchCommandAck(
            commandId: cmd2.id,
            kind: .logSleepEvent,
            outcome: .blocked(.outsideSessionBounds),
            message: "Not saved",
            decidedAt: baseTime.addingTimeInterval(405)
        )
        restored.apply(recent: [failedAck])
        XCTAssertEqual(restored.pendingCount, 0)
        XCTAssertEqual(restored.failedSleepEventActions(of: .bathroom).count, 1)

        // Dismiss removes from failed list; prune removes old acknowledged
        restored.dismiss(cmd2.id)
        XCTAssertEqual(restored.failedSleepEventActions(of: .bathroom).count, 0)
        restored.prune(acknowledgedBefore: baseTime.addingTimeInterval(401))
        XCTAssertTrue(restored.actions.isEmpty)
    }

    func testQueueCapEnforcedAt200() throws {
        var queue = WatchPendingQueue()
        for i in 0..<WatchCompanionSchema.maxQueuedActions {
            try queue.enqueue(makeBathroomCommand(at: baseTime.addingTimeInterval(Double(i))), now: baseTime)
        }
        XCTAssertThrowsError(try queue.enqueue(makeBathroomCommand(at: baseTime.addingTimeInterval(999)), now: baseTime)) { error in
            XCTAssertEqual(error as? WatchQueueError, .queueFull)
        }
    }

    func testEveryRejectedSleepEventSurvivesPruningUntilDismissedAndRequiresMatchingKind() throws {
        var queue = WatchPendingQueue()
        for kind in WatchSleepEventKind.allCases {
            let command = WatchCommand(kind: .logSleepEvent, issuedAt: baseTime, occurredAt: baseTime,
                                       expectation: .init(), payload: .sleepEvent(kind))
            try queue.enqueue(command, now: baseTime)
            queue.apply(.init(commandId: command.id, kind: .undoSleepEvent, outcome: .committed,
                              message: "", decidedAt: baseTime))
            XCTAssertTrue(queue.pendingActions(of: kind).contains { $0.id == command.id })
            queue.apply(.init(commandId: command.id, kind: command.kind, outcome: .blocked(.noMatchingSession),
                              message: "", decidedAt: baseTime))
        }
        queue.prune(acknowledgedBefore: baseTime.addingTimeInterval(86_400))
        XCTAssertEqual(queue.failedSleepEventActions().count, WatchSleepEventKind.allCases.count)
        for entry in queue.failedSleepEventActions() { queue.dismiss(entry.id) }
        XCTAssertTrue(queue.failedSleepEventActions().isEmpty)
        XCTAssertTrue(queue.resendCandidates(now: baseTime).isEmpty)
    }

    func testRestoredQueueCannotRetryMedicationOrMismatchedPayloads() throws {
        let bad = [
            WatchCommand(schemaVersion: 999, kind: .logSleepEvent, issuedAt: baseTime, occurredAt: baseTime,
                         expectation: .init(), payload: .sleepEvent(.water)),
            WatchCommand(kind: .confirmDose2, issuedAt: baseTime, expectation: .init(), payload: .dose2(wakeMethod: .alarm)),
            WatchCommand(kind: .logSleepEvent, issuedAt: baseTime, expectation: .init(), payload: .skipDose2(userConfirmed: true))
        ]
        let good = makeBathroomCommand(at: baseTime)
        let entries = (bad + [good]).map { WatchPendingAction(command: $0, createdAt: baseTime) }
        let encoded = try WatchWireCodec.makeEncoder().encode(["actions": entries])
        var restored = try WatchWireCodec.makeDecoder().decode(WatchPendingQueue.self, from: encoded)
        XCTAssertEqual(restored.pendingCount, 1)
        XCTAssertEqual(restored.resendCandidates(now: baseTime), [good])
        XCTAssertTrue(restored.canRetryTransfer(good))
        restored.apply(.init(commandId: good.id, kind: good.kind, outcome: .committed, message: "", decidedAt: baseTime))
        XCTAssertFalse(restored.canRetryTransfer(good))
        for cmd in bad {
            XCTAssertFalse(restored.canRetryTransfer(cmd))
            XCTAssertThrowsError(try restored.enqueue(cmd, now: baseTime))
        }
    }

    func testUnknownMedicationReconciliationUsesOnlyReadOnlyRefreshAndMatchingFinalReceipts() throws {
        for kind in WatchCommandKind.allCases where kind.isMedication {
            let id = UUID()
            let state = WatchLiveCommandState.unknown(commandId: id, kind: kind, issuedAt: baseTime)
            let request = WatchCommand.refresh(snapshot: nil, now: baseTime.addingTimeInterval(20))
            XCTAssertEqual(request.kind, .requestSnapshot)
            XCTAssertEqual(request.payload, .snapshotRequest)
            XCTAssertNotEqual(request.id, id)
            let mismatches: [WatchCommandAck] = [
                .init(commandId: id, kind: .requestSnapshot, outcome: .committed, message: "", decidedAt: baseTime),
                .init(commandId: UUID(), kind: kind, outcome: .committed, message: "", decidedAt: baseTime),
                .init(commandId: id, kind: kind, outcome: .retryLater(.phoneStorageUnavailable), message: "", decidedAt: baseTime),
                .init(schemaVersion: 999, commandId: id, kind: kind, outcome: .committed, message: "", decidedAt: baseTime)
            ]
            XCTAssertNil(state.receipt(in: mismatches))
            let final = WatchCommandAck(commandId: id, kind: kind, outcome: .committedAttention, message: "", decidedAt: baseTime)
            XCTAssertEqual(state.receipt(in: mismatches + [final]), final)
            XCTAssertNil(WatchLiveCommandState.result(final).receipt(in: [final]))
        }
    }
}
