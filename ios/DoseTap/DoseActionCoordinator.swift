import Foundation
import Combine
import DoseCore
import os.log
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
import AudioToolbox
#endif

private let coordinatorLog = Logger(subsystem: "com.dosetap.app", category: "DoseActionCoordinator")

// MARK: - Dose Action Coordinator
/// P0-4: Single entry point for all dose actions across every surface
/// (CompactDoseButton, FlicButtonService, URLRouter).
///
/// Centralises: validation → confirmation routing → persistence →
/// alarm scheduling → event logging → undo registration.
///
/// Surfaces call coordinator methods and handle the returned `ActionResult`:
///   .success        → update UI with feedback
///   .attentionRequired → dose committed, but a follow-up safety effect needs retry
///   .needsConfirm   → show confirmation dialog, then call again with override
///   .blocked        → show reason to user
///
@available(iOS 15.0, *)
@MainActor
final class DoseActionCoordinator: ObservableObject {

    // MARK: - Dependencies (injected by the app root)

    let core: DoseTapCore
    let alarmService: AlarmService
    let dateProvider: any DateProviding
    var eventLogger: EventLogger?
    var undoState: UndoStateManager?
    private var sessionRepoObserver: AnyCancellable?
    var sessionRepo: SessionRepository? {
        didSet { observeSessionChanges() }
    }
    var hapticObserver: ((FeedbackIntensity) -> Void)?
    private var pendingDose2Confirmation: Dose2Confirmation?

    struct DoseCompletionCleanupNotice: Equatable, Identifiable {
        enum Outcome: Equatable {
            case taken(eventName: String)
            case skipped
        }

        let id: UUID
        let sessionId: String
        let sessionDate: String
        let doseEventId: String?
        let outcome: Outcome
        let message: String
        var isRetrying: Bool = false

        var title: String {
            switch outcome {
            case .taken(let eventName):
                return "\(eventName) saved. Check dose reminders"
            case .skipped:
                return "Dose 2 skipped (not taken). Check dose reminders"
            }
        }
    }

    @Published private(set) var completionCleanupNotice: DoseCompletionCleanupNotice?
    private var pendingDose1Review: Dose1Review?
    private var dose1ReviewGeneration = 0
    private var dose1ReviewInFlight = false
    var hasPendingDose1Review: Bool { pendingDose1Review != nil || dose1ReviewInFlight }
    private(set) var savedDose1Review: (reviewId: UUID, sessionId: String, occurrence: Date, recordedAt: Date, undo: MedicationUndo?)?

    struct Dose1Review: Equatable, Identifiable {
        let id = UUID()
        fileprivate let sessionId: String?
        fileprivate let sessionDate: String
        fileprivate let generation: Int
        fileprivate let surface: RegistrationSurface
    }

    func prepareDose1Review(surface: RegistrationSurface = .tonightButton) -> Dose1Review? {
        guard !dose1ReviewInFlight, let repo = sessionRepo else { return nil }
        repo.refreshForTimeChange()
        guard repo.canStartOrdinaryDose1, !repo.isDose1TimeUnknown else { return nil }
        dose1ReviewGeneration += 1
        let review = Dose1Review(sessionId: repo.activeSessionId, sessionDate: repo.currentSessionKey,
            generation: dose1ReviewGeneration, surface: surface)
        pendingDose1Review = review
        return review
    }

    func isDose1ReviewActive(_ review: Dose1Review) -> Bool {
        pendingDose1Review == review
    }

    func cancelDose1Review(_ review: Dose1Review? = nil) {
        if review == nil || pendingDose1Review == review {
            pendingDose1Review = nil
            dose1ReviewGeneration += 1
        }
    }

    private var lastRestoreReviewGeneration = 0

    func reviewPredatesRestore(_ review: Dose1Review) -> Bool {
        review.generation <= lastRestoreReviewGeneration
    }

    func invalidateAfterRestore() {
        cancelDose1Review()
        lastRestoreReviewGeneration = dose1ReviewGeneration
        cancelDose2Confirmation()
        cancelExtraDoseConfirmation()
        completionCleanupNotice = nil
        savedDose1Review = nil
        undoState?.invalidateAfterRestore()
    }

    private func observeSessionChanges() {
        sessionRepoObserver?.cancel()
        sessionRepoObserver = sessionRepo?.sessionDidChange.sink { [weak self] _ in
            self?.pruneStaleCompletionCleanupNotice()
        }
    }

    private func completionNoticeMatchesCurrentState(
        sessionId: String,
        outcome: DoseCompletionCleanupNotice.Outcome,
        eventId: String?
    ) -> Bool {
        guard let repo = sessionRepo,
              !repo.lastStorageReadFailed,
              repo.activeSessionId == sessionId,
              repo.activeSessionEnd == nil,
              !repo.checkInCompleted else {
            return false
        }
        if let eventId,
           !repo.checkedActiveDoseEvents.contains(where: { $0.id == eventId }) {
            return false
        }
        switch outcome {
        case .taken:
            return repo.dose2Time != nil || repo.isDose2TimeUnknown
        case .skipped:
            return repo.dose2Skipped && repo.dose2Time == nil && !repo.isDose2TimeUnknown
        }
    }

    private func pruneStaleCompletionCleanupNotice() {
        guard let notice = completionCleanupNotice, let repo = sessionRepo else { return }
        guard !repo.lastStorageReadFailed else { return }
        if !completionNoticeMatchesCurrentState(
            sessionId: notice.sessionId,
            outcome: notice.outcome,
            eventId: notice.doseEventId
        ) {
            completionCleanupNotice = nil
        }
    }

    private func publishCompletionCleanupNotice(
        sessionId: String,
        sessionDate: String,
        doseEventId: String?,
        outcome: DoseCompletionCleanupNotice.Outcome,
        message: String
    ) {
        guard let repo = sessionRepo else { return }
        if !repo.lastStorageReadFailed,
           !completionNoticeMatchesCurrentState(sessionId: sessionId, outcome: outcome, eventId: doseEventId) {
            return
        }
        if repo.lastStorageReadFailed, repo.activeSessionId != sessionId {
            return
        }
        completionCleanupNotice = DoseCompletionCleanupNotice(
            id: UUID(),
            sessionId: sessionId,
            sessionDate: sessionDate,
            doseEventId: doseEventId,
            outcome: outcome,
            message: message,
            isRetrying: false
        )
    }

    private func clearCompletionCleanupNotice(forSessionId sessionId: String) {
        if completionCleanupNotice?.sessionId == sessionId {
            completionCleanupNotice = nil
        }
    }

    /// Retries verifying and cancelling Dose 2 reminders for a still-matching
    /// completed or skipped active session. Never replays a medication write
    /// and never cancels reminders on storage read failure or session change.
    func retryCompletionReminderCleanup() async -> ActionResult {
        guard let notice = completionCleanupNotice, !notice.isRetrying, let repo = sessionRepo else {
            return .blocked(reason: "No reminder cleanup is pending.")
        }
        let noticeID = notice.id
        completionCleanupNotice?.isRetrying = true

        repo.refreshForTimeChange()
        if repo.lastStorageReadFailed {
            if completionCleanupNotice?.id == noticeID {
                completionCleanupNotice?.isRetrying = false
            }
            return .attentionRequired(
                message: "Records could not be read, so reminders were not changed. Unlock your phone, reload Tonight, and retry."
            )
        }

        let expectedSessionId = notice.sessionId
        let expectedOutcome = notice.outcome
        let expectedEventId = notice.doseEventId
        guard completionNoticeMatchesCurrentState(
            sessionId: expectedSessionId,
            outcome: expectedOutcome,
            eventId: expectedEventId
        ) else {
            if completionCleanupNotice?.id == noticeID {
                completionCleanupNotice = nil
            }
            return .blocked(reason: "The session or dose outcome changed. Review Tonight before changing reminders.")
        }

        let reminders = await alarmService.completeDose2Reminders(
            sessionId: expectedSessionId,
            activeSessionId: { [weak self] in
                guard let self,
                      self.completionNoticeMatchesCurrentState(
                          sessionId: expectedSessionId,
                          outcome: expectedOutcome,
                          eventId: expectedEventId
                      ) else {
                    return nil
                }
                return expectedSessionId
            }
        )

        if repo.lastStorageReadFailed {
            if completionCleanupNotice?.id == noticeID {
                completionCleanupNotice?.isRetrying = false
            }
            return .attentionRequired(message: "Records could not be read while checking reminders. Reload Tonight and retry.")
        }

        guard completionNoticeMatchesCurrentState(
            sessionId: expectedSessionId,
            outcome: expectedOutcome,
            eventId: expectedEventId
        ) else {
            if completionCleanupNotice?.id == noticeID {
                completionCleanupNotice = nil
            }
            return .blocked(reason: "The session or dose outcome changed during reminder cleanup. Review Tonight.")
        }

        switch reminders {
        case .cancelled:
            if completionCleanupNotice?.id == noticeID {
                completionCleanupNotice = nil
            }
            switch expectedOutcome {
            case .taken(let eventName):
                return .success(message: "\(eventName) remains recorded. Dose reminders cancelled.")
            case .skipped:
                return .success(message: "Dose 2 remains skipped (not taken). Dose reminders cancelled.")
            }
        case .notApplicable:
            if completionCleanupNotice?.id == noticeID {
                completionCleanupNotice = nil
            }
            return .blocked(reason: "The session or dose outcome changed. Review Tonight before changing reminders.")
        case .unverified:
            let warning = reminders.warning ?? "Reminder cancellation could not be verified. Check DoseTap's alarm status in Settings."
            let message: String
            switch expectedOutcome {
            case .taken(let eventName):
                message = "\(eventName) recorded. \(warning) Do not log the dose again."
            case .skipped:
                message = "Dose 2 skipped (not taken). \(warning) Do not log a dose."
            }
            if completionCleanupNotice?.id == noticeID {
                completionCleanupNotice = DoseCompletionCleanupNotice(
                    id: noticeID,
                    sessionId: notice.sessionId,
                    sessionDate: notice.sessionDate,
                    doseEventId: notice.doseEventId,
                    outcome: notice.outcome,
                    message: message,
                    isRetrying: false
                )
            }
            return .attentionRequired(message: message)
        }
    }

    func prepareDose1ReviewForRetry(_ original: Dose1Review) -> Dose1Review? {
        guard !reviewPredatesRestore(original) else { return nil }
        guard let repo = sessionRepo else { return nil }
        repo.refreshForTimeChange()
        guard repo.canStartOrdinaryDose1, repo.activeSessionId == original.sessionId, repo.currentSessionKey == original.sessionDate else { return nil }
        return prepareDose1Review(surface: original.surface)
    }

    private func dose1ReviewMatches(_ review: Dose1Review) -> Bool {
        guard let repo = sessionRepo else { return false }
        repo.refreshForTimeChange()
        return review.generation == dose1ReviewGeneration && repo.activeSessionId == review.sessionId
            && repo.currentSessionKey == review.sessionDate && repo.canStartOrdinaryDose1 && !repo.isDose1TimeUnknown
    }

    func confirmDose1(_ review: Dose1Review, occurrence: Date? = nil, targetMinutes: Int, reminderEnabled: Bool = true,
                      remember: Bool = false) async -> ActionResult {
        guard pendingDose1Review == review, dose1ReviewMatches(review) else {
            return .blocked(reason: "This Dose 1 review expired. Cancel and review the current night again.")
        }
        pendingDose1Review = nil
        dose1ReviewInFlight = true
        defer { dose1ReviewInFlight = false }
        let now = dateProvider.now()
        let taken = occurrence ?? now
        guard UserSettingsManager.shared.validTargetOptions.contains(targetMinutes),
              taken.timeIntervalSince1970.isFinite, taken <= now,
              sessionRepo?.dose1OccurrenceIsInCurrentNight(taken) == true else {
            return .blocked(reason: "Choose a time in the current session, no later than now, and an available reminder interval. Use History for a time before the prep or missed-check-in boundary.")
        }
        return await commitDose1(surface: review.surface, occurrence: taken, recordedAt: now,
            targetMinutes: targetMinutes, reminderEnabled: reminderEnabled, remember: remember, review: review)
    }

    func retryDose1Alarm(sessionId: String, dose1: Date, targetMinutes: Int, reminderEnabled: Bool = true) async -> ActionResult {
        guard UserSettingsManager.shared.validTargetOptions.contains(targetMinutes),
              dose1AlarmStillApplies(sessionId: sessionId, dose1: dose1),
              !reminderEnabled || sessionRepo?.dose1TimeForReminders != nil else {
            return .blocked(reason: "The dose or session changed. Review tonight before changing its alarm.")
        }
        if !reminderEnabled { return await disableDose1Reminders(sessionId: sessionId, dose1: dose1) }
        guard alarmService.allowDose2Reminders() else {
            return .attentionRequired(message: "Dose 1 is recorded. Could not save your alarm choice. Retry the alarm check.")
        }
        let wake = await alarmService.scheduleDose2Alarm(at: dose1.addingTimeInterval(Double(targetMinutes) * 60), dose1Time: dose1)
        if let interruption = await checkAlarmRetry(sessionId: sessionId, dose1: dose1) { return interruption }
        let reminders = await alarmService.scheduleDose2Reminders(dose1Time: dose1)
        if let interruption = await checkAlarmRetry(sessionId: sessionId, dose1: dose1) { return interruption }
        let failures = [wake, reminders].compactMap(\.failure)
        if !failures.isEmpty { return .attentionRequired(message: failures.map(\.userMessage).joined(separator: " ")) }
        guard alarmService.alarmScheduled else { return .attentionRequired(message: "Dose 1 is recorded. The Dose 2 alarm is not enabled or no future alarm is scheduled.") }
        return .success(message: "Dose 2 alarm scheduled. Dose 1 was not changed.")
    }

    /// A change to unknown precision can leave the same timestamp in the snapshot.
    /// Verify the event again after each scheduling operation and remove stale alarms.
    private func checkAlarmRetry(sessionId: String, dose1: Date) async -> ActionResult? {
        guard let repo = sessionRepo, dose1AlarmStillApplies(sessionId: sessionId, dose1: dose1) else {
            return .blocked(reason: "The dose or session changed during alarm setup.")
        }
        guard repo.dose1TimeForReminders == nil else { return nil }
        let cleanup = await alarmService.completeDose2Reminders(sessionId: sessionId, activeSessionId: { repo.activeSessionId })
        if let warning = cleanup.warning { return .attentionRequired(message: warning) }
        return .blocked(reason: "Review the Dose 1 time before scheduling reminders.")
    }

    /// Directly undoes a just-recorded Dose 1 while the review sheet is still open,
    /// even if the background snackbar countdown elapsed while reading the alarm status (N4).
    func undoRecentDose1(_ target: MedicationUndo) async -> ActionResult {
        guard target.kind == .dose1, let repo = sessionRepo else {
            return .blocked(reason: "The session changed. Use History to edit tonight's doses.")
        }
        let mutation = repo.undoMedication(target)
        guard mutation.isCommitted else {
            return retryResult(mutation, action: "Undo Dose 1")
        }
        alarmService.cancelAllAlarms()
        alarmService.clearDose2AlarmState()
        playHaptic(.action)
        guard await alarmService.verifyDose1UndoCancellation() else {
            return .attentionRequired(message: "Dose 1 undone. A reminder may still sound. Check the alarm in Tonight.")
        }
        return .success(message: "Dose 1 undone and reminders cancelled.")
    }

    private func disableDose1Reminders(sessionId: String, dose1: Date) async -> ActionResult {
        let result = await alarmService.disableDose2Reminders(sessionId: sessionId, activeSessionId: { self.sessionRepo?.activeSessionId })
        guard dose1AlarmStillApplies(sessionId: sessionId, dose1: dose1),
              alarmService.dose2RemindersDisabled(sessionId: sessionId) else {
            return .attentionRequired(message: "Dose 1 is saved. The session or reminder choice changed; review its status.")
        }
        if result == .cancelled { return .success(message: "Dose 1 is saved. No Dose 2 alarm or reminders for this session.") }
        return .attentionRequired(message: "Dose 1 is saved. No alarm was selected, but cancellation could not be verified. Retry turning off reminders.")
    }

    private func dose1AlarmStillApplies(sessionId: String, dose1: Date) -> Bool {
        guard let repo = sessionRepo else { return false }
        repo.refreshForTimeChange()
        return !repo.lastStorageReadFailed && repo.activeSessionId == sessionId && repo.dose1Time.map { abs($0.timeIntervalSince(dose1)) < 0.001 } == true
            && repo.dose2Time == nil && !repo.dose2Skipped && !repo.checkInCompleted && repo.finalWakeForDose1 == nil
    }

    // MARK: - Result Types

    enum ActionResult: Equatable {
        case success(message: String)
        case attentionRequired(message: String)
        case retryRequired(message: String)
        case needsConfirm(ConfirmationType)
        case blocked(reason: String)
    }

    enum ConfirmationType: Equatable {
        case dose1Record(Dose1Review)
        case dose2Record(Dose2Confirmation)
        /// Window not open yet - tell user how many minutes remain
        case workWake(WorkWakeWarning)
        case earlyDose(minutesRemaining: Int)
        /// A reported occurrence is outside the configured timing window.
        case outsideWindowOccurrence
        /// Dose 2 was skipped; user wants to un-skip
        case afterSkip
        /// Dose 2 already recorded; this would be a 3rd+ dose
        case extraDose
        /// External surface (deep link / Flic) asked to skip Dose 2; require explicit review
        case skipDose(surface: RegistrationSurface)
    }

    enum DoseOverride: Equatable {
        case none
        case earlyConfirmed
        case extraDoseConfirmed
    }

    /// A one-use intent challenge, never a saved dose or an alarm timestamp.
    struct Dose2Confirmation: Equatable, Identifiable {
        let id = UUID()
        fileprivate let sessionId: String
        let dose1Time: Date
        fileprivate let override: DoseOverride
        let workWarning: WorkWakeWarning?
        fileprivate let reason: String?
        fileprivate let reasonNotes: String?
        fileprivate let surface: RegistrationSurface
    }

    // MARK: - Init

    init(
        core: DoseTapCore,
        alarmService: AlarmService,
        dateProvider: any DateProviding = SystemDateProvider(),
        eventLogger: EventLogger? = nil,
        undoState: UndoStateManager? = nil,
        sessionRepo: SessionRepository? = nil
    ) {
        self.core = core
        self.alarmService = alarmService
        self.dateProvider = dateProvider
        self.eventLogger = eventLogger
        self.undoState = undoState
        self.sessionRepo = sessionRepo
        observeSessionChanges()
    }

    // MARK: - Record Dose 1

    func takeDose1(surface: RegistrationSurface = .tonightButton) async -> ActionResult {
        guard let review = prepareDose1Review(surface: surface) else {
            return .blocked(reason: "Dose 1 cannot be started here. Review the current session.")
        }
        return .needsConfirm(.dose1Record(review))
    }

    private func commitDose1(surface: RegistrationSurface, occurrence: Date? = nil, recordedAt: Date? = nil,
                             targetMinutes: Int? = nil, reminderEnabled: Bool = true, remember: Bool = false, review: Dose1Review? = nil) async -> ActionResult {
        let sig = DoseSignpost.begin(.takeDose1)
        defer { DoseSignpost.end(.takeDose1, sig) }

        guard let sessionRepo else {
            return .blocked(reason: "Session store unavailable")
        }

        let decisionTime = occurrence ?? dateProvider.now()
        switch DoseRegistrationPolicy.evaluateDose1(
            input: registrationInput(surface: surface, at: decisionTime),
            at: decisionTime
        ) {
        case .allowed:
            break
        case .requiresConfirmation(let type):
            return .needsConfirm(mapConfirmation(type))
        case .blocked(let reason):
            return .blocked(reason: reason)
        }

        let diagnosticActionId = UUID().uuidString
        let diagnosticSessionId = sessionRepo.currentSessionIdString()
        await DiagnosticLogger.shared.logDoseAction(
            .doseActionAttempted,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: "dose1",
            surface: surface.rawValue
        )
        if let review, !dose1ReviewMatches(review) {
            return .blocked(reason: "The session changed. Review Dose 1 again before saving.")
        }
        var metadata: String?
        if let recordedAt, let targetMinutes {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var values: [String: Any] = ["source": surface.rawValue,
                "recorded_at_utc": formatter.string(from: recordedAt), "dose2_reminder_enabled": reminderEnabled]
            if reminderEnabled { values["reminder_interval_minutes"] = targetMinutes }
            guard let data = try? JSONSerialization.data(withJSONObject: values, options: .sortedKeys) else {
                return .blocked(reason: "Dose details could not be prepared. Review and retry.")
            }
            metadata = String(decoding: data, as: UTF8.self)
        }
        let undoRegistration = undoState?.registrationID
        let mutationResult = sessionRepo.setDose1Time(decisionTime, metadata: metadata, reviewedAlarmChoice: true)
        if mutationResult.isCommitted, let review, let sessionId = sessionRepo.activeSessionId {
            savedDose1Review = (review.id, sessionId, decisionTime, recordedAt ?? decisionTime,
                sessionRepo.medicationUndo.flatMap { $0.eventID == mutationResult.receipt?.eventID ? $0 : nil })
        }
        if mutationResult.isCommitted && !sessionRepo.lastStorageReadFailed {
            // The SQLite marker remains retryable if the process ends during handoff.
            do { try alarmService.adoptReviewedAlarmChoice(from: sessionRepo) }
            catch { coordinatorLog.error("Initial alarm handoff needs reconciliation") }
        }
        await logDoseMutationResult(
            mutationResult,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: "dose1",
            surface: surface
        )
        guard mutationResult.isCommitted else {
            return retryResult(
                mutationResult,
                action: "Dose 1"
            )
        }

        guard let committedSession = mutationResult.receipt?.sessionId,
              dose1AlarmStillApplies(sessionId: committedSession, dose1: decisionTime) else {
            return .attentionRequired(message: "Dose 1 was logged. The session changed before alarm setup; review tonight.")
        }
        // Event log
        eventLogger?.logEvent(
            name: "Dose 1", color: .green,
            cooldownSeconds: 3600 * 8, persist: false
        )

        // Undo
        undoState?.register(.takeDose1(at: decisionTime), receipt: mutationResult.receipt, in: sessionRepo, expected: undoRegistration)

        // Confirm the saved medication independently of the reminder choice.
        playHaptic(.dose)
        playConfirmationSound()
        coordinatorLog.info("Dose 1 logged via coordinator from \(surface.rawValue, privacy: .private)")

        // Schedule alarms
        let selectedTarget = targetMinutes ?? UserSettingsManager.shared.targetIntervalMinutes
        let target = UserSettingsManager.shared.validTargetOptions.contains(selectedTarget) ? selectedTarget : 165
        if remember {
            UserSettingsManager.shared.dose2ReminderEnabled = reminderEnabled
            if reminderEnabled { UserSettingsManager.shared.targetIntervalMinutes = target }
        }
        let report = await alarmService.reconcileSession(sessionRepo, reason: .manualRetry)
        guard dose1AlarmStillApplies(sessionId: committedSession, dose1: decisionTime) else {
            return .attentionRequired(message: "Dose 1 was logged. The session changed during alarm setup; review tonight.")
        }
        let schedulingFailures = [report.wakeResult, report.reminderResult].compactMap(\.failure)
        if !reminderEnabled && schedulingFailures.isEmpty {
            return .success(message: "Dose 1 is saved. No Dose 2 alarm or reminders for this session.")
        }
        if !schedulingFailures.isEmpty {
            let messages = Array(Set(schedulingFailures.map(\.userMessage))).sorted()
            coordinatorLog.error("Dose 1 committed, but notification scheduling needs retry")
            return .attentionRequired(
                message: "Dose 1 was logged. \(messages.joined(separator: " "))"
            )
        }
        guard alarmService.alarmScheduled else {
            return .attentionRequired(message: "Dose 1 is recorded. No future Dose 2 wake alarm is scheduled. Review the reminder in Tonight.")
        }
        return .success(message: "✓ Dose 1 logged")
    }

    // MARK: - Record Dose 2

    /// Historical writes are not live-dose commands. Only a matching active
    /// night's existing alarm state is reconciled after the record commits.
    func correctMorningDoseOrder(review: HistoryRecordSnapshot, firstTime: Date?, outsideWindowConfirmed: Bool,
                                 secondTime: Date? = nil,
                                 surface: String = "morning_check_in",
                                 source: String = "morning_reconciliation") async -> ActionResult {
        guard let repo = sessionRepo else { return .blocked(reason: "Session store unavailable.") }
        let result = repo.correctMorningDoseOrder(review: review, firstTime: firstTime,
                                                  outsideWindowConfirmed: outsideWindowConfirmed,
                                                  secondTime: secondTime, surface: surface, source: source)
        guard result.isCommitted else { return .retryRequired(message: result.failure?.userMessage ?? "The correction could not be saved.") }
        if repo.activeSessionId == review.sessionId {
            cancelDose2Confirmation()
            guard repo.verifyMedicationForAction(), repo.activeSessionId == review.sessionId else {
                return .attentionRequired(message: "Correction saved. Reload Tonight to verify your reminders.")
            }
            if let wake = repo.finalWakeForDose1 {
                return await reconcileEditedWake(wake, review: review, in: repo, saved: "Dose correction saved")
            }
            let cleanup = await alarmService.completeDose2Reminders(sessionId: review.sessionId, activeSessionId: { repo.activeSessionId })
            guard cleanup != .notApplicable, repo.activeSessionId == review.sessionId else {
                return .attentionRequired(message: "Correction saved. Reload Tonight to verify your reminders.")
            }
            if let warning = cleanup.warning {
                let message = "Dose correction saved. " + warning + " Do not log the dose again."
                if repo.dose2Time != nil || repo.isDose2TimeUnknown {
                    let eventId = repo.checkedActiveDoseEvents.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2 }?.id
                    publishCompletionCleanupNotice(
                        sessionId: review.sessionId,
                        sessionDate: review.sessionDate,
                        doseEventId: eventId,
                        outcome: .taken(eventName: "Dose 2"),
                        message: message
                    )
                }
                return .attentionRequired(message: message)
            }
            clearCompletionCleanupNotice(forSessionId: review.sessionId)
        }
        return .success(message: "Dose correction saved.")
    }

    /// Saves a unified night dose edit plan (edit/move/swap/skip Dose 1 & Dose 2 atomically)
    /// and reconciles active-session reminders if the edited night is currently active.
    func saveNightDoseEditPlan(_ plan: NightDoseEditPlan, review: HistoryRecordSnapshot,
                               surface: String, source: String) async -> ActionResult {
        guard let repo = sessionRepo else { return .blocked(reason: "Session store unavailable.") }
        let wasActive = repo.activeSessionId == review.sessionId
        let result = repo.saveNightDoseEditPlan(plan, review: review, surface: surface, source: source)
        guard result.isCommitted else {
            return .retryRequired(message: result.failure?.detail ?? "The dose changes could not be saved.")
        }
        guard wasActive else { return .success(message: "Dose changes saved.") }
        guard repo.verifyMedicationForAction(), repo.activeSessionId == review.sessionId else {
            return .attentionRequired(message: "Changes saved. Reload Tonight to verify your reminders.")
        }
        cancelDose2Confirmation()
        // Tie cancellation proof or retry to this exact wake, including edits
        // which also record or skip Dose 2.
        if let wake = repo.finalWakeForDose1 {
            return await reconcileEditedWake(wake, review: review, in: repo, saved: "Dose changes saved")
        }
        if repo.dose2Time != nil || repo.dose2Skipped || repo.dose1TimeForReminders == nil {
            let cleanup = await alarmService.completeDose2Reminders(sessionId: review.sessionId, activeSessionId: { repo.activeSessionId })
            guard cleanup != .notApplicable, repo.activeSessionId == review.sessionId else {
                return .attentionRequired(message: "Changes saved. Reload Tonight to verify your reminders.")
            }
            if let warning = cleanup.warning {
                if repo.dose2Time != nil || repo.isDose2TimeUnknown {
                    let message = "Dose changes saved. \(warning) Do not log the dose again."
                    let eventId = repo.checkedActiveDoseEvents.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2 }?.id
                    publishCompletionCleanupNotice(
                        sessionId: review.sessionId,
                        sessionDate: review.sessionDate,
                        doseEventId: eventId,
                        outcome: .taken(eventName: "Dose 2"),
                        message: message
                    )
                    return .attentionRequired(message: message)
                }
                if repo.dose2Skipped {
                    let message = "Dose 2 skipped (not taken). \(warning) Do not log a dose."
                    let eventId = repo.checkedActiveDoseEvents.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2Skipped }?.id
                    publishCompletionCleanupNotice(
                        sessionId: review.sessionId,
                        sessionDate: review.sessionDate,
                        doseEventId: eventId,
                        outcome: .skipped,
                        message: message
                    )
                    return .attentionRequired(message: message)
                }
                return .attentionRequired(message: "Dose changes saved. " + warning)
            }
            clearCompletionCleanupNotice(forSessionId: review.sessionId)
            if case .takenUnknownTime = plan.dose1, plan.dose2 == .unrecorded {
                return .attentionRequired(message: "Dose changes saved. Without a Dose 1 time, Dose 2 reminders cannot be scheduled.")
            }
            return .success(message: "Dose changes saved.")
        }
        return await reconcileEditedDose1(review, in: repo, saved: "Dose changes saved")
    }

    func saveHistorySleepEvent(id: String, eventType: String, timestamp: Date, notes: String,
                               review: HistoryRecordSnapshot, original: StoredSleepEvent?,
                               remove: Bool, confirmed: Bool) async -> ActionResult {
        guard let repo = sessionRepo else { return .blocked(reason: "Session store unavailable") }
        let activeWakeEdit = review.sessionId == repo.activeSessionId
            && EventType.editsFinalWake(eventType, replacing: original?.eventType)
        let previous = repo.finalWakeForDose1
        let result = repo.applyHistorySleepEvent(id: id, eventType: eventType, timestamp: timestamp,
            notes: notes, review: review, original: original, remove: remove, confirmed: confirmed)
        guard result.isCommitted else { return .retryRequired(message: result.failure?.detail ?? "History was not saved.") }
        let saved = ActionResult.success(message: "History event saved")
        guard activeWakeEdit else { return saved }
        let check = ActionResult.attentionRequired(message: "History saved. Check Dose 2 reminders in Tonight.")
        guard repo.activeSessionId == review.sessionId, !repo.lastStorageReadFailed else { return check }
        // Correcting a wake must never create a new alarm or change a reminder choice.
        guard let wake = repo.finalWakeForDose1 else { return previous == nil ? saved : check }
        cancelDose2Confirmation()
        let cleanup = await alarmService.completeFinalWake(in: repo, sessionId: review.sessionId, wakeTime: wake)
        switch cleanup {
        case .cancelled: return saved
        case .unverified: return .attentionRequired(message: AlarmService.finalWakeWarning)
        case .notApplicable: return check
        }
    }

    func saveHistoryDoseChange(_ change: HistoryDoseChange, review: HistoryRecordSnapshot,
                               confirmed: Bool, warningConfirmed: Bool) async -> ActionResult {
        guard let repo = sessionRepo else { return .blocked(reason: "Session store unavailable") }
        let wasActive = repo.activeSessionId == review.sessionId
        let result = repo.applyHistoryDoseChange(change, review: review, confirmed: confirmed, warningConfirmed: warningConfirmed)
        guard result.isCommitted else { return .retryRequired(message: result.failure?.detail ?? "History was not saved.") }
        guard wasActive else { return .success(message: "History record saved") }
        guard repo.verifyMedicationForAction(), repo.activeSessionId == review.sessionId else {
            return .attentionRequired(message: "Changes saved. Reload Tonight to verify your reminders.")
        }
        cancelDose2Confirmation()
        if let wake = repo.finalWakeForDose1 {
            return await reconcileEditedWake(wake, review: review, in: repo, saved: "History saved")
        }
        guard repo.dose1TimeForReminders != nil, repo.dose2Time == nil, !repo.dose2Skipped else {
            let cleanup = await alarmService.completeDose2Reminders(sessionId: review.sessionId, activeSessionId: { repo.activeSessionId })
            guard repo.activeSessionId == review.sessionId, cleanup == .cancelled else {
                let warning = cleanup.warning ?? "Reload Tonight to verify your reminders."
                return .attentionRequired(message: "History saved. \(warning)")
            }
            clearCompletionCleanupNotice(forSessionId: review.sessionId)
            return .success(message: "History record saved")
        }
        return await reconcileEditedDose1(review, in: repo, saved: "History saved")
    }

    private func reconcileEditedWake(_ wake: Date, review: HistoryRecordSnapshot,
                                     in repo: SessionRepository, saved: String) async -> ActionResult {
        switch await alarmService.completeFinalWake(in: repo, sessionId: review.sessionId, wakeTime: wake) {
        case .cancelled:
            clearCompletionCleanupNotice(forSessionId: review.sessionId)
            if repo.isDose1TimeUnknown, repo.dose2Time == nil, !repo.dose2Skipped {
                return .attentionRequired(message: "\(saved). Without a Dose 1 time, Dose 2 reminders cannot be scheduled.")
            }
            return .success(message: "\(saved). Final wake recorded. Dose 2 reminders stopped.")
        case .unverified: return .attentionRequired(message: AlarmService.finalWakeWarning)
        case .notApplicable: return .attentionRequired(message: "\(saved). Reload Tonight to verify your reminders.")
        }
    }

    private func reconcileEditedDose1(_ review: HistoryRecordSnapshot, in repo: SessionRepository, saved: String) async -> ActionResult {
        let warning = ActionResult.attentionRequired(message: "\(saved). Reload Tonight to verify your reminders.")
        guard repo.verifyMedicationForAction(), repo.activeSessionId == review.sessionId,
              let first = repo.dose1TimeForReminders else { return warning }
        guard repo.finalWakeForDose1 == nil else { return warning }
        if alarmService.dose2RemindersDisabled(sessionId: review.sessionId) {
            return await disableDose1Reminders(sessionId: review.sessionId, dose1: first)
        }
        let revision = repo.checkedActiveDoseEvents
        guard let target = alarmService.stageEditedDose1Alarm(review, in: repo) else { return warning }
        let report = await alarmService.reconcileSession(repo, reason: .manualRetry)
        guard repo.verifyMedicationForAction(), repo.activeSessionId == review.sessionId,
              repo.checkedActiveDoseEvents == revision, repo.dose1TimeForReminders == first,
              repo.dose2Time == nil, !repo.dose2Skipped else { return warning }
        let failures = [report.wakeResult, report.reminderResult].compactMap { $0.failure?.userMessage }
        if !failures.isEmpty { return .attentionRequired(message: "\(saved). \(failures.joined(separator: " "))") }
        if target <= dateProvider.now() {
            return .attentionRequired(message: "\(saved). The original alarm time is past and was not replayed.")
        }
        return .success(message: "\(saved) and remaining reminders updated.")
    }

    // Snooze spans a ledger write and a verified alarm change. A second command
    // must not consume its receipt or snapshot a half-finished transition.
    private var changingSnooze = false

    func reconcileActiveSessionRemindersAfterUndo(sessionId: String? = nil, target: MedicationUndo? = nil,
                                                   priorAlarm: AlarmService.OutcomeReminder? = nil) async -> ActionResult {
        guard let repo = sessionRepo, let target, sessionId == target.sessionId, let priorAlarm else {
            return .attentionRequired(message: "Undo saved. The prior alarm is unverified or already past. Check Tonight.")
        }
        changingSnooze = true
        defer { changingSnooze = false }
        if let warning = await alarmService.restoreOutcomeReminder(priorAlarm, for: target, in: repo) {
            return .attentionRequired(message: "Undo saved. \(warning)")
        }
        return .success(message: "Undo saved")
    }

    /// Tonight can show the advisory in the same review as the explicit record button.
    /// Other surfaces retain their independent work-warning response.
    func reviewDose2OnTonight() async -> ActionResult {
        sessionRepo?.refreshForTimeChange()
        return await evaluateDose2(override: .none, acknowledgedWorkWarning: nil, reason: nil,
                                   reasonNotes: nil, surface: .tonightButton, explicitlyConfirmed: false,
                                   inlineWorkNotice: true)
    }

    func takeDose2(
        override: DoseOverride = .none,
        acknowledgedWorkWarning: WorkWakeWarning? = nil,
        reason: String? = nil,
        reasonNotes: String? = nil,
        surface: RegistrationSurface = .tonightButton,
        wakeMethod: Dose2WakeKind? = nil
    ) async -> ActionResult {
        // Bind the challenge to canonical persisted precision, not the
        // sub-millisecond Date still in memory immediately after Dose 1.
        sessionRepo?.refreshForTimeChange()
        return await evaluateDose2(
            override: override, acknowledgedWorkWarning: acknowledgedWorkWarning,
            reason: reason, reasonNotes: reasonNotes, surface: surface,
            explicitlyConfirmed: false, wakeMethod: wakeMethod
        )
    }

    /// A single-use review for a reported exception, never permission to take a dose.
    struct BedtimeDose2Review: Identifiable, Equatable {
        let id = UUID()
        let sessionId: String
        let sessionDate: String
        let dose1Time: Date
        let openedAt: Date
        let initialEarlier: Date?
        let initialWake: Dose2WakeKind
        let wasSkipped: Bool
        let skipOnly: Bool
        fileprivate let surface: RegistrationSurface
        fileprivate let events: [StoredDoseEvent]
        fileprivate let generation: UInt
        fileprivate let schedule: WorkWakeSchedule?
        fileprivate let target: Int

        func warning(at occurrence: Date) -> WorkWakeWarning? {
            schedule?.warning(sessionId: sessionId, sessionDate: sessionDate, dose1: dose1Time,
                              now: occurrence, doseTargetMinutes: target, retrospective: true)
        }
    }

    private var pendingBedtimeReview: BedtimeDose2Review?

    func prepareBedtimeDose2Review(skipOnly: Bool = false, surface: RegistrationSurface = .tonightButton) -> BedtimeDose2Review? {
        guard let repo = sessionRepo else { return nil }
        repo.refreshForTimeChange()
        let now = dateProvider.now()
        guard let id = repo.activeSessionId, let date = repo.activeSessionDate,
              let first = repo.dose1TimeForReminders, first < now,
              repo.activeSessionEnd == nil, repo.wakeFinalTime == nil, !repo.checkInCompleted,
              repo.dose2Time == nil, !skipOnly || !repo.dose2Skipped else { return nil }
        let events = repo.fetchDoseEventsForActiveSession()
        guard !events.isEmpty else { return nil }
        let timing = MedicationTiming.classify(dose1: first, dose2: now)
        guard skipOnly || repo.dose2Skipped || timing == .early || timing == .late else { return nil }
        let review = BedtimeDose2Review(
            sessionId: id, sessionDate: date, dose1Time: first, openedAt: now,
            initialEarlier: nil, initialWake: .unknown, wasSkipped: repo.dose2Skipped, skipOnly: skipOnly, surface: surface,
            events: events, generation: repo.dataResetGeneration,
            schedule: skipOnly ? nil : try? repo.workWakeSchedule(), target: repo.activeDoseTargetMinutes)
        pendingBedtimeReview = review
        pendingDose2Confirmation = nil
        return review
    }

    func isBedtimeReviewActive(_ review: BedtimeDose2Review) -> Bool {
        pendingBedtimeReview == review
    }

    func cancelBedtimeDose2Review(_ review: BedtimeDose2Review) {
        if pendingBedtimeReview == review { pendingBedtimeReview = nil }
    }

    private func consumeBedtimeReview(_ review: BedtimeDose2Review) -> Bool {
        guard pendingBedtimeReview == review, let repo = sessionRepo else { return false }
        pendingBedtimeReview = nil
        repo.refreshForTimeChange()
        return repo.dataResetGeneration == review.generation &&
            repo.activeSessionId == review.sessionId && repo.activeSessionDate == review.sessionDate &&
            repo.dose1TimeForReminders == review.dose1Time && repo.activeSessionEnd == nil &&
            repo.wakeFinalTime == nil && !repo.checkInCompleted && repo.dose2Time == nil &&
            repo.dose2Skipped == review.wasSkipped && repo.fetchDoseEventsForActiveSession() == review.events
    }

    func markBedtimeDose2Missed(_ review: BedtimeDose2Review) async -> ActionResult {
        guard consumeBedtimeReview(review), !review.wasSkipped else {
            return .blocked(reason: "This review expired. Reopen Tonight to check the current record.")
        }
        return await skipDose(surface: review.surface)
    }

    func confirmBedtimeDose2(_ review: BedtimeDose2Review, occurrence: Date? = nil,
                             wakeMethod: Dose2WakeKind? = nil, warning: WorkWakeWarning? = nil) async -> ActionResult {
        guard consumeBedtimeReview(review), !review.skipOnly, let repo = sessionRepo else {
            return .blocked(reason: "This review expired. Reopen Tonight to check the current record.")
        }
        let now = dateProvider.now()
        let actual = occurrence ?? now
        guard actual.timeIntervalSince1970.isFinite, actual > review.dose1Time, actual <= now else {
            return .blocked(reason: "Choose a time after Dose 1 and no later than now.")
        }
        guard MedicationTiming.classify(dose1: review.dose1Time, dose2: now)
                == MedicationTiming.classify(dose1: review.dose1Time, dose2: review.openedAt) else {
            return .blocked(reason: "The window changed. Reopen Tonight to check the timing.")
        }
        guard let schedule = try? repo.workWakeSchedule(), review.schedule != nil,
              review.warning(at: actual) == warning,
              schedule.warning(sessionId: review.sessionId, sessionDate: review.sessionDate,
                               dose1: review.dose1Time, now: actual, doseTargetMinutes: repo.activeDoseTargetMinutes,
                               retrospective: true) == warning else {
            return .blocked(reason: "Your work schedule needs review. Reopen Tonight before recording.")
        }
        return await recordOccurrence(at: actual, decisionTime: now, warningConfirmed: true,
                                      acknowledgedWorkWarning: warning, surface: review.surface, wakeMethod: wakeMethod)
    }

    func isDose2ConfirmationActive(_ confirmation: Dose2Confirmation) -> Bool {
        pendingDose2Confirmation == confirmation
    }

    func cancelDose2Confirmation(_ confirmation: Dose2Confirmation? = nil) {
        if confirmation == nil { pendingBedtimeReview = nil }
        if confirmation == nil || pendingDose2Confirmation == confirmation {
            pendingDose2Confirmation = nil
        }
    }

    /// Transfers an active in-window confirmation to the three-second hold review
    /// when the user picks an outside-window earlier time. Consumes ordinary consent.
    func transitionToOutsideWindowReview(
        from confirmation: Dose2Confirmation,
        occurrence: Date,
        wakeMethod: Dose2WakeKind = .unknown
    ) -> BedtimeDose2Review? {
        guard pendingDose2Confirmation == confirmation, let repo = sessionRepo else { return nil }
        repo.refreshForTimeChange()
        let now = dateProvider.now()
        guard !repo.lastStorageReadFailed, !repo.isDose1TimeUnknown,
              let id = repo.activeSessionId, id == confirmation.sessionId,
              let date = repo.activeSessionDate,
              let first = repo.dose1TimeForReminders, first == confirmation.dose1Time,
              repo.activeSessionEnd == nil, repo.wakeFinalTime == nil, !repo.checkInCompleted,
              repo.dose2Time == nil, !repo.dose2Skipped else {
            pendingDose2Confirmation = nil
            return nil
        }
        guard occurrence.timeIntervalSince1970.isFinite,
              occurrence > first,
              occurrence <= now else {
            return nil
        }
        let timing = MedicationTiming.classify(dose1: first, dose2: occurrence)
        guard timing == .early || timing == .late else { return nil }
        let events = repo.fetchDoseEventsForActiveSession()
        guard !events.isEmpty else { return nil }
        pendingDose2Confirmation = nil
        let review = BedtimeDose2Review(
            sessionId: id, sessionDate: date, dose1Time: first, openedAt: now,
            initialEarlier: occurrence, initialWake: wakeMethod, wasSkipped: false, skipOnly: false,
            surface: confirmation.surface, events: events,
            generation: repo.dataResetGeneration,
            schedule: try? repo.workWakeSchedule(),
            target: repo.activeDoseTargetMinutes
        )
        pendingBedtimeReview = review
        return review
    }

    func confirmDose2(
        _ confirmation: Dose2Confirmation,
        occurrence: Date? = nil,
        wakeMethod: Dose2WakeKind? = nil
    ) async -> ActionResult {
        guard pendingDose2Confirmation == confirmation else {
            return .blocked(reason: "This confirmation expired. Reopen Record Dose 2 and review it again.")
        }
        sessionRepo?.refreshForTimeChange()
        guard let repository = sessionRepo, !repository.lastStorageReadFailed, !repository.isDose1TimeUnknown,
              repository.activeSessionId == confirmation.sessionId,
              repository.dose1TimeForReminders == confirmation.dose1Time,
              repository.activeSessionEnd == nil, repository.wakeFinalTime == nil, !repository.checkInCompleted,
              repository.dose2Time == nil, !repository.dose2Skipped else {
            pendingDose2Confirmation = nil
            return .blocked(reason: "The session changed. Review the current record before confirming Dose 2.")
        }
        if let occurrence {
            let now = dateProvider.now()
            let currentTiming = MedicationTiming.classify(dose1: confirmation.dose1Time, dose2: now)
            guard currentTiming == .inWindow else {
                pendingDose2Confirmation = nil
                let message = currentTiming == .late
                    ? "The Dose 2 window has ended. Record a dose that already occurred, or mark it missed."
                    : "The Dose 2 window changed. Close and review Record Dose 2 again."
                return .blocked(reason: message)
            }
            // Prevalidate correctable earlier-time errors before consuming single-use consent,
            // and never allow an in-window confirmation to bypass the 3-second hold.
            guard occurrence.timeIntervalSince1970.isFinite,
                  occurrence <= now,
                  occurrence > confirmation.dose1Time else {
                return .blocked(reason: "Choose a Dose 2 time after Dose 1 and no later than now.")
            }
            let timing = MedicationTiming.classify(dose1: confirmation.dose1Time, dose2: occurrence)
            guard timing == .inWindow else {
                return .blocked(reason: "That time is outside the Dose 2 window. Check the time you took it. Recording it requires a 3-second hold.")
            }
            guard let date = repository.activeSessionDate,
                  let schedule = try? repository.workWakeSchedule() else {
                pendingDose2Confirmation = nil
                return .retryRequired(message: "Your work schedule could not be read. Reopen Tonight and retry.")
            }
            let notice = schedule.warning(sessionId: confirmation.sessionId, sessionDate: date,
                                          dose1: confirmation.dose1Time, now: occurrence,
                                          doseTargetMinutes: repository.activeDoseTargetMinutes)
            if let notice, notice != confirmation.workWarning {
                pendingDose2Confirmation = nil
                return .needsConfirm(.workWake(notice))
            }
            // Consume before any suspension: duplicate taps cannot replay consent.
            pendingDose2Confirmation = nil
            return await performDose2(
                at: occurrence,
                eventName: "Dose 2",
                isLate: false,
                workWarning: notice,
                isEarly: false,
                entryMode: .retrospective,
                recordedAt: now,
                reason: confirmation.reason,
                reasonNotes: confirmation.reasonNotes,
                surface: confirmation.surface,
                wakeMethod: wakeMethod
            )
        }
        // Consume before any suspension: duplicate taps cannot replay consent.
        pendingDose2Confirmation = nil
        return await evaluateDose2(
            override: confirmation.override,
            acknowledgedWorkWarning: confirmation.workWarning,
            reason: confirmation.reason, reasonNotes: confirmation.reasonNotes,
            surface: confirmation.surface, explicitlyConfirmed: true, wakeMethod: wakeMethod
        )
    }

    struct ExtraDoseConfirmation: Equatable, Identifiable {
        let id = UUID()
        let sessionId: String
        let dose2Time: Date
        let dose2TimeUnknown: Bool
        let surface: RegistrationSurface
        fileprivate let events: [DoseCore.StoredDoseEvent]
        fileprivate let generation: UInt
    }

    private var pendingExtraDoseConfirmation: ExtraDoseConfirmation?

    func prepareExtraDoseConfirmation(surface: RegistrationSurface = .tonightButton) -> ExtraDoseConfirmation? {
        guard let repo = sessionRepo else { return nil }
        repo.refreshForTimeChange()
        guard !repo.lastStorageReadFailed, let sessionId = repo.activeSessionId, let dose2Time = repo.dose2Time else { return nil }
        let token = ExtraDoseConfirmation(
            sessionId: sessionId,
            dose2Time: dose2Time,
            dose2TimeUnknown: repo.isDose2TimeUnknown,
            surface: surface,
            events: repo.fetchDoseEventsForActiveSession(),
            generation: repo.dataResetGeneration
        )
        pendingExtraDoseConfirmation = token
        return token
    }

    func isExtraDoseConfirmationActive(_ confirmation: ExtraDoseConfirmation) -> Bool {
        pendingExtraDoseConfirmation == confirmation
    }

    func cancelExtraDoseConfirmation(_ confirmation: ExtraDoseConfirmation? = nil) {
        if confirmation == nil || pendingExtraDoseConfirmation == confirmation {
            pendingExtraDoseConfirmation = nil
        }
    }

    func confirmExtraDose(
        _ confirmation: ExtraDoseConfirmation,
        reason: String? = nil,
        reasonNotes: String? = nil
    ) async -> ActionResult {
        guard pendingExtraDoseConfirmation == confirmation else {
            return .blocked(reason: "This extra-dose confirmation expired. Reopen it from Tonight if you need to record an extra dose.")
        }
        pendingExtraDoseConfirmation = nil
        sessionRepo?.refreshForTimeChange()
        guard let repo = sessionRepo, !repo.lastStorageReadFailed,
              repo.activeSessionId == confirmation.sessionId,
              repo.dose2Time == confirmation.dose2Time,
              repo.isDose2TimeUnknown == confirmation.dose2TimeUnknown,
              repo.dataResetGeneration == confirmation.generation,
              repo.fetchDoseEventsForActiveSession() == confirmation.events else {
            return .blocked(reason: "The session changed. Review Tonight before recording an extra dose.")
        }
        return await performExtraDose(
            at: dateProvider.now(),
            reason: reason,
            reasonNotes: reasonNotes,
            surface: confirmation.surface
        )
    }

    private func evaluateDose2(
        override: DoseOverride,
        acknowledgedWorkWarning: WorkWakeWarning?,
        reason: String?,
        reasonNotes: String?,
        surface: RegistrationSurface,
        explicitlyConfirmed: Bool,
        wakeMethod: Dose2WakeKind? = nil,
        inlineWorkNotice: Bool = false
    ) async -> ActionResult {
        let sig = DoseSignpost.begin(.takeDose2, "override=\(override),surface=\(surface.rawValue)")
        defer { DoseSignpost.end(.takeDose2, sig) }

        guard let activeRepo = sessionRepo, !activeRepo.lastStorageReadFailed else {
            return .blocked(reason: "Medication records are unavailable. Reload Tonight before continuing.")
        }

        // P0-01: An unknown-time Dose 1 carries only a synthetic ordering anchor and must never
        // drive prospective window eligibility or one-tap in-window Dose 2 registration.
        if activeRepo.isDose1TimeUnknown && activeRepo.dose2Time == nil && !activeRepo.dose2Skipped {
            return .blocked(reason: "Dose 1 was logged without a confirmed time. Use Edit tonight's doses to review Dose 1 or record Dose 2.")
        }

        let decisionTime = dateProvider.now()
        let input = registrationInput(surface: surface, at: decisionTime)
        let phase = input.windowPhase
        let overrideConfirmed = override != .none

        switch DoseRegistrationPolicy.evaluateDose2(
            input: input,
            at: decisionTime,
            overrideConfirmed: overrideConfirmed
        ) {
        case .allowed:
            var workWarning: WorkWakeWarning?
            if !input.hasDose2, let first = input.measurableDose1Time, let repo = sessionRepo,
               let identity = repo.activeSessionId, let sessionDate = repo.activeSessionDate {
                do {
                    workWarning = try repo.workWakeSchedule().warning(sessionId: identity, sessionDate: sessionDate, dose1: first, now: decisionTime, doseTargetMinutes: repo.activeDoseTargetMinutes)
                } catch {
                    return .retryRequired(message: "Your work schedule could not be read. Review it in Weekly Schedule and retry.")
                }
                if let warning = workWarning, warning != acknowledgedWorkWarning, !inlineWorkNotice {
                    return .needsConfirm(.workWake(warning))
                }
            }
            if input.hasDose2 {
                guard override == .extraDoseConfirmed else {
                    return .needsConfirm(.extraDose)
                }
                return await performExtraDose(
                    at: decisionTime,
                    reason: reason,
                    reasonNotes: reasonNotes,
                    surface: surface
                )
            }
            // The early path already has a warning and an explicit hold-to-confirm
            // screen. Ordinary in-window requests have no such consent yet.
            if !explicitlyConfirmed && override != .earlyConfirmed {
                guard let sessionId = sessionRepo?.activeSessionId, let firstDose = input.measurableDose1Time else {
                    return .blocked(reason: "Reload the current session before recording Dose 2.")
                }
                let confirmation = Dose2Confirmation(
                    sessionId: sessionId, dose1Time: firstDose, override: override,
                    workWarning: workWarning, reason: reason, reasonNotes: reasonNotes,
                    surface: surface
                )
                pendingBedtimeReview = nil
                pendingDose2Confirmation = confirmation
                return .needsConfirm(.dose2Record(confirmation))
            }
            if phase == .beforeWindow {
                guard override == .earlyConfirmed else {
                    return .needsConfirm(
                        .earlyDose(minutesRemaining: remainingMinutesToWindowOpen(at: decisionTime))
                    )
                }
                return await performDose2(
                    at: decisionTime,
                    eventName: "Dose 2 (Early)",
                    isLate: false,
                    isEarly: true,
                    reason: reason,
                    reasonNotes: reasonNotes,
                    surface: surface, wakeMethod: wakeMethod
                )
            }
            return await performDose2(
                at: decisionTime,
                eventName: "Dose 2",
                isLate: false,
                workWarning: workWarning,
                reason: reason,
                reasonNotes: reasonNotes,
                surface: surface, wakeMethod: wakeMethod
            )
        case .requiresConfirmation(let type):
            return .needsConfirm(mapConfirmation(type))
        case .blocked(let reason):
            return .blocked(reason: reason)
        }
    }

    /// Record a Dose 2 occurrence that the user confirms already happened.
    /// This is deliberately separate from `takeDose2`: an outside-window record
    /// preserves history without presenting the app as permission to take a dose now.
    func recordDose2Occurrence(
        at occurrenceTime: Date,
        warningConfirmed: Bool = false,
        acknowledgedWorkWarning: WorkWakeWarning? = nil,
        reason: String? = nil,
        reasonNotes: String? = nil,
        surface: RegistrationSurface = .tonightButton,
        wakeMethod: Dose2WakeKind? = nil
    ) async -> ActionResult {
        await recordOccurrence(at: occurrenceTime, decisionTime: dateProvider.now(), warningConfirmed: warningConfirmed,
                               acknowledgedWorkWarning: acknowledgedWorkWarning, reason: reason, reasonNotes: reasonNotes,
                               surface: surface, wakeMethod: wakeMethod)
    }

    private func recordOccurrence(
        at occurrenceTime: Date, decisionTime: Date, warningConfirmed: Bool,
        acknowledgedWorkWarning: WorkWakeWarning?, reason: String? = nil, reasonNotes: String? = nil,
        surface: RegistrationSurface, wakeMethod: Dose2WakeKind?
    ) async -> ActionResult {
        guard let repository = sessionRepo, repository.verifyMedicationForAction() else {
            return .blocked(reason: "Medication records are unavailable. Reload Tonight before continuing.")
        }

        let input = registrationInput(surface: surface, at: decisionTime)

        switch DoseRegistrationPolicy.evaluateRetrospectiveDose2(
            input: input,
            occurrenceTime: occurrenceTime,
            decisionTime: decisionTime,
            warningConfirmed: warningConfirmed
        ) {
        case .allowed:
            if input.dose1TimeUnknown || input.windowPhase == .dose1TimeUnknown {
                guard let sessionDate = repository.activeSessionDate else {
                    return .blocked(reason: "Reload the current session before recording Dose 2.")
                }
                let bounds = repository.treatmentNightEstimateBounds(for: sessionDate, now: decisionTime)
                guard bounds.contains(occurrenceTime) else {
                    return .blocked(reason: "Choose a Dose 2 time within this treatment night.")
                }
                return await performDose2(
                    at: occurrenceTime,
                    eventName: "Dose 2 (Recorded Later)",
                    isLate: false,
                    workWarning: nil,
                    isEarly: false,
                    entryMode: .retrospective,
                    recordedAt: decisionTime,
                    reason: reason,
                    reasonNotes: reasonNotes,
                    surface: surface, wakeMethod: wakeMethod
                )
            }
            guard let dose1Time = input.measurableDose1Time else {
                return .blocked(reason: "Add the missing Dose 1 record first")
            }
            var workWarning: WorkWakeWarning?
            if let repo = sessionRepo, let identity = repo.activeSessionId, let sessionDate = repo.activeSessionDate {
                do {
                    workWarning = try repo.workWakeSchedule().warning(sessionId: identity, sessionDate: sessionDate, dose1: dose1Time, now: occurrenceTime, doseTargetMinutes: repo.activeDoseTargetMinutes, retrospective: true)
                } catch {
                    return .retryRequired(message: "Your work schedule could not be read. Review it in Weekly Schedule and retry.")
                }
                if let warning = workWarning, warning != acknowledgedWorkWarning { return .needsConfirm(.workWake(warning)) }
            }
            let interval = occurrenceTime.timeIntervalSince(dose1Time)
            let config = DoseCore.DoseWindowConfig()
            let timing = MedicationTiming.classify(elapsedSeconds: interval, config: config)
            let isEarly = timing == .early
            let isLate = timing == .late
            let eventName: String
            if isEarly {
                eventName = "Dose 2 (Early, Recorded Later)"
            } else if isLate {
                eventName = "Dose 2 (Late, Recorded Later)"
            } else {
                eventName = "Dose 2 (Recorded Later)"
            }
            return await performDose2(
                at: occurrenceTime,
                eventName: eventName,
                isLate: isLate,
                workWarning: workWarning,
                isEarly: isEarly,
                entryMode: .retrospective,
                recordedAt: decisionTime,
                reason: reason,
                reasonNotes: reasonNotes,
                surface: surface, wakeMethod: wakeMethod
            )
        case .requiresConfirmation(let type):
            return .needsConfirm(mapConfirmation(type))
        case .blocked(let reason):
            return .blocked(reason: reason)
        }
    }

    // MARK: - Snooze

    func snooze(surface: RegistrationSurface = .tonightButton) async -> ActionResult {
        let sig = DoseSignpost.begin(.snooze)
        defer { DoseSignpost.end(.snooze, sig) }

        guard let sessionRepo, sessionRepo.verifyMedicationForAction(), !sessionRepo.isDose1TimeUnknown else {
            return .blocked(reason: "Review the current medication record and Dose 1 time before continuing.")
        }

        let decisionTime = dateProvider.now()
        let policyConfig = DoseCore.DoseWindowConfig(maxSnoozes: alarmService.maxSnoozesAllowed)
        switch DoseRegistrationPolicy.evaluateSnooze(
            input: registrationInput(surface: surface, at: decisionTime, config: policyConfig),
            at: decisionTime,
            config: policyConfig
        ) {
        case .allowed:
            break
        case .requiresConfirmation(let type):
            return .needsConfirm(mapConfirmation(type))
        case .blocked(let reason):
            return .blocked(reason: reason)
        }

        guard let dose1Time = sessionRepo.dose1TimeForReminders else {
            return .blocked(
                reason: sessionRepo.dose1Time == nil
                    ? "No Dose 1 is recorded for this session."
                    : "Review the Dose 1 time before snoozing reminders."
            )
        }
        guard !changingSnooze, alarmService.canStartSnooze(in: sessionRepo) else {
            return .blocked(reason: "Check the current alarm in Tonight before snoozing again.")
        }
        changingSnooze = true
        defer { changingSnooze = false }
        let undoRegistration = undoState?.registrationID
        let snoozeMutation = sessionRepo.incrementSnoozeMutationIfActive()
        guard snoozeMutation.isCommitted else {
            return retryResult(snoozeMutation, action: "Snooze")
        }

        guard !sessionRepo.lastStorageReadFailed else {
            return .attentionRequired(message: "Snooze was recorded. Reload Tonight to verify the alarm.")
        }
        let firstID = sessionRepo.checkedActiveDoseEvents.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 }?.id
        guard let newTime = await alarmService.snoozeAlarm(dose1Time: dose1Time, receipt: snoozeMutation.receipt, dose1EventID: firstID) else {
            guard let target = sessionRepo.medicationUndo, target.eventID == snoozeMutation.receipt?.eventID else {
                return .attentionRequired(message: "Snooze changed during alarm setup. Review Tonight.")
            }
            let rollbackResult = sessionRepo.undoMedication(target)
            if !rollbackResult.isCommitted {
                return retryResult(
                    rollbackResult,
                    action: "Snooze rollback"
                )
            }
            return .blocked(reason: "No alarm available to snooze")
        }

        if alarmService.canOfferSnoozeUndo {
            undoState?.register(.snooze(minutes: alarmService.snoozeDurationMinutes), receipt: snoozeMutation.receipt, in: sessionRepo, expected: undoRegistration)
        }
        let formatted = newTime.formatted(date: .omitted, time: .shortened)
        coordinatorLog.info("Snoozed to \(formatted, privacy: .private) from \(surface.rawValue, privacy: .private)")
        playHaptic(.action)
        return .success(message: "✓ Snoozed to \(formatted)")
    }

    // MARK: - Skip Dose

    func skipDose(
        reason: String? = nil,
        reasonNotes: String? = nil,
        surface: RegistrationSurface = .tonightButton,
        confirmed: Bool = true
    ) async -> ActionResult {
        let sig = DoseSignpost.begin(.skipDose)
        defer { DoseSignpost.end(.skipDose, sig) }

        guard let sessionRepo, sessionRepo.verifyMedicationForAction(), !sessionRepo.isDose1TimeUnknown else {
            return .blocked(reason: "Review the current medication record and Dose 1 time before continuing.")
        }

        let decisionTime = dateProvider.now()
        switch DoseRegistrationPolicy.evaluateSkip(
            input: registrationInput(surface: surface, at: decisionTime),
            at: decisionTime
        ) {
        case .allowed:
            break
        case .requiresConfirmation(let type):
            return .needsConfirm(mapConfirmation(type))
        case .blocked(let reason):
            return .blocked(reason: reason)
        }

        if !confirmed && (surface == .deepLink || surface == .flic) {
            return .needsConfirm(.skipDose(surface: surface))
        }

        guard !changingSnooze else { return .blocked(reason: "Alarm update in progress. Try again in a moment.") }
        let diagnosticActionId = UUID().uuidString
        let diagnosticSessionId = sessionRepo.currentSessionIdString()
        // Do not suspend between the final consent check and the SQLite transaction.
        async let attempted: Void = DiagnosticLogger.shared.logDoseAction(
            .doseActionAttempted,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: "dose2_skip",
            surface: surface.rawValue
        )
        let undoRegistration = undoState?.registrationID
        var priorAlarm = alarmService.captureOutcomeReminder(in: sessionRepo)
        let mutationResult = sessionRepo.skipDose2(
            reason: reason,
            reasonNotes: reasonNotes,
            surface: surface
        )
        await attempted
        await logDoseMutationResult(
            mutationResult,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: "dose2_skip",
            surface: surface
        )
        guard mutationResult.isCommitted else {
            return retryResult(mutationResult, action: "Dose 2 skip")
        }
        let committedSessionId = mutationResult.receipt?.sessionId ?? diagnosticSessionId
        let committedSessionDate = mutationResult.receipt?.sessionDate ?? sessionRepo.activeSessionDate ?? sessionRepo.currentSessionKey
        let committedEventId = mutationResult.receipt?.eventID
        guard sessionRepo.verifyMedicationForAction() else {
            let message = "Dose 2 skipped (not taken). Reminder cancellation could not be verified. Reload Tonight and retry reminder check. Do not log a dose."
            publishCompletionCleanupNotice(
                sessionId: committedSessionId,
                sessionDate: committedSessionDate,
                doseEventId: committedEventId,
                outcome: .skipped,
                message: message
            )
            return .attentionRequired(message: message)
        }
        let reminders = await alarmService.completeDose2Reminders(
            sessionId: committedSessionId,
            activeSessionId: {
                sessionRepo.checkedActiveDoseEvents.contains { $0.id == committedEventId } ? sessionRepo.activeSessionId : nil
            })
        priorAlarm?.needsCleanup = reminders != .cancelled

        eventLogger?.logEvent(
            name: "Skip Dose 2", color: .orange,
            cooldownSeconds: 3600 * 8, persist: false
        )

        undoState?.register(.skipDose(sequence: 2, reason: reason), receipt: mutationResult.receipt, in: sessionRepo,
                            expected: undoRegistration, priorAlarm: priorAlarm)
        playHaptic(.action)

        coordinatorLog.info("Dose 2 skipped via coordinator from \(surface.rawValue, privacy: .private)")
        if let warning = reminders.warning {
            let message = "Dose 2 skipped (not taken). \(warning) Do not log a dose."
            publishCompletionCleanupNotice(
                sessionId: committedSessionId,
                sessionDate: committedSessionDate,
                doseEventId: committedEventId,
                outcome: .skipped,
                message: message
            )
            return .attentionRequired(message: message)
        }
        clearCompletionCleanupNotice(forSessionId: committedSessionId)
        return .success(message: reminders == .cancelled ? "Dose 2 skipped. Dose reminders cancelled." : "Dose 2 skipped.")
    }

    // MARK: - Private Helpers

    private func performDose2(
        at decisionTime: Date,
        eventName: String,
        isLate: Bool,
        workWarning: WorkWakeWarning? = nil,
        isEarly: Bool = false,
        entryMode: DoseEntryMode = .prospective,
        recordedAt: Date? = nil,
        reason: String? = nil,
        reasonNotes: String? = nil,
        surface: RegistrationSurface,
        wakeMethod: Dose2WakeKind? = nil
    ) async -> ActionResult {
        guard let sessionRepo else {
            return .blocked(reason: "Session store unavailable")
        }

        guard !changingSnooze else { return .blocked(reason: "Alarm update in progress. Try again in a moment.") }
        let diagnosticActionId = UUID().uuidString
        let diagnosticSessionId = sessionRepo.currentSessionIdString()
        let diagnosticAction = isEarly ? "dose2_early" : (isLate ? "dose2_late" : "dose2")
        // Do not suspend between the final consent check and the SQLite transaction.
        async let attempted: Void = DiagnosticLogger.shared.logDoseAction(
            .doseActionAttempted,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: diagnosticAction,
            surface: surface.rawValue
        )
        let undoRegistration = undoState?.registrationID
        var priorAlarm = alarmService.captureOutcomeReminder(in: sessionRepo)
        let mutationResult = sessionRepo.setDose2Time(
            decisionTime,
            isEarly: isEarly,
            isExtraDose: false,
            entryMode: entryMode,
            workWarning: workWarning,
            recordedAt: recordedAt ?? decisionTime,
            surface: surface,
            reason: reason,
            reasonNotes: reasonNotes, wakeMethod: wakeMethod
        )
        await attempted
        await logDoseMutationResult(
            mutationResult,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: diagnosticAction,
            surface: surface
        )
        guard mutationResult.isCommitted else {
            return retryResult(mutationResult, action: eventName)
        }

        let committedSessionId = mutationResult.receipt?.sessionId ?? diagnosticSessionId
        let committedSessionDate = mutationResult.receipt?.sessionDate ?? sessionRepo.activeSessionDate ?? sessionRepo.currentSessionKey
        let committedEventId = mutationResult.receipt?.eventID
        guard sessionRepo.verifyMedicationForAction() else {
            let message = "\(eventName) recorded. Reminder cancellation could not be verified. Reload Tonight and retry reminder check. Do not log the dose again."
            publishCompletionCleanupNotice(
                sessionId: committedSessionId,
                sessionDate: committedSessionDate,
                doseEventId: committedEventId,
                outcome: .taken(eventName: eventName),
                message: message
            )
            return .attentionRequired(message: message)
        }
        let reminders = await alarmService.completeDose2Reminders(
            sessionId: committedSessionId,
            activeSessionId: {
                sessionRepo.checkedActiveDoseEvents.contains { $0.id == committedEventId } ? sessionRepo.activeSessionId : nil
            })
        priorAlarm?.needsCleanup = reminders != .cancelled

        eventLogger?.logEvent(
            name: eventName,
            color: isLate ? .orange : .green,
            cooldownSeconds: 3600 * 8,
            persist: false
        )

        undoState?.register(.takeDose2(at: decisionTime), receipt: mutationResult.receipt, in: sessionRepo,
                            expected: undoRegistration, priorAlarm: priorAlarm)

        playHaptic(.dose)
        playConfirmationSound()

        coordinatorLog.info("\(eventName, privacy: .private) logged via coordinator")
        if let warning = reminders.warning {
            let message = "\(eventName) recorded. \(warning) Do not log the dose again."
            publishCompletionCleanupNotice(
                sessionId: committedSessionId,
                sessionDate: committedSessionDate,
                doseEventId: committedEventId,
                outcome: .taken(eventName: eventName),
                message: message
            )
            return .attentionRequired(message: message)
        }
        clearCompletionCleanupNotice(forSessionId: committedSessionId)
        return .success(message: reminders == .cancelled ? "\(eventName) recorded. Dose reminders cancelled." : "\(eventName) recorded.")
    }

    private func performExtraDose(
        at decisionTime: Date,
        reason: String? = nil,
        reasonNotes: String? = nil,
        surface: RegistrationSurface
    ) async -> ActionResult {
        guard let sessionRepo else {
            return .blocked(reason: "Session store unavailable")
        }

        let diagnosticActionId = UUID().uuidString
        let diagnosticSessionId = sessionRepo.currentSessionIdString()
        // Do not suspend between the final consent check and the SQLite transaction.
        async let attempted: Void = DiagnosticLogger.shared.logDoseAction(
            .doseActionAttempted,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: "extra_dose",
            surface: surface.rawValue
        )
        let mutationResult = sessionRepo.setDose2Time(
            decisionTime,
            isEarly: false,
            isExtraDose: true,
            reason: reason,
            reasonNotes: reasonNotes
        )
        await attempted
        await logDoseMutationResult(
            mutationResult,
            sessionId: diagnosticSessionId,
            actionId: diagnosticActionId,
            action: "extra_dose",
            surface: surface
        )
        guard mutationResult.isCommitted else {
            return retryResult(mutationResult, action: "Extra dose")
        }

        eventLogger?.logEvent(
            name: "Extra Dose",
            color: .red,
            cooldownSeconds: 0,
            persist: false
        )

        playHaptic(.dose)
        playConfirmationSound()
        coordinatorLog.warning("Extra dose logged via coordinator after explicit confirmation")
        return .success(message: "Extra dose logged")
    }

    private func registrationInput(
        surface: RegistrationSurface,
        at decisionTime: Date,
        config: DoseCore.DoseWindowConfig = DoseCore.DoseWindowConfig()
    ) -> DoseRegistrationInput {
        let dose1TimeUnknown = sessionRepo?.isDose1TimeUnknown ?? false
        let dose2TimeUnknown = sessionRepo?.isDose2TimeUnknown ?? false
        let dose1Time = dose1TimeUnknown ? nil : sessionRepo?.dose1Time
        let dose2Time = dose2TimeUnknown ? nil : sessionRepo?.dose2Time
        let dose2Skipped = sessionRepo?.dose2Skipped ?? false
        let snoozeCount = sessionRepo?.snoozeCount ?? 0
        let context = DoseWindowCalculator(config: config, now: { decisionTime }).context(
            dose1At: dose1Time,
            dose2TakenAt: dose2Time,
            dose2Skipped: dose2Skipped,
            snoozeCount: snoozeCount,
            wakeFinalAt: sessionRepo?.wakeFinalTime,
            checkInCompleted: sessionRepo?.checkInCompleted ?? false,
            dose1TimeUnknown: dose1TimeUnknown,
            dose2TimeUnknown: dose2TimeUnknown
        )
        return DoseRegistrationInput(
            dose1Time: dose1Time,
            dose2Time: dose2Time,
            dose2Skipped: dose2Skipped,
            snoozeCount: snoozeCount,
            windowPhase: context.phase,
            surface: surface,
            dose1TimeUnknown: dose1TimeUnknown,
            dose2TimeUnknown: dose2TimeUnknown
        )
    }

    private func logDoseMutationResult(
        _ result: MedicationMutationResult,
        sessionId: String,
        actionId: String,
        action: String,
        surface: RegistrationSurface
    ) async {
        await DiagnosticLogger.shared.logDoseAction(
            result.isCommitted ? .doseActionCommitted : .doseActionFailed,
            sessionId: sessionId,
            actionId: actionId,
            action: action,
            surface: surface.rawValue,
            failureCode: result.failure?.code.rawValue
        )
    }

    private func retryResult(
        _ mutationResult: MedicationMutationResult,
        action: String
    ) -> ActionResult {
        guard let failure = mutationResult.failure else {
            return .retryRequired(
                message: "\(action) was not saved. Retry and confirm it appears before relying on it."
            )
        }
        coordinatorLog.error(
            "\(action, privacy: .public) persistence failed at \(failure.stage.rawValue, privacy: .public) with \(failure.code.rawValue, privacy: .public)"
        )
        return .retryRequired(message: failure.userMessage)
    }

    private func mapConfirmation(_ type: DoseConfirmationType) -> ConfirmationType {
        switch type {
        case .earlyDose(let minutesRemaining):
            return .earlyDose(minutesRemaining: minutesRemaining)
        case .outsideWindowOccurrence:
            return .outsideWindowOccurrence
        case .afterSkip:
            return .afterSkip
        case .extraDose:
            return .extraDose
        }
    }

    private func remainingMinutesToWindowOpen(at decisionTime: Date) -> Int {
        guard let dose1Time = sessionRepo?.measurableDose1Time else { return 0 }
        let windowOpen = dose1Time.addingTimeInterval(150 * 60)
        let remaining = windowOpen.timeIntervalSince(decisionTime)
        return max(1, Int(ceil(remaining / 60)))
    }

    // MARK: - Sensory Feedback (P3-1, P3-2)

    /// Standard system sound for dose confirmation (subtle "tick").
    private static let confirmationSoundID: SystemSoundID = 1057

    enum FeedbackIntensity {
        case dose      // Dose taken - strongest
        case action    // Snooze / skip - medium
    }

    /// Haptic feedback respecting user preference. P3-1.
    private func playHaptic(_ intensity: FeedbackIntensity) {
        hapticObserver?(intensity)
        switch intensity {
        case .dose:   Haptics.doseTaken.play()
        case .action: Haptics.action.play()
        }
    }

    /// Audible confirmation respecting user preference. P3-2.
    private func playConfirmationSound() {
        #if canImport(AudioToolbox)
        guard UserSettingsManager.shared.soundEnabled else { return }
        AudioServicesPlaySystemSound(Self.confirmationSoundID)
        #endif
    }

}

// MARK: - Dose Action Result Presentation

@available(iOS 15.0, *)
struct DoseActionFeedback: Equatable {
    enum Kind: Equatable {
        case success
        case warning
        case blocked
    }

    let kind: Kind
    let title: String
    let message: String
    let systemImageName: String
}

@available(iOS 15.0, *)
struct DoseActionResultPresentation: Equatable {
    let feedback: DoseActionFeedback?
    let confirmation: DoseActionCoordinator.ConfirmationType?

    init(result: DoseActionCoordinator.ActionResult) {
        switch result {
        case .success(let message):
            feedback = DoseActionFeedback(
                kind: .success,
                title: "Dose action complete",
                message: message,
                systemImageName: "checkmark.circle.fill"
            )
            confirmation = nil
        case .attentionRequired(let message):
            feedback = DoseActionFeedback(
                kind: .warning,
                title: "Record saved; alarm needs attention",
                message: message,
                systemImageName: "exclamationmark.triangle.fill"
            )
            confirmation = nil
        case .retryRequired(let message):
            feedback = DoseActionFeedback(
                kind: .blocked,
                title: "Dose not saved — retry",
                message: message,
                systemImageName: "externaldrive.badge.exclamationmark"
            )
            confirmation = nil
        case .blocked(let reason):
            feedback = DoseActionFeedback(
                kind: .blocked,
                title: "Dose action blocked",
                message: reason,
                systemImageName: "exclamationmark.triangle.fill"
            )
            confirmation = nil
        case .needsConfirm(let type):
            feedback = nil
            confirmation = type
        }
    }
}

#if canImport(SwiftUI)
@available(iOS 15.0, *)
struct DoseActionFeedbackBanner: View {
    let feedback: DoseActionFeedback

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: feedback.systemImageName)
                .foregroundStyle(tint)
                .font(.headline)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(feedback.title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                Text(feedback.message)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(tint.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(tint.opacity(0.28), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(feedback.title). \(feedback.message)")
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var tint: Color {
        switch feedback.kind {
        case .success:
            return .green
        case .warning, .blocked:
            return .orange
        }
    }
}

@available(iOS 15.0, *)
struct DoseCompletionCleanupBanner: View {
    let notice: DoseActionCoordinator.DoseCompletionCleanupNotice
    let onRetry: () -> Void
    @ObservedObject private var themeManager = ThemeManager.shared

    var body: some View {
        let theme = themeManager.currentTheme
        VStack(alignment: .leading, spacing: 8) {
            Label(notice.title, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
                .foregroundColor(theme.warningBannerTitleColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("tonight-completion-cleanup-title")
            Text(notice.message)
                .font(.footnote)
                .foregroundColor(theme.warningBannerBodyColor)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("tonight-completion-cleanup-message")
            Button(notice.isRetrying ? "Checking reminders…" : "Retry reminder check", action: onRetry)
                .buttonStyle(.bordered)
                .tint(theme.reviewControlColor)
                .disabled(notice.isRetrying)
                .accessibilityIdentifier("tonight-retry-completion-cleanup")
                .accessibilityHint("Rechecks the saved session and retries cancelling Dose 2 reminders without recording another dose.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(theme.warningBannerBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(theme == .night ? Color.clear : Color.orange.opacity(0.12))
                )
        )
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.warningBannerBorder, lineWidth: 1))
        .cornerRadius(10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tonight-completion-cleanup-warning")
    }
}
#endif
