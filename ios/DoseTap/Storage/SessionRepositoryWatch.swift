import Foundation
import DoseCore

enum WatchSleepEventCommitResult: Equatable, Sendable {
    case committed(eventId: String, sessionId: String)
    case alreadyApplied(eventId: String)
    case blocked(WatchDenialCode, String)
    case retryLater(WatchRetryCode, String)
    case failed(String)
}

@MainActor
extension SessionRepository {
    var isWatchStorageAvailable: Bool {
        storage.isWatchStorageAvailable
    }

    func watchReceipt(for commandId: UUID) -> WatchCommandReceiptRow? {
        storage.fetchWatchReceipt(commandId: commandId)
    }

    @discardableResult
    func beginWatchReceipt(
        _ command: WatchCommand,
        transport: WatchTransport,
        receivedAt: Date
    ) -> Bool {
        storage.insertWatchReceiptInFlight(command, transport: transport, receivedAt: receivedAt)
    }

    @discardableResult
    func finalizeWatchReceipt(
        commandId: UUID,
        ack: WatchCommandAck,
        eventId: String? = nil,
        sessionId: String? = nil,
        updatedAt: Date? = nil
    ) -> Bool {
        storage.finalizeWatchReceipt(
            commandId: commandId,
            ack: ack,
            eventId: eventId,
            sessionId: sessionId,
            updatedAt: updatedAt ?? clock()
        )
    }

    func recentWatchAcks(limit: Int = WatchCompanionSchema.maxRecentAcks) -> [WatchCommandAck] {
        storage.fetchRecentFinalWatchAcks(limit: limit)
    }

    func watchSourcedEventIds(in eventIds: [String]) -> Set<String> {
        storage.fetchWatchSourcedEventIds(in: eventIds)
    }

    func pruneWatchReceipts(now: Date? = nil) {
        storage.pruneWatchCommandReceipts(now: now ?? clock())
    }

    /// Startup recovery for rows left `in_flight` across process termination.
    func recoverInFlightWatchReceipts(now: Date? = nil) {
        let timestamp = now ?? clock()
        let rows = storage.fetchInFlightWatchReceipts()
        for row in rows {
            if row.kind == .logSleepEvent {
                do {
                    _ = try storage.recoverWatchLog(row.commandId, now: timestamp)
                } catch {
                    // Keep the pending receipt. Redelivery retries the checked recovery.
                    continue
                }
            } else if row.kind.isMedication {
                let ack = WatchCommandAck(
                    commandId: row.commandId,
                    kind: row.kind,
                    outcome: .stale(.interruptedReviewOnPhone),
                    message: "Interrupted on iPhone. Check Tonight before retrying.",
                    decidedAt: timestamp
                )
                storage.finalizeWatchReceipt(
                    commandId: row.commandId,
                    ack: ack,
                    eventId: nil,
                    sessionId: nil,
                    updatedAt: timestamp
                )
            } else {
                storage.deleteWatchReceipt(commandId: row.commandId)
            }
        }
        storage.pruneWatchCommandReceipts(now: timestamp)
    }

    func watchActiveSessionBounds() -> WatchSessionBounds? {
        guard let sessionDate = activeSessionDate, activeSessionEnd == nil else {
            return nil
        }
        let sessionId = activeSessionId ?? sessionDate
        let start = activeSessionStart ?? dose1Time ?? clock()
        return WatchSessionBounds(sessionId: sessionId, sessionDate: sessionDate, start: start, end: nil)
    }

    func recordWatchSleepEvent(
        commandId: UUID,
        kind: WatchSleepEventKind,
        occurredAt: Date,
        expectedSessionId: String?,
        now: Date
    ) -> WatchSleepEventCommitResult {
        guard isWatchStorageAvailable else {
            return .retryLater(.phoneStorageUnavailable, "iPhone storage unavailable. Will retry automatically.")
        }

        let eventId = commandId.uuidString
        do {
            if let receipt = try storage.checkedWatchReceipt(commandId), receipt.status == .final {
                guard receipt.kind == .logSleepEvent, receipt.decodedAck?.outcome == .blocked(.cancelledByUndo) else {
                    return .blocked(.policyBlocked, "Review this event in iPhone History.")
                }
                return .blocked(.cancelledByUndo, "Cancelled on watch before sync.")
            }
            if try storage.checkedWatchSleepRow(commandId) != nil {
                return .alreadyApplied(eventId: eventId)
            }
        } catch {
            return .retryLater(.phoneStorageUnavailable, "iPhone storage unavailable. Will retry.")
        }

        refreshForTimeChange()
        let activeBounds = watchActiveSessionBounds()
        let expectedBounds: WatchSessionBounds?
        if let expectedSessionId, activeBounds?.sessionId != expectedSessionId {
            expectedBounds = storage.fetchSleepSessionBounds(sessionId: expectedSessionId)
        } else {
            expectedBounds = nil
        }

        let decision = WatchSleepEventSessionPolicy.decide(
            occurredAt: occurredAt,
            expectedSessionId: expectedSessionId,
            activeSession: activeBounds,
            expectedSessionRecord: expectedBounds,
            currentSessionKey: currentSessionKey,
            now: now,
            timeZone: timeZoneProvider(),
            rolloverHour: rolloverHour
        )

        let colorHex = Self.quickLogColorHex(for: kind)

        switch decision {
        case .activeSession(let sessionId, _):
            guard saveQuickLog(
                id: eventId,
                eventType: kind.storageType,
                timestamp: occurredAt,
                colorHex: colorHex,
                notes: nil,
                finalWake: false,
                expectedSessionId: sessionId
            ) else {
                return .failed("Event not saved. Add it in iPhone History.")
            }
            return .committed(eventId: eventId, sessionId: sessionId)

        case .closedSession(let sessionId, let sessionDate):
            guard storage.insertSleepEvent(
                id: eventId,
                eventType: kind.storageType,
                timestamp: occurredAt,
                sessionDate: sessionDate,
                sessionId: sessionId,
                colorHex: colorHex,
                notes: nil
            ) else {
                return .failed("Event not saved to closed night. Add it in iPhone History.")
            }
            sessionDidChange.send()
            return .committed(eventId: eventId, sessionId: sessionId)

        case .createCurrentSession(let expectedDate):
            guard saveQuickLog(
                id: eventId,
                eventType: kind.storageType,
                timestamp: occurredAt,
                colorHex: colorHex,
                notes: nil,
                finalWake: false,
                expectedSessionId: nil
            ) else {
                return .failed("Event not saved. Add it in iPhone History.")
            }
            let committedSessionId = activeSessionId ?? activeSessionDate ?? expectedDate
            return .committed(eventId: eventId, sessionId: committedSessionId)

        case .reject(let denial):
            return .blocked(denial, Self.sleepEventDenialMessage(denial))
        }
    }

    /// A pending log may already have a committed event. Recover it on redelivery
    /// as well as launch, without waiting for a restart or replacing an edited row.
    func existingWatchLog(_ command: WatchCommand, now: Date) throws -> WatchCommandAck? {
        guard let prior = try storage.checkedWatchReceipt(command.commandId) else {
            guard try storage.checkedWatchSleepRow(command.commandId) == nil else { throw ExportReadError.unreadable }
            return nil
        }
        guard prior.kind == .logSleepEvent else { throw ExportReadError.unreadable }
        if let ack = prior.decodedAck { return ack }
        return try storage.recoverWatchLog(command.commandId, now: now)?.decodedAck
    }

    func finishWatchLog(_ ack: WatchCommandAck) throws {
        try storage.finishWatchLog(ack)
    }

    func undoWatchSleepEvent(_ command: WatchCommand, transport: WatchTransport, now: Date) throws -> WatchCommandAck {
        let result = try storage.commitWatchUndo(command, transport: transport, now: now)
        if let event = result.deleted {
            Task {
                await DiagnosticLogger.shared.logSleepEventDeleted(sessionId: event.session,
                    eventType: event.type, eventId: event.id)
            }
            sessionDidChange.send()
        }
        return result.ack
    }

    private static func quickLogColorHex(for kind: WatchSleepEventKind) -> String {
        let configured = UserSettingsManager.allAvailableEvents.first {
            normalizeStoredEventType($0.id) == kind.storageType
                || normalizeStoredEventType($0.name) == kind.storageType
        }
        return configured?.colorHex ?? kind.defaultColorHex
    }

    private static func sleepEventDenialMessage(_ code: WatchDenialCode) -> String {
        switch code {
        case .futureTimestamp:
            return "Event timestamp is in the future. Add it in iPhone History."
        case .tooOld:
            return "Event is older than 7 days. Add it in iPhone History."
        case .sessionNotFound:
            return "That night was deleted on iPhone. Add the event in iPhone History."
        case .outsideSessionBounds:
            return "Event time fell outside that night's bounds. Add it in iPhone History."
        case .noMatchingSession:
            return "No matching night found on iPhone. Add it in iPhone History."
        case .cancelledByUndo:
            return "Cancelled on watch before sync."
        default:
            return "Event not saved. Add it in iPhone History."
        }
    }
}
