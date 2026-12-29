import Foundation
import DoseCore
import os.log

private let routerLog = Logger(subsystem: "com.dosetap.app", category: "WatchCommandRouter")

struct WatchCommandRouteResponse: Equatable, Sendable {
    let ack: WatchCommandAck
    let snapshot: WatchSessionSnapshot?
}

@available(iOS 15.0, *)
@MainActor
final class WatchCommandRouter {
    private let coordinator: DoseActionCoordinator
    private let sessionRepository: SessionRepository
    private let snapshotProvider: () -> WatchSessionSnapshot?
    private let nowProvider: () -> Date
    private let protectedDataProvider: () -> Bool
    private let allowMedicationWhilePhoneLocked: Bool

    /// Serial queue tail so interleaved or duplicate deliveries never race during async awaits.
    private var serialTail: Task<Void, Never>?

    init(
        coordinator: DoseActionCoordinator,
        sessionRepository: SessionRepository,
        snapshotProvider: @escaping () -> WatchSessionSnapshot?,
        nowProvider: @escaping () -> Date = Date.init,
        protectedDataProvider: @escaping () -> Bool = { true },
        allowMedicationWhilePhoneLocked: Bool = WatchCompanionSchema.medicationCommandsWhilePhoneLocked
    ) {
        self.coordinator = coordinator
        self.sessionRepository = sessionRepository
        self.snapshotProvider = snapshotProvider
        self.nowProvider = nowProvider
        self.protectedDataProvider = protectedDataProvider
        self.allowMedicationWhilePhoneLocked = allowMedicationWhilePhoneLocked
    }

    func handleEnvelope(
        _ envelope: [String: Any],
        transport: WatchTransport
    ) async -> WatchCommandRouteResponse {
        switch WatchWireCodec.decodeCommandEnvelope(envelope) {
        case .failure(let rejectCode):
            let ack = WatchCommandAck(
                commandId: UUID(),
                kind: .requestSnapshot,
                outcome: .rejected(rejectCode),
                message: "Watch command rejected (\(rejectCode.rawValue)).",
                decidedAt: nowProvider()
            )
            return WatchCommandRouteResponse(ack: ack, snapshot: snapshotProvider())
        case .success(let command):
            return await handle(command, transport: transport)
        }
    }

    func handle(
        _ command: WatchCommand,
        transport: WatchTransport
    ) async -> WatchCommandRouteResponse {
        let previous = serialTail
        let task = Task<WatchCommandRouteResponse, Never> { @MainActor in
            await previous?.value
            return await self.executeSerial(command, transport: transport)
        }
        serialTail = Task<Void, Never> {
            _ = await task.value
        }
        return await task.value
    }

    private func executeSerial(
        _ command: WatchCommand,
        transport: WatchTransport
    ) async -> WatchCommandRouteResponse {
        let receivedAt = nowProvider()

        if command.kind == .requestSnapshot {
            guard sessionRepository.isWatchStorageAvailable else {
                let ack = WatchCommandAck(
                    commandId: command.commandId,
                    kind: .requestSnapshot,
                    outcome: .retryLater(.phoneStorageUnavailable),
                    message: "iPhone storage unavailable.",
                    decidedAt: receivedAt
                )
                return WatchCommandRouteResponse(ack: ack, snapshot: nil)
            }
            let ack = WatchCommandAck(
                commandId: command.commandId,
                kind: .requestSnapshot,
                outcome: .committed,
                message: "Snapshot refreshed.",
                decidedAt: receivedAt
            )
            return WatchCommandRouteResponse(ack: ack, snapshot: snapshotProvider())
        }

        // 1. Storage availability check before touching the ledger.
        guard sessionRepository.isWatchStorageAvailable else {
            routerLog.warning("Watch command deferred: storage unavailable kind=\(command.kind.rawValue, privacy: .private)")
            let ack = WatchCommandAck(
                commandId: command.commandId,
                kind: command.kind,
                outcome: .retryLater(.phoneStorageUnavailable),
                message: "Unlock your iPhone once, then try again. Nothing was recorded.",
                decidedAt: receivedAt
            )
            return WatchCommandRouteResponse(ack: ack, snapshot: nil)
        }

        func retryStorage() -> WatchCommandRouteResponse {
            .init(ack: .init(commandId: command.commandId, kind: command.kind,
                outcome: .retryLater(.phoneStorageUnavailable), message: "Could not verify this event. Will retry.",
                decidedAt: receivedAt), snapshot: nil)
        }

        // 2. Replay precedes age checks. Undo must own its receipt from lookup through commit.
        if command.kind == .undoSleepEvent {
            guard case .undoSleepEvent = command.payload else {
                return .init(ack: .init(commandId: command.commandId, kind: command.kind,
                    outcome: .rejected(.kindPayloadMismatch), message: "Invalid Undo.", decidedAt: receivedAt), snapshot: nil)
            }
            do {
                let ack = try sessionRepository.undoWatchSleepEvent(command, transport: transport, now: receivedAt)
                return .init(ack: ack, snapshot: snapshotProvider())
            } catch { return retryStorage() }
        }
        if command.kind == .logSleepEvent {
            do {
                if let stored = try sessionRepository.existingWatchLog(command, now: receivedAt) {
                    return .init(ack: stored.asReplay(), snapshot: snapshotProvider())
                }
            } catch { return retryStorage() }
        } else if let existing = sessionRepository.watchReceipt(for: command.commandId),
           existing.kind == command.kind, existing.status == .final,
           let storedAck = existing.decodedAck {
            routerLog.info("Watch command replayed from ledger kind=\(command.kind.rawValue, privacy: .private)")
            return WatchCommandRouteResponse(
                ack: storedAck.asReplay(),
                snapshot: snapshotProvider()
            )
        }

        // 3. Strict validator check.
        if let rejectCode = WatchCommandValidator.validate(command, transport: transport, receivedAt: receivedAt) {
            let ack = WatchCommandAck(
                commandId: command.commandId,
                kind: command.kind,
                outcome: .rejected(rejectCode),
                message: Self.rejectionMessage(for: rejectCode),
                decidedAt: receivedAt
            )
            _ = sessionRepository.beginWatchReceipt(command, transport: transport, receivedAt: receivedAt)
            _ = sessionRepository.finalizeWatchReceipt(commandId: command.commandId, ack: ack, updatedAt: receivedAt)
            return WatchCommandRouteResponse(ack: ack, snapshot: snapshotProvider())
        }

        // 4. Optional locked-phone gate for medication commands (owner gate G11).
        if command.kind.isMedication && !allowMedicationWhilePhoneLocked && !protectedDataProvider() {
            let ack = WatchCommandAck(
                commandId: command.commandId,
                kind: command.kind,
                outcome: .blocked(.phoneLocked),
                message: "Unlock your iPhone to record doses. Nothing was recorded.",
                decidedAt: receivedAt
            )
            _ = sessionRepository.beginWatchReceipt(command, transport: transport, receivedAt: receivedAt)
            _ = sessionRepository.finalizeWatchReceipt(commandId: command.commandId, ack: ack, updatedAt: receivedAt)
            return WatchCommandRouteResponse(ack: ack, snapshot: snapshotProvider())
        }

        // 5. Begin in-flight receipt row.
        guard sessionRepository.beginWatchReceipt(command, transport: transport, receivedAt: receivedAt) else {
            let ack = WatchCommandAck(
                commandId: command.commandId,
                kind: command.kind,
                outcome: .retryLater(.phoneStorageUnavailable),
                message: "iPhone storage unavailable. Nothing was recorded.",
                decidedAt: receivedAt
            )
            return WatchCommandRouteResponse(ack: ack, snapshot: nil)
        }

        // 6. Dispatch by command kind.
        let execution = await dispatch(command, receivedAt: receivedAt)
        let decidedAt = nowProvider()

        let ack = WatchCommandAck(
            commandId: command.commandId,
            kind: command.kind,
            outcome: execution.outcome,
            message: execution.message,
            committedEventId: execution.eventId,
            committedSessionId: execution.sessionId,
            decidedAt: decidedAt
        )

        // 7. Finalize ledger unless outcome is retryLater (remove in-flight so redelivery retries).
        if command.kind == .logSleepEvent, ack.outcome.isStoredInLedger {
            do { try sessionRepository.finishWatchLog(ack) }
            catch { return retryStorage() }
        } else if ack.outcome.isStoredInLedger {
            _ = sessionRepository.finalizeWatchReceipt(
                commandId: command.commandId,
                ack: ack,
                eventId: execution.eventId,
                sessionId: execution.sessionId,
                updatedAt: decidedAt
            )
        } else {
            _ = sessionRepository.storage.deleteWatchReceipt(commandId: command.commandId)
        }

        routerLog.info("Watch command completed kind=\(command.kind.rawValue, privacy: .private) outcome=\(String(describing: ack.outcome), privacy: .private)")
        return WatchCommandRouteResponse(ack: ack, snapshot: snapshotProvider())
    }

    private struct DispatchExecution {
        let outcome: WatchCommandOutcome
        let message: String
        let eventId: String?
        let sessionId: String?
    }

    private func dispatch(_ command: WatchCommand, receivedAt: Date) async -> DispatchExecution {
        switch command.payload {
        case .sleepEvent(let kind):
            guard let occurredAt = command.occurredAt else {
                return DispatchExecution(outcome: .rejected(.missingOccurrence), message: "Missing event time.", eventId: nil, sessionId: nil)
            }
            let result = sessionRepository.recordWatchSleepEvent(
                commandId: command.commandId,
                kind: kind,
                occurredAt: occurredAt,
                expectedSessionId: command.expectation.sessionId,
                now: receivedAt
            )
            switch result {
            case .committed(let eventId, let sessionId):
                return DispatchExecution(outcome: .committed, message: "\(kind.displayName) saved.", eventId: eventId, sessionId: sessionId)
            case .alreadyApplied(let eventId):
                return DispatchExecution(outcome: .alreadyApplied, message: "\(kind.displayName) already saved.", eventId: eventId, sessionId: sessionRepository.activeSessionId)
            case .blocked(let code, let message):
                return DispatchExecution(outcome: .blocked(code), message: message, eventId: nil, sessionId: nil)
            case .retryLater(let code, let message):
                return DispatchExecution(outcome: .retryLater(code), message: message, eventId: nil, sessionId: nil)
            case .failed(let message):
                return DispatchExecution(outcome: .failed(.persistence), message: message, eventId: nil, sessionId: nil)
            }

        case .undoSleepEvent:
            // Valid Undo commands take the synchronous transaction path before dispatch.
            return DispatchExecution(outcome: .rejected(.kindPayloadMismatch), message: "Invalid Undo.",
                                     eventId: nil, sessionId: nil)

        case .dose1:
            let dispatchResult = await coordinator.confirmDose1FromWatch(command)
            return mapCoordinatorResult(dispatchResult, kind: .confirmDose1)

        case .dose2:
            let dispatchResult = await coordinator.recordDose2FromWatch(command)
            return mapCoordinatorResult(dispatchResult, kind: .confirmDose2)

        case .snooze:
            let dispatchResult = await coordinator.snoozeFromWatch(command)
            return mapCoordinatorResult(dispatchResult, kind: .snooze)

        case .skipDose2:
            let dispatchResult = await coordinator.skipDose2FromWatch(command)
            return mapCoordinatorResult(dispatchResult, kind: .skipDose2)

        case .snapshotRequest:
            return DispatchExecution(outcome: .committed, message: "Snapshot refreshed.", eventId: nil, sessionId: sessionRepository.activeSessionId)
        }
    }

    private func mapCoordinatorResult(
        _ result: WatchCoordinatorDispatchResult,
        kind: WatchCommandKind
    ) -> DispatchExecution {
        switch result {
        case .needsPhone(let reason, let message):
            return DispatchExecution(outcome: .needsPhone(reason), message: message, eventId: nil, sessionId: nil)
        case .stale(let reason, let message):
            return DispatchExecution(outcome: .stale(reason), message: message, eventId: nil, sessionId: nil)
        case .blocked(let code, let message):
            return DispatchExecution(outcome: .blocked(code), message: message, eventId: nil, sessionId: nil)
        case .actionResult(let actionResult, let decisionPhase):
            let mapped = WatchActionResultMapper.map(
                actionResult,
                kind: kind,
                decisionPhase: decisionPhase,
                snoozeCount: sessionRepository.snoozeCount,
                maxSnoozes: coordinator.alarmService.maxSnoozesAllowed
            )
            let sessionId = mapped.outcome.isSuccessLike ? sessionRepository.activeSessionId : nil
            return DispatchExecution(outcome: mapped.outcome, message: mapped.message, eventId: nil, sessionId: sessionId)
        }
    }

    private static func rejectionMessage(for code: WatchRejectCode) -> String {
        switch code {
        case .unsupportedSchema: return "Update DoseTap on iPhone and Apple Watch."
        case .liveTransportRequired: return "iPhone must be reachable to record doses."
        case .expired: return "Command expired. Review Tonight and try again."
        case .confirmationMissing: return "Confirmation required on Apple Watch."
        case .invalidReminderInterval: return "Choose a valid reminder interval."
        case .futureIssuedAt: return "Watch clock is ahead of iPhone."
        default: return "Command could not be verified. Nothing was recorded."
        }
    }
}
