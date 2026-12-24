import Foundation
import DoseCore

enum WatchSleepEventCommitResult: Equatable, Sendable {
    case committed(eventId: String, sessionId: String)
    case alreadyApplied(eventId: String)
    case blocked(WatchDenialCode, String)
    case retryLater(WatchRetryCode, String)
    case failed(String)
}

enum WatchSleepEventUndoResult: Equatable, Sendable {
    case committed(String)
    case blocked(WatchDenialCode, String)
    case retryLater(WatchRetryCode, String)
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
                if storage.sleepEventExists(id: row.commandId.uuidString) {
                    let ack = WatchCommandAck(
                        commandId: row.commandId,
                        kind: row.kind,
                        outcome: .committed,
                        message: "Saved",
                        committedEventId: row.commandId.uuidString,
                        committedSessionId: row.expectedSessionId,
                        decidedAt: timestamp
                    )
                    storage.finalizeWatchReceipt(
                        commandId: row.commandId,
                        ack: ack,
                        eventId: row.commandId.uuidString,
                        sessionId: row.expectedSessionId,
                        updatedAt: timestamp
                    )
                } else {
                    storage.deleteWatchReceipt(commandId: row.commandId)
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

        // Check for an undo tombstone that arrived before this sleep event.
        if let existingReceipt = storage.fetchWatchReceipt(commandId: commandId),
           existingReceipt.status == .final,
           let decoded = existingReceipt.decodedAck,
           case .blocked(.cancelledByUndo) = decoded.outcome {
            return .blocked(.cancelledByUndo, "Cancelled on watch before sync.")
        }

        let eventId = commandId.uuidString
        // Never overwrite an existing event row (guards against clobbering user edits on duplicate delivery).
        if storage.sleepEventExists(id: eventId) {
            return .alreadyApplied(eventId: eventId)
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
            guard !storage.sleepEventExists(id: eventId) else {
                return .alreadyApplied(eventId: eventId)
            }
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

    func undoWatchSleepEvent(
        targetCommandId: UUID,
        undoIssuedAt: Date,
        now: Date
    ) -> WatchSleepEventUndoResult {
        guard isWatchStorageAvailable else {
            return .retryLater(.phoneStorageUnavailable, "iPhone storage unavailable. Will retry.")
        }

        let targetIdString = targetCommandId.uuidString
        if let targetReceipt = storage.fetchWatchReceipt(commandId: targetCommandId),
           targetReceipt.status == .final {
            let referenceOccurred = targetReceipt.occurredAt ?? targetReceipt.issuedAt
            if undoIssuedAt.timeIntervalSince(referenceOccurred) > WatchCompanionSchema.undoServerLimit {
                return .blocked(.undoWindowExpired, "Undo window expired. Edit or delete in iPhone History.")
            }
            if storage.sleepEventExists(id: targetIdString) {
                deleteSleepEvent(id: targetIdString)
                return .committed("Event removed.")
            }
            return .committed("Event already removed.")
        }

        // Target not yet received: record a tombstone so a delayed transferUserInfo is cancelled cleanly.
        let tombstoneAck = WatchCommandAck(
            commandId: targetCommandId,
            kind: .logSleepEvent,
            outcome: .blocked(.cancelledByUndo),
            message: "Cancelled on watch before sync.",
            decidedAt: now
        )
        _ = storage.upsertFinalWatchReceiptTombstone(
            targetCommandId: targetCommandId,
            ack: tombstoneAck,
            receivedAt: now
        )
        return .committed("Undo recorded before delivery.")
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
