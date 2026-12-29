import Foundation
import DoseCore

/// Watch-originated command execution outcome prior to receipt finalization.
enum WatchCoordinatorDispatchResult: Equatable {
    case actionResult(DoseActionCoordinator.ActionResult, decisionPhase: DoseWindowPhase)
    case needsPhone(WatchHandoffReason, String)
    case stale(WatchStaleReason, String)
    case blocked(WatchDenialCode, String)
}

@available(iOS 15.0, *)
@MainActor
extension DoseActionCoordinator {
    func confirmDose1FromWatch(_ command: WatchCommand) async -> WatchCoordinatorDispatchResult {
        guard case .dose1(let reminder) = command.payload else {
            return .blocked(.policyBlocked, "Invalid Dose 1 payload.")
        }
        guard let repo = sessionRepo else {
            return .blocked(.dose1Unavailable, "Session store unavailable.")
        }

        repo.refreshForTimeChange()
        guard !repo.lastStorageReadFailed, !repo.hasUnprojectedMedicationEvidence else {
            return .needsPhone(.sessionBoundary, "Review tonight's medication record on iPhone. Nothing was recorded.")
        }
        let phase = repo.currentContext.phase

        if hasPendingDose1Review {
            return .needsPhone(.phoneReviewInProgress, "Dose 1 review is open on iPhone. Finish it there.")
        }
        if repo.dose1Time != nil || repo.isDose1TimeUnknown {
            return .stale(.dose1AlreadyRecorded, "Dose 1 is already recorded on iPhone.")
        }

        // Verify session expectation matches current iPhone state.
        if let expectedSessionId = command.expectation.sessionId {
            if repo.activeSessionId != expectedSessionId {
                return .stale(.sessionChanged, "Tonight changed on iPhone. Review again.")
            }
        } else if let expectedSessionDate = command.expectation.sessionDate,
                  expectedSessionDate != repo.currentSessionKey {
            return .stale(.sessionChanged, "Tonight rolled over on iPhone. Review again.")
        }

        let now = dateProvider.now()
        if repo.wakeFinalTime != nil && !repo.checkInCompleted {
            return .needsPhone(.morningCheckIn, "Finish morning check-in on iPhone.")
        }
        if !repo.dose1OccurrenceIsInCurrentNight(min(command.issuedAt, now)) {
            return .needsPhone(.sessionBoundary, "Dose 1 isn't available for this night here. Review on iPhone.")
        }

        guard let review = prepareDose1Review(surface: .watch) else {
            return .blocked(.dose1Unavailable, "Dose 1 cannot be started right now. Review on iPhone.")
        }

        let preferredTarget = UserSettingsManager.shared.validTargetOptions.contains(UserSettingsManager.shared.targetIntervalMinutes)
            ? UserSettingsManager.shared.targetIntervalMinutes
            : 165
        let targetMinutes: Int
        let reminderEnabled: Bool
        switch reminder {
        case .interval(let minutes):
            targetMinutes = minutes
            reminderEnabled = true
        case .noAlarm:
            targetMinutes = preferredTarget
            reminderEnabled = false
        }

        let occurrence = min(command.issuedAt, dateProvider.now())
        let result = await confirmDose1(
            review,
            occurrence: occurrence,
            targetMinutes: targetMinutes,
            reminderEnabled: reminderEnabled,
            remember: false
        )
        return .actionResult(result, decisionPhase: phase)
    }

    func recordDose2FromWatch(_ command: WatchCommand) async -> WatchCoordinatorDispatchResult {
        guard case .dose2(let wakeMethod) = command.payload else {
            return .blocked(.policyBlocked, "Invalid Dose 2 payload.")
        }
        guard let repo = sessionRepo else {
            return .blocked(.policyBlocked, "Session store unavailable.")
        }

        repo.refreshForTimeChange()
        guard !repo.lastStorageReadFailed, !repo.hasUnprojectedMedicationEvidence else {
            return .needsPhone(.sessionBoundary, "Review tonight's medication record on iPhone. Nothing was recorded.")
        }
        let phase = repo.currentContext.phase

        if let stale = verifyDose2Expectation(command.expectation, repo: repo) {
            return stale
        }
        if repo.isDose1TimeUnknown || (repo.dose1Time != nil && repo.dose1TimeForReminders == nil) {
            return .needsPhone(.dose1TimeUnknown, "Dose 1 time needs review on iPhone.")
        }

        // Never pass overrides from Watch: early, extra, and outside-window paths escalate to iPhone.
        let initial = await takeDose2(
            override: .none,
            surface: .watch,
            wakeMethod: wakeMethod
        )

        if case .needsConfirm(.dose2Record(let confirmation)) = initial {
            // Re-verify canonical Dose 1 binding before consuming the single-use challenge.
            guard let expectedDose1 = command.expectation.dose1Time,
                  abs(confirmation.dose1Time.timeIntervalSince(expectedDose1)) < 0.001 else {
                cancelDose2Confirmation(confirmation)
                return .stale(.dose1Changed, "Dose 1 changed on iPhone. Review again.")
            }
            let committed = await confirmDose2(
                confirmation,
                occurrence: nil,
                wakeMethod: wakeMethod
            )
            return .actionResult(committed, decisionPhase: phase)
        }

        return .actionResult(initial, decisionPhase: phase)
    }

    func snoozeFromWatch(_ command: WatchCommand) async -> WatchCoordinatorDispatchResult {
        guard let repo = sessionRepo else {
            return .blocked(.snoozeUnavailable, "Session store unavailable.")
        }

        repo.refreshForTimeChange()
        guard !repo.lastStorageReadFailed, !repo.hasUnprojectedMedicationEvidence else {
            return .needsPhone(.sessionBoundary, "Review tonight's medication record on iPhone. Nothing was recorded.")
        }
        let phase = repo.currentContext.phase

        if let stale = verifyDose2Expectation(command.expectation, repo: repo) {
            return stale
        }
        if repo.isDose1TimeUnknown || (repo.dose1Time != nil && repo.dose1TimeForReminders == nil) {
            return .needsPhone(.dose1TimeUnknown, "Dose 1 time needs review on iPhone.")
        }
        if let expectedSnoozeCount = command.expectation.snoozeCount,
           repo.snoozeCount != expectedSnoozeCount {
            return .stale(.snoozeCountChanged, "Snooze count changed on iPhone. Review again.")
        }
        if let sessionId = repo.activeSessionId, alarmService.dose2RemindersDisabled(sessionId: sessionId) {
            return .blocked(.noAlarmToSnooze, "No alarm set tonight.")
        }

        let result = await snooze(surface: .watch)
        return .actionResult(result, decisionPhase: phase)
    }

    func skipDose2FromWatch(_ command: WatchCommand) async -> WatchCoordinatorDispatchResult {
        guard command.kind == .skipDose2,
              WatchCommandValidator.validate(command, transport: .live, receivedAt: dateProvider.now()) == nil else {
            return .blocked(.policyBlocked, "Skip confirmation is missing or expired.")
        }
        guard let repo = sessionRepo else {
            return .blocked(.policyBlocked, "Session store unavailable.")
        }

        repo.refreshForTimeChange()
        guard !repo.lastStorageReadFailed, !repo.hasUnprojectedMedicationEvidence else {
            return .needsPhone(.sessionBoundary, "Review tonight's medication record on iPhone. Nothing was recorded.")
        }
        let phase = repo.currentContext.phase

        if let stale = verifyDose2Expectation(command.expectation, repo: repo) {
            return stale
        }
        if repo.isDose1TimeUnknown || (repo.dose1Time != nil && repo.dose1TimeForReminders == nil) {
            return .needsPhone(.dose1TimeUnknown, "Dose 1 time needs review on iPhone.")
        }

        let result = await skipDose(
            reason: nil,
            reasonNotes: nil,
            surface: .watch,
            confirmed: true
        )
        return .actionResult(result, decisionPhase: phase)
    }

    private func verifyDose2Expectation(
        _ expectation: WatchCommandExpectation,
        repo: SessionRepository
    ) -> WatchCoordinatorDispatchResult? {
        if let expectedSessionId = expectation.sessionId, repo.activeSessionId != expectedSessionId {
            return .stale(.sessionChanged, "Tonight changed on iPhone. Review again.")
        }
        if repo.dose2Time != nil || repo.isDose2TimeUnknown {
            return .stale(.dose2AlreadyRecorded, "Dose 2 is already recorded on iPhone.")
        }
        if repo.dose2Skipped {
            return .stale(.dose2AlreadySkipped, "Dose 2 is already marked skipped on iPhone.")
        }
        if let expectedDose1 = expectation.dose1Time {
            guard let actualDose1 = repo.measurableDose1Time,
                  abs(actualDose1.timeIntervalSince(expectedDose1)) < 0.001 else {
                return .stale(.dose1Changed, "Dose 1 changed on iPhone. Review again.")
            }
        }
        return nil
    }
}
