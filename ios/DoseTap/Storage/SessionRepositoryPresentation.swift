import Foundation
import DoseCore
#if canImport(OSLog)
import OSLog
#endif

@MainActor
extension SessionRepository {
    // MARK: - Queries

    /// Check if a given session date is the active/current session
    public func isActiveSession(_ sessionDate: String) -> Bool {
        return sessionDate == storage.currentSessionDate()
    }

    // MARK: - Computed Context (for UI binding)

    public var doseWindowSnoozeLimit: Int { AlarmService.shared.maxSnoozesAllowed }

    /// Computed dose window context based on current session state.
    /// This is THE context that UI should bind to - it derives from repository state.
    public var currentContext: DoseWindowContext {
        let calculator = DoseWindowCalculator(config: .init(maxSnoozes: doseWindowSnoozeLimit), now: clock)
        let dose1Unknown = isDose1TimeUnknown
        let dose2Unknown = isDose2TimeUnknown
        let context = calculator.context(
            dose1At: dose1Unknown ? nil : dose1Time,
            dose2TakenAt: dose2Unknown ? nil : dose2Time,
            dose2Skipped: dose2Skipped,
            snoozeCount: snoozeCount,
            wakeFinalAt: wakeFinalTime,
            checkInCompleted: checkInCompleted,
            dose1TimeUnknown: dose1Unknown,
            dose2TimeUnknown: dose2Unknown
        )

        // Log phase transitions (edges only)
        checkAndLogPhaseTransition(newPhase: context.phase, context: context)

        return context
    }

    /// Check if phase changed and log transition (diagnostic logging at edges)
    private func checkAndLogPhaseTransition(newPhase: DoseWindowPhase, context: DoseWindowContext) {
        guard let sessionId = activeSessionId ?? activeSessionDate else { return }
        guard newPhase != lastLoggedPhase else { return }

        let previousPhase = lastLoggedPhase
        lastLoggedPhase = newPhase

        // Map phase to diagnostic event
        let event: DiagnosticEvent
        switch newPhase {
        case .active where previousPhase == .beforeWindow:
            event = .doseWindowOpened
        case .nearClose where previousPhase == .active:
            event = .doseWindowNearClose
        case .closed where previousPhase == .nearClose || previousPhase == .active:
            event = .doseWindowExpired
        default:
            event = .sessionPhaseEntered
        }

        let elapsed = context.elapsedSinceDose1.map { Int($0 / 60) }
        let remaining = context.remainingToMax.map { Int($0 / 60) }

        Task {
            await DiagnosticLogger.shared.log(event, sessionId: sessionId) { entry in
                entry.phase = String(describing: newPhase)
                entry.previousPhase = previousPhase.map { String(describing: $0) }
                entry.elapsedMinutes = elapsed
                entry.remainingMinutes = remaining
                entry.snoozeCount = context.snoozeCount
            }
        }
    }

    // MARK: - Sleep Events (Quick Log)

    /// Log a sleep event (bathroom, lights_out, wake_final, etc.)
    /// - Parameters:
    ///   - eventType: The type of event (e.g., "bathroom", "lights_out")
    ///   - timestamp: When the event occurred
    ///   - notes: Optional notes
    ///   - source: Event source (default "manual")
    @discardableResult
    public func logSleepEvent(
        eventType: String,
        timestamp: Date = Date(),
        notes: String? = nil,
        source: String = "manual"
    ) -> Bool {
        let eventId = UUID().uuidString
        let normalizedType = normalizeStoredEventType(eventType)
        guard insertSleepEvent(id: eventId, eventType: normalizedType, timestamp: timestamp, colorHex: nil, notes: notes) else { return false }
        let session = (sessionId: currentSessionIdString(), sessionDate: currentSessionDateString())

        #if canImport(OSLog)
        logger.info("Sleep event '\(normalizedType)' logged for session \(session.sessionDate)")
        #endif

        return true
    }

    /// Delete a sleep event by ID
    @discardableResult
    public func deleteSleepEvent(id: String) -> Bool {
        // Get event type before deleting (for diagnostic logging)
        let events = storage.fetchSleepEvents(forSession: currentSessionKey)
        let eventType = events.first(where: { $0.id == id })?.eventType ?? "unknown"

        guard storage.deleteSleepEvent(id: id, recordCloudKitDeletion: true) else {
            sleepEventSaveError = Self.eventDeletionFailure
            return false
        }

        // Diagnostic logging (Tier 2: Session Context)
        Task {
            await DiagnosticLogger.shared.logSleepEventDeleted(
                sessionId: currentSessionKey,
                eventType: eventType,
                eventId: id
            )
        }

        refreshAfterSleepEventDeletion()
        return true
    }
}
