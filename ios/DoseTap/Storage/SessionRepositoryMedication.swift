import Foundation
import DoseCore
#if DEBUG && targetEnvironment(simulator)
import SQLite3
#endif
#if canImport(OSLog)
import OSLog
#endif

/// A dated, read-only review. This is never a source for a live dose, timer or alarm.
struct ClosedNightReview: Identifiable {
    let id: String
    let sessionDate: String
    let events: [DoseCore.StoredDoseEvent]
    let checkIn: StoredMorningCheckIn?

    func matches(_ other: Self) -> Bool {
        id == other.id && sessionDate == other.sessionDate &&
            checkIn?.id == other.checkIn?.id && checkIn?.timestamp == other.checkIn?.timestamp
    }
}

@MainActor
public extension SessionRepository {
    internal func historySnapshot(sessionDate: String) throws -> HistoryRecordSnapshot {
        try storage.historySnapshot(sessionDate: sessionDate)
    }

    /// A current_session timestamp can be an ordering anchor for an unknown
    /// occurrence. Use the same complete ledger read for both time and precision.
    internal func morningMedicationSnapshot(sessionID: String, sessionDate: String) throws -> HistoryRecordSnapshot {
        try storage.withSQLiteTransaction {
            try checkedMorningSnapshot(sessionID: sessionID, sessionDate: sessionDate)
        }
    }

    /// Use one SQLite snapshot for the ledger, session owner and morning record.
    /// A missed check-in never reopens the session, even while the date still
    /// belongs to last night. A missing link leaves the History guard in place.
    internal func closedNightReview() -> ClosedNightReview? {
        guard !lastStorageReadFailed, hasUnprojectedMedicationEvidence,
              activeSessionId == nil, currentSessionKey == storage.currentSessionDate() else { return nil }
        return try? storage.withSQLiteTransaction {
            let state = storage.loadCurrentSessionState()
            guard !state.readFailed, state.sessionEnd != nil,
                  let id = state.sessionId, state.sessionDate == currentSessionKey,
                  let terminal = state.terminalState,
                  ["incomplete_missed_checkin", "incomplete_prep_rollover", "checkin_completed"].contains(terminal)
            else { return nil }
            let history = try checkedMorningSnapshot(sessionID: id, sessionDate: currentSessionKey)
            guard !history.isNew, history.sessionId == id,
                  history.events.contains(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) != .historyCorrection })
            else { return nil }
            return try storage.linkedClosedNight(history: history, terminal: terminal)
        }
    }

    private func checkedMorningSnapshot(sessionID: String, sessionDate: String) throws -> HistoryRecordSnapshot {
        let review = try storage.historySnapshot(sessionDate: sessionDate)
        let current = storage.loadCurrentSessionState()
        guard !current.readFailed, review.sessionDate == sessionDate,
              review.sessionId == sessionID || (review.isNew && review.events.isEmpty) else {
            throw EventStorage.MedicationReadError.incomplete
        }
        let types = try review.events.map { event in
            guard let type = CanonicalDoseEventType(canonicalizing: event.eventType) else {
                throw EventStorage.MedicationReadError.incomplete
            }
            return type
        }
        guard types.filter({ $0 == .dose1 || $0 == .dose1Skipped }).count <= 1,
              types.filter({ $0 == .dose2 || $0 == .dose2Skipped }).count <= 1 else {
            throw EventStorage.MedicationReadError.incomplete
        }
        if current.sessionDate == sessionDate, current.sessionEnd == nil {
            guard (current.sessionId ?? sessionDate) == sessionID,
                  storage.activeDoseViolations(snapshot: current, events: review.events).isEmpty else {
                throw EventStorage.MedicationReadError.incomplete
            }
        }
        return review
    }

    internal func correctMorningDoseOrder(review: HistoryRecordSnapshot, firstTime: Date?,
                                          outsideWindowConfirmed: Bool,
                                          secondTime: Date? = nil,
                                          surface: String = "morning_check_in",
                                          source: String = "morning_reconciliation") -> MedicationMutationResult {
        let now = clock()
        let result = recordMedicationMutation(storage.correctMorningDoseOrder(review: review, firstTime: firstTime,
            bounds: treatmentNightEstimateBounds(for: review.sessionDate, now: now), recordedAt: now,
            outsideWindowConfirmed: outsideWindowConfirmed, secondTime: secondTime,
            surface: surface, source: source))
        if result.isCommitted {
            if activeSessionId == review.sessionId || review.sessionDate == currentSessionKey { refreshForTimeChange() }
            sessionDidChange.send()
        }
        return result
    }

    internal func saveNightDoseEditPlan(_ plan: NightDoseEditPlan, review: HistoryRecordSnapshot,
                                        surface: String, source: String) -> MedicationMutationResult {
        let now = clock()
        let result = recordMedicationMutation(storage.saveNightDoseEditPlan(
            plan,
            review: review,
            bounds: treatmentNightEstimateBounds(for: review.sessionDate, now: now),
            recordedAt: now,
            surface: surface,
            source: source,
            targetMinutes: activeDoseTargetMinutes
        ))
        if result.isCommitted {
            if activeSessionId == review.sessionId || review.sessionDate == currentSessionKey { refreshForTimeChange() }
            sessionDidChange.send()
        }
        return result
    }

    internal func applyHistorySleepEvent(id: String, eventType: String, timestamp: Date, notes: String,
                                         review: HistoryRecordSnapshot, original: StoredSleepEvent?,
                                         remove: Bool, confirmed: Bool) -> MedicationMutationResult {
        let result = storage.saveHistorySleepEvent(id: id, eventType: eventType, timestamp: timestamp,
            notes: notes, review: review, original: original, remove: remove, confirmed: confirmed, recordedAt: clock())
        if result.isCommitted {
            if review.sessionId == activeSessionId && EventType.editsFinalWake(eventType, replacing: original?.eventType) {
                reload()
            } else {
                sessionDidChange.send()
            }
        }
        return result
    }

    internal func applyHistoryDoseChange(_ change: HistoryDoseChange, review: HistoryRecordSnapshot,
                                         confirmed: Bool, warningConfirmed: Bool) -> MedicationMutationResult {
        let now = clock()
        let result = recordMedicationMutation(storage.saveHistoryDoseChange(change, review: review,
            confirmed: confirmed, warningConfirmed: warningConfirmed, recordedAt: now,
            bounds: treatmentNightEstimateBounds(for: review.sessionDate, now: now)))
        if result.isCommitted {
            if review.sessionId == activeSessionId || review.sessionDate == currentSessionKey { refreshForTimeChange() }
            sessionDidChange.send()
        }
        return result
    }

    internal static func makeSharedRepository() -> SessionRepository {
        #if DEBUG && targetEnvironment(simulator)
        // The app delegate builds its container before DoseTapApp.init. Seed
        // isolated prior-night evidence before the first checked projection.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--uitesting"), args.contains("--uitesting-missed-morning"),
           let testID = ProcessInfo.processInfo.environment["DOSETAP_DAYTIME_TEST_ID"], UUID(uuidString: testID) != nil,
           let afternoon = Calendar.current.date(bySettingHour: 13, minute: 31, second: 0, of: Date()) {
            let storage = EventStorage.shared
            if storage.loadCurrentSessionState().sessionDate == nil {
                let start = afternoon.addingTimeInterval(-15 * 3600)
                let id = UUID().uuidString, night = storage.sessionDateString(for: start)
                precondition(storage.saveDose1(timestamp: start, sessionId: id, sessionDateOverride: night, sessionStart: start).isCommitted)
                precondition(storage.saveDose2(timestamp: start.addingTimeInterval(3 * 3600), sessionId: id, sessionDateOverride: night).isCommitted)
                storage.closeSession(sessionId: id, sessionDate: night, end: afternoon, terminalState: "incomplete_missed_checkin")
            }
            return SessionRepository(storage: storage, clock: { afternoon })
        }
        if args.contains("--uitesting") && args.contains("--uitesting-expired-session") {
            prepareExpiredSessionUITestFixture()
        }
        #endif
        return SessionRepository()
    }

    #if DEBUG && targetEnvironment(simulator)
    func prepareQuickLogWaitingUITestSession() {
        _ = setDose1Time(clock().addingTimeInterval(-60))
    }

    func prepareDurableLogUITest(medication: Bool) {
        clearTonight()
        var inserts = 0
        storage.medicationFaultInjector = { point in
            guard point == .insert else { return nil }
            inserts += 1
            guard inserts == (medication ? 2 : 1) else { return nil }
            return MedicationStorageInjectedFailure(code: .diskFull, sqliteCode: 13, detail: "Synthetic one-time write failure")
        }
    }

    func prepareDose1ReviewWriteFailureUITest() {
        var failed = false
        storage.medicationFaultInjector = { point in
            guard point == .insert, !failed else { return nil }
            failed = true
            return MedicationStorageInjectedFailure(code: .diskFull, sqliteCode: 13, detail: "Synthetic one-time write failure")
        }
    }

    /// Persist a prior-night fixture before the singleton is initialized, so
    /// process-level UI tests cover synchronous startup rollover.
    static func prepareExpiredSessionUITestFixture() {
        let storage = EventStorage.shared
        if ProcessInfo.processInfo.arguments.contains("--uitesting"),
           ProcessInfo.processInfo.arguments.contains("--uitesting-morning-save-failure"),
           let testID = ProcessInfo.processInfo.environment["DOSETAP_DAYTIME_TEST_ID"], UUID(uuidString: testID) != nil {
            let result = sqlite3_exec(storage.db, "CREATE TEMP TRIGGER reject_morning_ui BEFORE INSERT ON checkin_submissions BEGIN SELECT RAISE(ABORT, 'synthetic UI failure'); END", nil, nil, nil)
            precondition(result == SQLITE_OK, "Could not prepare isolated morning save failure fixture")
        }
        var start = Date().addingTimeInterval(-48 * 60 * 60)
        if ProcessInfo.processInfo.arguments.contains("--uitesting-mislabeled-second-dose"),
           let recorded = Calendar.current.date(bySettingHour: 4, minute: 15, second: 0, of: start) {
            start = recorded
        }
        let id = UUID().uuidString
        let date = storage.sessionDateString(for: start)
        let first = storage.saveDose1(timestamp: start, sessionId: id, sessionDateOverride: date, sessionStart: start)
        precondition(first.isCommitted, "Could not prepare prior-night Dose 1")
        if ProcessInfo.processInfo.arguments.contains("--uitesting-in-window-dose") {
            let second = storage.saveDose2(timestamp: start.addingTimeInterval(170 * 60), sessionId: id, sessionDateOverride: date)
            precondition(second.isCommitted, "Could not prepare prior-night Dose 2")
        }
    }

    func prepareWorkWarningUITestSession(working: Bool = true, elapsedMinutes: Int = 180) {
        AlarmService.shared.resetForNewSession(closingSessionId: currentSessionIdString())
        clearTonight()
        let now = clock()
        let firstDose = now.addingTimeInterval(-Double(elapsedMinutes) * 60)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZoneProvider()
        let firstMinutes = calendar.component(.hour, from: firstDose) * 60 + calendar.component(.minute, from: firstDose)
        // Keep this synthetic night open regardless of the wall-clock hour
        // at which the simulator test runs.
        UserSettingsManager.shared.prepTimeMinutes = (firstMinutes + 1439) % 1440
        let wake = now.addingTimeInterval(60 * 60)
        UserSettingsManager.shared.wakeTimeMinutes = calendar.component(.hour, from: wake) * 60 + calendar.component(.minute, from: wake)
        _ = setDose1Time(firstDose)
        let previous = try? workWakeSchedule()
        var plan = WorkWakeSchedule(timeZoneIdentifier: timeZoneProvider().identifier, workingWeekdays: working ? Set(1...7) : [], wakeMinutes: 420, target: .doseTarget)
        if let previous { plan.revision = previous.revision }
        _ = saveWorkWakeSchedule(plan)
    }
    #endif

    func workWakeSchedule() throws -> WorkWakeSchedule { try storage.loadWorkWakeSchedule() }

    @discardableResult
    func saveWorkWakeSchedule(_ value: WorkWakeSchedule) -> MedicationMutationResult {
        var revised = value
        revised.revision = UUID()
        let result = storage.saveWorkWakeSchedule(revised, expectedRevision: value.revision)
        if result.isCommitted { sessionDidChange.send() }
        return result
    }

    @discardableResult
    func changeWorkWakeDate(_ warning: WorkWakeWarning, isWorking: Bool, wakeMinutes: Int? = nil) -> MedicationMutationResult {
        do {
            var plan = try workWakeSchedule()
            guard plan.revision == warning.revision else {
                return failedMedicationMutation(operation: .workSchedule, detail: "Your schedule changed. Reopen the warning to review it.", sessionId: warning.sessionId)
            }
            plan.exceptions[warning.wakeDate] = WorkWakeException(isWorking: isWorking, wakeMinutes: wakeMinutes ?? plan.exceptions[warning.wakeDate]?.wakeMinutes)
            return saveWorkWakeSchedule(plan)
        } catch {
            return failedMedicationMutation(operation: .workSchedule, detail: "Work schedule could not be saved. Your dose record has not changed.", sessionId: warning.sessionId)
        }
    }

    /// Valid treatment-night time bounds for morning dose estimates (M2):
    /// 16:00 on `sessionDate` (2h grace before the 18:00 rollover) through the earlier of `now` or 14:00 the next day.
    func treatmentNightEstimateBounds(for sessionDate: String, now: Date? = nil) -> ClosedRange<Date> {
        let referenceNow = now ?? clock()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZoneProvider()
        let parts = sessionDate.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3,
           let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 16, minute: 0)),
           let nextDay = calendar.date(byAdding: .day, value: 1, to: start),
           let upperCap = calendar.date(bySettingHour: 14, minute: 0, second: 0, of: nextDay) {
            let upper = min(referenceNow, upperCap)
            if upper >= start {
                return start...upper
            }
            return upper...upper
        }
        let fallbackStart = referenceNow.addingTimeInterval(-20 * 3600)
        return fallbackStart...referenceNow
    }

    /// Explicitly record that no Dose 1 (no medication) was taken on a treatment night (M3).
    @discardableResult
    func reconcileDose1Skipped(
        sessionDate: String,
        reason: String? = nil,
        reasonNotes: String? = nil,
        missingForSessionId: String? = nil
    ) -> MedicationMutationResult {
        guard let identity = storage.medicationSessionIdentity(nil, sessionDate: sessionDate) else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "Select a specific medication session before reconciliation.", sessionId: nil)
        }
        guard missingForSessionId == nil || missingForSessionId == identity else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "The treatment night changed. Reload before reviewing.", sessionId: identity)
        }
        let metadata = morningDoseEventMetadata(
            eventType: .dose1Skipped, sessionDate: sessionDate,
            reason: reason, reasonNotes: reasonNotes
        )
        let result = recordMedicationMutation(storage.reconcileDoseEvent(
            eventType: .dose1Skipped,
            timestamp: clock(),
            sessionDate: sessionDate,
            sessionId: identity,
            metadata: metadata,
            onlyIfMorningOutcomeMissing: missingForSessionId != nil
        ))
        guard result.isCommitted else { return result }
        if result.receipt?.sessionId == activeSessionId || sessionDate == currentSessionKey {
            refreshForTimeChange()
        }
        sessionDidChange.send()
        return result
    }

    /// Record Dose 1 taken when the user does not remember the time (`time_precision = "unknown"`, M3).
    @discardableResult
    func reconcileDose1UnknownTime(
        sessionDate: String,
        amountMg: Int?,
        missingForSessionId: String? = nil,
        before second: Date? = nil
    ) -> MedicationMutationResult {
        guard let identity = storage.medicationSessionIdentity(nil, sessionDate: sessionDate) else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "Select a specific medication session before reconciliation.", sessionId: nil)
        }
        guard missingForSessionId == nil || missingForSessionId == identity else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "The treatment night changed. Reload before reviewing.", sessionId: identity)
        }
        let bounds = treatmentNightEstimateBounds(for: sessionDate)
        let anchorTime = storage.unknownDose1Anchor(sessionDate: sessionDate, before: second, bounds: bounds)
        let metadata = morningDoseEventMetadata(
            eventType: .dose1, sessionDate: sessionDate,
            amountMg: amountMg, amountSource: amountMg != nil ? "user_entered" : nil,
            timePrecision: "unknown"
        )
        let result = recordMedicationMutation(storage.reconcileDoseEvent(
            eventType: .dose1,
            timestamp: anchorTime,
            sessionDate: sessionDate,
            sessionId: identity,
            metadata: metadata,
            onlyIfMorningOutcomeMissing: missingForSessionId != nil
        ))
        guard result.isCommitted else { return result }
        if result.receipt?.sessionId == activeSessionId || sessionDate == currentSessionKey {
            refreshForTimeChange()
        }
        sessionDidChange.send()
        return result
    }

    /// Record Dose 2 taken when the user does not remember the time (`time_precision = "unknown"`, M3).
    @discardableResult
    func reconcileDose2UnknownTime(
        sessionDate: String,
        amountMg: Int?,
        reason: String? = nil,
        reasonNotes: String? = nil,
        missingForSessionId: String? = nil,
        expectedDose1Time: Date? = nil
    ) -> MedicationMutationResult {
        guard let identity = storage.medicationSessionIdentity(nil, sessionDate: sessionDate) else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "Select a specific medication session before reconciliation.", sessionId: nil)
        }
        guard missingForSessionId == nil || missingForSessionId == identity else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "The treatment night changed. Reload before reviewing.", sessionId: identity)
        }
        let bounds = treatmentNightEstimateBounds(for: sessionDate)
        let baseFirst = expectedDose1Time ?? fetchDoseLog(forSession: sessionDate)?.dose1Time ?? bounds.lowerBound
        let anchorTime = min(bounds.upperBound, max(baseFirst.addingTimeInterval(60), baseFirst.addingTimeInterval(Double(activeDoseTargetMinutes) * 60)))
        let metadata = morningDoseEventMetadata(
            eventType: .dose2, sessionDate: sessionDate,
            amountMg: amountMg, amountSource: amountMg != nil ? "user_entered" : nil,
            reason: reason, reasonNotes: reasonNotes,
            timePrecision: "unknown"
        )
        let result = recordMedicationMutation(storage.reconcileDoseEvent(
            eventType: .dose2,
            timestamp: anchorTime,
            sessionDate: sessionDate,
            sessionId: identity,
            metadata: metadata,
            expectedDose1Time: expectedDose1Time,
            onlyIfMorningOutcomeMissing: missingForSessionId != nil
        ))
        guard result.isCommitted else { return result }
        if result.receipt?.sessionId == activeSessionId || sessionDate == currentSessionKey {
            refreshForTimeChange()
        }
        sessionDidChange.send()
        return result
    }

    /// Resolve one explicitly selected historical session without reopening it.
    /// Does not schedule/cancel alarms; live-session actions use the coordinator.
    @discardableResult
    func recordHistoricalDose2Occurrence(
        sessionId: String,
        sessionDate: String,
        occurrenceTime: Date,
        confirmed: Bool,
        reason: String?,
        notes: String?,
        workWarning: WorkWakeWarning? = nil,
        wakeMethod: Dose2WakeKind? = nil
    ) -> MedicationMutationResult {
        let enteredAt = clock()
        guard confirmed, sessionId != activeSessionId else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "Confirm a historical occurrence, or resolve the active session from Tonight.", sessionId: sessionId)
        }
        let events = storage.fetchDoseEvents(sessionId: sessionId, sessionDate: sessionDate)
        let firstDoses = events.filter { $0.eventType == "dose1" }
        guard firstDoses.count == 1, let first = firstDoses.first,
              occurrenceTime >= first.timestamp, occurrenceTime <= enteredAt,
              !events.contains(where: { $0.eventType == "dose2" || $0.eventType == "extra_dose" }) else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "Reload this session. Dose 1 must be unambiguous, Dose 2 must be unrecorded, and its occurrence must be between Dose 1 and now.", sessionId: sessionId)
        }
        let timing = MedicationTiming.classify(dose1: first.timestamp, dose2: occurrenceTime)
        var metadata: [String: Any] = [
            "entry_mode": "retrospective", "recorded_at_utc": ISO8601DateFormatter().string(from: enteredAt),
            "source": "history_user_review", "surface": "session_detail",
            "is_early": timing == .early, "is_late": timing == .late,
            "occurrence_confirmed": true
        ]
        if let workWarning, let data = try? JSONEncoder().encode(workWarning), let json = try? JSONSerialization.jsonObject(with: data) {
            metadata["work_warning_acknowledgement"] = json
        }
        metadata["reason"] = reason
        metadata["reason_notes"] = notes
        guard let data = try? JSONSerialization.data(withJSONObject: metadata), let json = String(data: data, encoding: .utf8) else {
            return failedMedicationMutation(operation: .reconcileDoseState, detail: "The correction could not be encoded. No record changed.", sessionId: sessionId)
        }
        let result = recordMedicationMutation(storage.reconcileDoseEvent(
            eventType: .dose2, timestamp: occurrenceTime, sessionDate: sessionDate,
            sessionId: sessionId, metadata: json, expectedDose1Time: first.timestamp, onlyIfDose2Missing: true,
            workWarning: workWarning, wakeMethod: wakeMethod, recordedAt: enteredAt
        ))
        if result.isCommitted { sessionDidChange.send() }
        return result
    }

    /// Independent reported administration. Stable entry IDs make failed-write retries idempotent.
    func logMedicationEntry(
        entryID: String = UUID().uuidString,
        medicationId: String,
        doseMg: Int,
        takenAt: Date,
        notes: String? = nil,
        confirmedDuplicate: Bool = false,
        reviewedDuplicateTokens: Set<Data> = []
    ) throws -> DuplicateGuardResult {
        let recordedAt = clock()
        guard !entryID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              MedicationConfig.type(for: medicationId) != nil,
              doseMg > 0, doseMg <= Int(Int32.max),
              takenAt.timeIntervalSince1970.isFinite, recordedAt.timeIntervalSince1970.isFinite,
              takenAt <= recordedAt else { throw EventStorage.MedicationCaptureError.invalid }
        let entry = StoredMedicationEntry(id: entryID, sessionId: nil,
            sessionDate: computeSessionDate(for: takenAt), medicationId: medicationId,
            doseMg: doseMg, takenAtUTC: takenAt, doseUnit: "mg",
            formulation: persistedMedicationFormulation(for: medicationId),
            localOffsetMinutes: timeZoneProvider().secondsFromGMT(for: takenAt) / 60,
            notes: notes, confirmedDuplicate: confirmedDuplicate, createdAt: recordedAt)
        let result = try storage.commitMedicationCapture(entry, reviewedDuplicateTokens: reviewedDuplicateTokens)
        if !result.isDuplicate { sessionDidChange.send() }
        return result
    }

    internal func medicationDuplicateReview(medicationId: String, takenAt: Date) throws -> MedicationCaptureReview {
        guard MedicationConfig.type(for: medicationId) != nil, takenAt.timeIntervalSince1970.isFinite else {
            throw EventStorage.MedicationCaptureError.invalid
        }
        return try storage.medicationCaptureReview(medicationId: medicationId, takenAt: takenAt)
    }

    /// Check if a medication entry would be a duplicate.
    func checkDuplicateGuard(medicationId: String, takenAt: Date, sessionDate: String) -> DuplicateGuardResult {
        let guardMinutes = DoseCore.MedicationConfig.duplicateGuardMinutes

        let nearby = MedicationConfig.duplicateReviewIDs(for: medicationId).compactMap { id in
            storage.findRecentMedicationEntry(medicationId: id, sessionDate: sessionDate,
                                              withinMinutes: guardMinutes, ofTime: takenAt)
        }
        if let existing = nearby.min(by: {
            abs($0.takenAtUTC.timeIntervalSince(takenAt)) < abs($1.takenAtUTC.timeIntervalSince(takenAt))
        }) {
            let deltaSeconds = abs(takenAt.timeIntervalSince(existing.takenAtUTC))
            let minutesDelta = Int(deltaSeconds / 60)

            let entry = MedicationEntry(
                id: existing.id,
                sessionId: existing.sessionId,
                sessionDate: existing.sessionDate,
                medicationId: existing.medicationId,
                doseMg: existing.doseMg,
                takenAtUTC: existing.takenAtUTC,
                notes: existing.notes,
                confirmedDuplicate: existing.confirmedDuplicate,
                createdAt: existing.createdAt
            )

            return DuplicateGuardResult(isDuplicate: true, existingEntry: entry, minutesDelta: minutesDelta)
        }

        return .notDuplicate
    }

    /// Convenience: Check duplicate without needing to compute session date.
    func checkDuplicateMedication(medicationId: String, takenAt: Date) -> DuplicateGuardResult {
        let sessionDate = computeSessionDate(for: takenAt)
        return checkDuplicateGuard(medicationId: medicationId, takenAt: takenAt, sessionDate: sessionDate)
    }

    /// List medication entries for a session date.
    func listMedicationEntries(for sessionDate: String) -> [MedicationEntry] {
        storage.fetchMedicationEvents(sessionDate: sessionDate).map { stored in
            MedicationEntry(
                id: stored.id,
                sessionId: stored.sessionId,
                sessionDate: stored.sessionDate,
                medicationId: stored.medicationId,
                doseMg: stored.doseMg,
                takenAtUTC: stored.takenAtUTC,
                notes: stored.notes,
                confirmedDuplicate: stored.confirmedDuplicate,
                createdAt: stored.createdAt
            )
        }
    }

    /// List medication entries for current session.
    func listMedicationEntriesForCurrentSession() -> [MedicationEntry] {
        listMedicationEntries(for: currentSessionDateString())
    }

    /// Delete a medication entry.
    func deleteMedicationEntry(id: String) {
        storage.deleteMedicationEvent(id: id)
        sessionDidChange.send()
    }

    /// Save a medication supply snapshot for export and Studio tracking.
    func saveInventorySnapshot(
        medicationName: String,
        bottlesRemaining: Int,
        dosesRemaining: Int,
        estimatedDaysLeft: Int?,
        nextRefillDate: Date?,
        notes: String?
    ) {
        let snapshot = StoredInventorySnapshot(
            medicationName: medicationName.trimmingCharacters(in: .whitespacesAndNewlines),
            bottlesRemaining: max(0, bottlesRemaining),
            dosesRemaining: max(0, dosesRemaining),
            estimatedDaysLeft: estimatedDaysLeft.map { max(0, $0) },
            nextRefillDate: nextRefillDate,
            notes: notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        )

        storage.upsertInventorySnapshot(snapshot)
        sessionDidChange.send()
    }

    /// List inventory snapshots, newest first.
    func listInventorySnapshots(limit: Int = 500) -> [StoredInventorySnapshot] {
        storage.fetchInventorySnapshots(limit: limit)
    }

    /// Latest saved inventory snapshot.
    func latestInventorySnapshot() -> StoredInventorySnapshot? {
        storage.fetchLatestInventorySnapshot()
    }
}

private extension SessionRepository {
    func persistedMedicationFormulation(for medicationId: String) -> String {
        guard let medication = MedicationConfig.type(for: medicationId) else { return "ir" }
        switch medication.formulation {
        case .immediateRelease:
            return "ir"
        case .extendedRelease:
            return "xr"
        case .liquid:
            return "liquid"
        }
    }

    /// Compute session date for a given timestamp using the repository rollover boundary.
    func computeSessionDate(for date: Date) -> String {
        sessionKey(for: date, timeZone: timeZoneProvider(), rolloverHour: rolloverHour)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

/// Distinct source IDs prevent two ledgers from being mistaken for duplicate records.
enum MedicationHistoryRecord: Identifiable {
    case quick(StoredMedicationEntry)
    case preset(ConfirmedMedicationAdministration)
    var id: String {
        switch self {
        case .quick(let row): return "quick:" + row.id
        case .preset(let row): return "preset:" + row.id.uuidString
        }
    }
    var sortTime: Date {
        switch self {
        case .quick(let row): return row.takenAtUTC
        case .preset(let row): return row.occurredAt ?? row.recordedAt
        }
    }
    var searchText: String {
        switch self {
        case .quick(let row): return "\(MedicationConfig.type(for: row.medicationId)?.displayName ?? row.medicationId) \(row.medicationId) \(row.formulation)"
        case .preset(let row): return "\(row.preset.labelName) \(row.preset.ingredient) \(row.preset.releaseProfile.rawValue)"
        }
    }
}

@MainActor
extension SessionRepository {
    func medicationHistory() throws -> [MedicationHistoryRecord] {
        let quick = try storage.medicationCaptureRows().map(MedicationHistoryRecord.quick)
        let presets = try storage.medicationPresetExportSnapshot().administrations.map {
            MedicationHistoryRecord.preset(try MedicationPresetExportSnapshot.decodeAdministration($0))
        }
        return (quick + presets).sorted {
            $0.sortTime == $1.sortTime ? $0.id < $1.id : $0.sortTime > $1.sortTime
        }
    }
}
