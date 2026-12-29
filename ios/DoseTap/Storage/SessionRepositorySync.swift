import Foundation
import DoseCore

@MainActor
public extension SessionRepository {
    /// Link pre-sleep log to session.
    func linkPreSleepLogToSession(sessionId: String) {
        let sessionDate = activeSessionDate ?? currentSessionKey
        storage.linkPreSleepLogToSession(sessionId: sessionId, sessionDate: sessionDate)
    }

    /// Clear all sleep observations without deleting medication history.
    @discardableResult
    func clearAllSleepEvents() -> Bool {
        guard storage.clearAllSleepEvents() else { return false }
        refreshAfterSleepEventDeletion()
        return true
    }

    internal static let eventDeletionFailure = "Event could not be deleted. Try again."

    internal func refreshAfterSleepEventDeletion() {
        if sleepEventSaveError == Self.eventDeletionFailure { sleepEventSaveError = nil }
        if wakeFinalTime != nil { reload() }
        else { sessionDidChange.send() }
    }

    /// Clear sleep observations while preserving the active session and its reminders.
    @discardableResult
    func clearTonightsEvents() -> Bool {
        guard storage.clearTonightsEvents(sessionDateOverride: activeSessionDate ?? currentSessionKey,
                                         sessionId: activeSessionId) else { return false }
        refreshAfterSleepEventDeletion()
        return true
    }

    /// Save dose 1 timestamp through the repository.
    @discardableResult
    func saveDose1(timestamp: Date) -> MedicationMutationResult {
        setDose1Time(timestamp)
    }

    /// Save dose 2 timestamp through the repository.
    @discardableResult
    func saveDose2(
        timestamp: Date,
        isEarly: Bool = false,
        isExtraDose: Bool = false,
        reason: String? = nil,
        reasonNotes: String? = nil
    ) -> MedicationMutationResult {
        setDose2Time(timestamp, isEarly: isEarly, isExtraDose: isExtraDose, reason: reason, reasonNotes: reasonNotes)
    }

    /// Publish a quick log only after its session and event commit.
    @discardableResult
    func insertSleepEvent(id: String, eventType: String, timestamp: Date, colorHex: String?, notes: String? = nil, expectedSessionId: String? = nil) -> Bool {
        saveQuickLog(id: id, eventType: eventType, timestamp: timestamp, colorHex: colorHex, notes: notes, expectedSessionId: expectedSessionId)
    }

    /// Upsert sleep event imported from sync with explicit session identity.
    func upsertSleepEventFromSync(
        id: String,
        eventType: String,
        timestamp: Date,
        sessionDate: String,
        sessionId: String?,
        colorHex: String?,
        notes: String?
    ) {
        storage.insertSleepEvent(
            id: id,
            eventType: normalizeStoredEventType(eventType),
            timestamp: timestamp,
            sessionDate: sessionDate,
            sessionId: sessionId ?? sessionDate,
            colorHex: colorHex,
            notes: notes
        )
    }

    /// Upsert dose event imported from sync with explicit id.
    func upsertDoseEventFromSync(
        id: String,
        eventType: String,
        timestamp: Date,
        sessionDate: String,
        sessionId: String?,
        metadata: String?
    ) {
        storage.upsertDoseEvent(
            id: id,
            eventType: eventType,
            timestamp: timestamp,
            sessionDate: sessionDate,
            sessionId: sessionId ?? sessionDate,
            metadata: metadata
        )
    }

    /// Upsert morning check-in imported from sync.
    func upsertMorningCheckInFromSync(_ checkIn: StoredMorningCheckIn) {
        if let existing = fetchMorningCheckIn(for: checkIn.sessionDate), existing.timestamp > checkIn.timestamp {
            return
        }
        storage.saveMorningCheckIn(checkIn, forSession: checkIn.sessionDate)
    }

    /// Upsert pre-sleep log imported from sync.
    func upsertPreSleepLogFromSync(_ log: StoredPreSleepLog, sessionDate: String) {
        storage.upsertPreSleepLogFromSync(log, sessionDate: sessionDate)
    }

    /// Upsert medication event imported from sync.
    func upsertMedicationEventFromSync(_ entry: StoredMedicationEntry) {
        storage.upsertMedicationEvent(entry)
    }

    /// Delete a sleep event imported as removed by sync.
    func deleteSleepEventFromSync(id: String) {
        if storage.deleteSleepEvent(id: id, recordCloudKitDeletion: false) { refreshAfterSleepEventDeletion() }
    }

    /// Delete a dose event imported as removed by sync.
    func deleteDoseEventFromSync(id: String) {
        storage.deleteDoseEvent(id: id, recordCloudKitDeletion: false)
    }

    /// Delete a morning check-in imported as removed by sync.
    func deleteMorningCheckInFromSync(id: String) {
        storage.deleteMorningCheckIn(id: id, recordCloudKitDeletion: false)
    }

    /// Delete a pre-sleep log imported as removed by sync.
    func deletePreSleepLogFromSync(id: String) {
        storage.deletePreSleepLog(id: id, recordCloudKitDeletion: false)
    }

    /// Delete a medication event imported as removed by sync.
    func deleteMedicationEventFromSync(id: String) {
        storage.deleteMedicationEvent(id: id, recordCloudKitDeletion: false)
    }

    /// Delete a whole session imported as removed by sync.
    @discardableResult
    func deleteSessionFromSync(sessionDate: String) -> Bool {
        deleteStoredSession(sessionDate: sessionDate, recordCloudKitDeletion: false)
    }

    /// Reload and broadcast after a sync import batch is applied.
    func finalizeSyncImport() {
        reload()
    }
}
