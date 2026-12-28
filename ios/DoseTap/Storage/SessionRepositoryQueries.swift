import Foundation
import DoseCore

@MainActor
public extension SessionRepository {
    struct NapSummary {
        let count: Int
        let totalMinutes: Int

        init(count: Int, totalMinutes: Int) {
            self.count = count
            self.totalMinutes = totalMinutes
        }
    }

    internal func nightOutcomeSnapshot(sessionDate: String) throws -> NightOutcomeSnapshot {
        try storage.nightOutcomeSnapshot(sessionDate: sessionDate)
    }

    internal func reviewedWindowAssessment(sessionDate: String) -> ReviewedWindowAssessment {
        storage.reviewedWindowAssessment(sessionDate: sessionDate, now: clock())
    }

    internal func reviewedWindowAssessments(sessionDates: [String]) -> [String: ReviewedWindowAssessment] {
        storage.reviewedWindowAssessments(sessionDates: sessionDates, now: clock())
    }

    @discardableResult
    internal func saveNightOutcome(_ answers: NightOutcomeDiary, review: NightOutcomeSnapshot, reason: String) -> MedicationMutationResult {
        let result = storage.saveNightOutcome(answers, review: review, reason: reason, recordedAt: clock())
        if result.isCommitted { sessionDidChange.send() }
        return result
    }

    /// Get the current session date string (based on the rollover boundary).
    func currentSessionDateString() -> String {
        activeSessionDate ?? currentSessionKey
    }

    /// Get the current session id (falls back to session date for legacy rows).
    func currentSessionIdString() -> String {
        activeSessionId ?? activeSessionDate ?? currentSessionKey
    }

    /// Original local diary records for a full archive or a single History collection.
    internal func exportIndependentSourceRecords(in table: String? = nil) throws -> [StoredExportSourceRecord] {
        try storage.exportIndependentSourceRecords(in: table)
    }

    internal func exportSourceSnapshot(sessionDate: String) throws -> ExportSourceSnapshot {
        try storage.exportSourceSnapshot(sessionDate: sessionDate)
    }

    /// Checked original dose and sleep ledger rows for the export's date group.
    internal func eventExportRecords(sessionDate: String) throws -> [StoredEventExportRecord] {
        try storage.eventExportRecords(sessionDate: sessionDate)
    }

    /// Raw medication rows for sync/export code paths that need storage metadata.
    internal func medicationExportRecords(for sessionDate: String) throws -> [StoredMedicationExportRecord] {
        try storage.medicationExportRecords(sessionDate: sessionDate)
    }

    internal func inventoryExportRecords() throws -> [StoredInventoryExportRecord] {
        try storage.inventoryExportRecords()
    }

    internal func sessionDatesForExport() throws -> [String] {
        try storage.readSessionDates()
    }

    /// Compatibility rows for existing sync and UI consumers.
    func fetchStoredMedicationEntries(for sessionDate: String) -> [StoredMedicationEntry] {
        storage.fetchMedicationEvents(sessionDate: sessionDate)
    }

    /// Compute the planner/pre-sleep session date key for a given timestamp without
    /// binding it to the currently active session id.
    func preSleepSessionDateKey(for date: Date) -> String {
        preSleepSessionKey(for: date, timeZone: timeZoneProvider(), rolloverHour: rolloverHour)
    }

    /// Get all session dates from storage for export.
    func getAllSessions() -> [String] {
        storage.getAllSessionDates()
    }

    /// Fetch morning check-in for a session.
    func fetchMorningCheckIn(for sessionDate: String) -> StoredMorningCheckIn? {
        guard let identity = storage.medicationSessionIdentity(nil, sessionDate: sessionDate),
              let coreCheckIn = storage.fetchMorningCheckIn(sessionKey: identity)
                ?? (identity == sessionDate ? nil : storage.fetchMorningCheckIn(sessionKey: sessionDate)),
              coreCheckIn.sessionDate == sessionDate else { return nil }
        return convertMorningCheckIn(coreCheckIn)
    }

    /// Fetch normalized check-in submissions for a session.
    func fetchCheckInSubmissions(for sessionDate: String) -> [StoredCheckInSubmission] {
        storage.fetchCheckInSubmissions(sessionDate: sessionDate)
    }

    /// Fetch morning check-in for the current session.
    func fetchMorningCheckInForCurrentSession() -> StoredMorningCheckIn? {
        let key = activeSessionId ?? activeSessionDate ?? currentSessionKey
        guard let coreCheckIn = storage.fetchMorningCheckIn(sessionKey: key) else { return nil }
        return convertMorningCheckIn(coreCheckIn)
    }

    /// Fetch the most recent prior morning check-in for carry-forward defaults.
    func fetchMostRecentMorningCheckIn(excluding sessionKey: String? = nil) -> StoredMorningCheckIn? {
        storage.fetchMostRecentStoredMorningCheckIn(excludingSessionKey: sessionKey)
    }

    /// Record a durable symptom event through the native symptom-event write gate.
    @discardableResult
    func recordSymptomEvent(
        _ event: StoredSymptomEvent,
        idempotencyKey: String
    ) throws -> StoredSymptomEvent {
        try storage.recordSymptomEvent(event, idempotencyKey: idempotencyKey)
    }

    /// Fetch symptom events for a session date.
    func fetchSymptomEvents(sessionDate: String) -> [StoredSymptomEvent] {
        storage.fetchSymptomEvents(sessionDate: sessionDate)
    }

    /// Fetch the rebuilt symptom summary for a session date.
    func fetchSymptomSummary(sessionDate: String) -> StoredSymptomSummary? {
        storage.fetchSymptomSummary(sessionDate: sessionDate)
    }

    /// Fetch tonight's sleep events for the current session.
    func fetchTonightSleepEvents() -> [StoredSleepEvent] {
        if let sessionId = activeSessionId {
            return storage.fetchSleepEvents(forSessionId: sessionId)
        }
        if let sessionDate = activeSessionDate {
            return storage.fetchSleepEvents(forSession: sessionDate)
        }
        return storage.fetchSleepEvents(forSession: currentSessionKey)
    }

    /// Fetch sleep events for a specific session date.
    func fetchSleepEvents(for sessionDate: String) -> [StoredSleepEvent] {
        storage.fetchSleepEvents(forSession: sessionDate)
    }

    /// Fetch sleep events for a specific session (alternate label).
    func fetchSleepEvents(forSession sessionDate: String) -> [StoredSleepEvent] {
        storage.fetchSleepEvents(forSession: sessionDate)
    }

    /// Summarize naps for a session by pairing `nap_start` and `nap_end` events in timestamp order.
    func napSummary(for sessionDate: String) -> NapSummary {
        Self.napSummary(events: fetchSleepEvents(for: sessionDate))
    }

    internal static func napSummary(events: [StoredSleepEvent]) -> NapSummary {
        let events = events.sorted { $0.timestamp < $1.timestamp }
        var openStarts: [Date] = []
        var napCount = 0
        var totalMinutes = 0

        for event in events {
            let type = event.eventType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch type {
            case "nap_start", "nap start":
                openStarts.append(event.timestamp)
            case "nap_end", "nap end":
                if let start = openStarts.popLast() {
                    napCount += 1
                    totalMinutes += max(0, TimeIntervalMath.minutesBetween(start: start, end: event.timestamp))
                } else {
                    napCount += 1
                }
            default:
                continue
            }
        }

        napCount += openStarts.count
        return NapSummary(count: napCount, totalMinutes: totalMinutes)
    }

    /// Fetch dose events for the active session (ordered by timestamp asc).
    func fetchDoseEventsForActiveSession() -> [DoseCore.StoredDoseEvent] {
        let sessionDate = activeSessionDate ?? currentSessionKey
        return loadDoseEvents(sessionId: activeSessionId, sessionDate: sessionDate)
    }

    /// The active snapshot also holds sort keys for unknown times. Require the
    /// corresponding medication event before scheduling from that snapshot.
    var dose1TimeForReminders: Date? {
        guard let dose1Time, activeSessionId != nil else { return nil }
        let first = fetchDoseEventsForActiveSession().filter { $0.eventType == "dose1" }
        guard first.count == 1, !first[0].hasUnknownOccurrenceTime,
              abs(first[0].timestamp.timeIntervalSince(dose1Time)) < 0.001 else { return nil }
        return dose1Time
    }

    /// True when the active session's Dose 1 record has unknown occurrence time so prospective
    /// countdowns, window-open guidance, and fallback alarm targets are suppressed (DOSETAP-124).
    public var isDose1TimeUnknown: Bool {
        guard dose1Time != nil, activeSessionId != nil else { return false }
        let first = fetchDoseEventsForActiveSession().filter {
            CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1
        }
        return first.contains { $0.hasUnknownOccurrenceTime }
    }

    /// The confirmed treatment target is distinct from a later snoozed alarm.
    var activeDoseTargetMinutes: Int {
        confirmedDoseTargetMinutes(in: fetchDoseEventsForActiveSession())
    }

    func confirmedDoseTargetMinutes(in events: [DoseCore.StoredDoseEvent]) -> Int {
        let settings = UserSettingsManager.shared
        let first = events.filter {
            CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1
        }
        guard first.count == 1, let metadata = first[0].metadata,
              let object = try? JSONSerialization.jsonObject(with: Data(metadata.utf8)) as? [String: Any],
              let minutes = object["reminder_interval_minutes"] as? Int,
              settings.validTargetOptions.contains(minutes) else { return settings.targetIntervalMinutes }
        return minutes
    }

    /// Fetch dose events for a specific session date (ordered by timestamp asc).
    func fetchDoseEvents(forSessionDate sessionDate: String) -> [DoseCore.StoredDoseEvent] {
        loadDoseEvents(sessionId: fetchSessionId(forSessionDate: sessionDate), sessionDate: sessionDate)
    }

    /// Fetch recent events across all sessions for history display.
    func fetchRecentEvents(limit: Int = 50) -> [StoredSleepEvent] {
        storage.fetchEvents(limit: limit)
    }

    /// Fetch all sleep events for timeline display.
    func fetchAllSleepEvents(limit: Int = 500) -> [StoredSleepEvent] {
        storage.fetchAllSleepEventsLocal(limit: limit)
    }

    /// Fetch all dose logs for timeline display.
    func fetchAllDoseLogs(limit: Int = 500) -> [StoredDoseLog] {
        let sessions = storage.fetchRecentSessionsLocal(days: 365)
        return sessions.prefix(limit).compactMap { session in
            guard let dose1Time = session.dose1Time else { return nil }
            return StoredDoseLog(
                id: session.sessionDate,
                sessionDate: session.sessionDate,
                dose1Time: dose1Time,
                dose2Time: session.dose2Time,
                dose2Skipped: session.dose2Skipped,
                snoozeCount: session.snoozeCount
            )
        }
    }

    /// Filter session dates to those that still exist.
    func filterExistingSessionDates(_ dates: [String]) -> [String] {
        storage.filterExistingSessionDates(dates)
    }

    /// Fetch session id for a given session date.
    func fetchSessionId(forSessionDate sessionDate: String) -> String? {
        storage.fetchSessionId(forSessionDate: sessionDate)
    }

    /// Export all data to CSV.
    func exportToCSV() -> String {
        storage.exportToCSV()
    }

    /// Fetch the most recent pre-sleep log for prefilling forms.
    func fetchMostRecentPreSleepLog() -> StoredPreSleepLog? {
        storage.fetchMostRecentPreSleepLog()
    }

    /// Fetch the most recent completed pre-sleep log for carry-forward defaults.
    func fetchMostRecentCompletedPreSleepLog() -> StoredPreSleepLog? {
        storage.fetchMostRecentCompletedPreSleepLog()
    }

    /// Get schema version for debug display.
    func getSchemaVersion() -> Int {
        storage.getSchemaVersion()
    }

    /// Get session date string for a given date.
    func sessionDateString(for date: Date) -> String {
        storage.sessionDateString(for: date)
    }

    /// Fetch recent sessions for history display.
    func fetchRecentSessions(days: Int = 7) -> [SessionSummary] {
        storage.fetchRecentSessionsLocal(days: days)
    }

    /// Async compatibility wrapper for test/API parity.
    func fetchRecentSessionsAsync(days: Int = 7) async -> [SessionSummary] {
        fetchRecentSessions(days: days)
    }

    /// Fetch dose log for a specific session.
    func fetchDoseLog(forSession sessionDate: String) -> StoredDoseLog? {
        storage.fetchDoseLog(forSession: sessionDate)
    }

    /// Most recent incomplete session for check-in prompts.
    func mostRecentIncompleteSession() -> String? {
        let excluded = activeSessionDate ?? currentSessionKey
        return storage.mostRecentIncompleteSession(excluding: excluded)
    }

    /// Fetch pre-sleep log by session ID.
    func fetchMostRecentPreSleepLog(sessionId: String) -> StoredPreSleepLog? {
        storage.fetchMostRecentPreSleepLog(sessionId: sessionId)
    }

    /// Prefer exact identity; accept a pre-session date placeholder only for one unambiguous session.
    func plannedSleepingSetup(sessionID: String, sessionDate: String? = nil) -> SleepingSetup? {
        var candidate = storage.fetchMostRecentPreSleepLog(sessionId: sessionID)
        if candidate == nil, let sessionDate, sessionDate != sessionID,
           storage.medicationSessionIdentity(nil, sessionDate: sessionDate) == sessionID {
            candidate = storage.fetchMostRecentPreSleepLog(sessionId: sessionDate)
        }
        guard let log = candidate,
              log.completionState == "complete", let setup = log.answers?.sleepingSetup,
              setup.version == 1, !setup.isEmpty else { return nil }
        return setup.normalized
    }

    /// Resolve and fetch the session's canonical pre-sleep log for sync/export flows.
    func fetchPreSleepLog(forSessionDate sessionDate: String) -> StoredPreSleepLog? {
        let resolvedSessionId = fetchSessionId(forSessionDate: sessionDate) ?? sessionDate
        return storage.fetchMostRecentPreSleepLog(sessionId: resolvedSessionId)
            ?? (resolvedSessionId == sessionDate ? nil : storage.fetchMostRecentPreSleepLog(sessionId: sessionDate))
    }

    /// Get all discovered session dates from local storage for sync export.
    func allSessionDatesForSync() -> [String] {
        storage.getAllSessionDates()
    }

    /// Fetch pending CloudKit tombstones.
    func fetchCloudKitTombstones(limit: Int = 500) -> [CloudKitTombstone] {
        storage.fetchCloudKitTombstones(limit: limit)
    }

    /// Clear delivered CloudKit tombstones.
    func clearCloudKitTombstones(keys: [String]) {
        storage.clearCloudKitTombstones(keys: keys)
    }

    /// Fetch list of recent session keys for the night review picker.
    func getRecentSessionKeys(limit: Int = 30) -> [String] {
        storage.fetchRecentSessionsLocal(days: limit).map { $0.sessionDate }
    }

    /// Fetch sleep events for a specific session using local view models.
    func fetchSleepEventsLocal(for sessionKey: String) -> [StoredSleepEvent] {
        storage.fetchSleepEvents(forSession: sessionKey)
    }
}

private extension SessionRepository {
    func convertMorningCheckIn(_ core: DoseCore.StoredMorningCheckIn) -> StoredMorningCheckIn {
        StoredMorningCheckIn(
            id: core.id,
            sessionId: core.sessionId,
            timestamp: core.timestamp,
            sessionDate: core.sessionDate,
            sleepQuality: core.sleepQuality,
            feelRested: core.feelRested,
            grogginess: core.grogginess,
            sleepInertiaDuration: core.sleepInertiaDuration,
            dreamRecall: core.dreamRecall,
            hasPhysicalSymptoms: core.hasPhysicalSymptoms,
            physicalSymptomsJson: core.physicalSymptomsJson,
            hasRespiratorySymptoms: core.hasRespiratorySymptoms,
            respiratorySymptomsJson: core.respiratorySymptomsJson,
            mentalClarity: core.mentalClarity,
            mood: core.mood,
            anxietyLevel: core.anxietyLevel,
            stressLevel: core.stressLevel,
            stressContextJson: core.stressContextJson,
            readinessForDay: core.readinessForDay,
            hadSleepParalysis: core.hadSleepParalysis,
            hadHallucinations: core.hadHallucinations,
            hadAutomaticBehavior: core.hadAutomaticBehavior,
            fellOutOfBed: core.fellOutOfBed,
            hadConfusionOnWaking: core.hadConfusionOnWaking,
            usedSleepTherapy: core.usedSleepTherapy,
            sleepTherapyJson: core.sleepTherapyJson,
            hasSleepEnvironment: core.hasSleepEnvironment,
            sleepEnvironmentJson: core.sleepEnvironmentJson,
            timingContextJson: core.timingContextJson,
            notes: core.notes
        )
    }
}
