import SwiftUI
import DoseCore
import Combine

// MARK: - Undo State Manager (Observable)
/// Keep presentation and consumption in one main-actor turn. A detached callback
/// must never resolve a tap against whichever action happens to be current later.
/// Manages undo snackbar visibility, countdown timer, and state.
@available(iOS 15.0, *)
@MainActor
class UndoStateManager: ObservableObject {
    @Published var currentAction: UndoableAction?
    @Published var remainingTime: TimeInterval = 0
    @Published var isVisible: Bool = false
    @Published var failureBannerMessage: String?
    @Published private(set) var activeTotalTime: TimeInterval = 5.0
    
    private(set) var registrationID = UUID()
    private var target: MedicationUndo?
    private var priorAlarm: AlarmService.OutcomeReminder?
    private var invalidation: AnyCancellable?
    private var countdown: Task<Void, Never>?
    private var failureDismissTask: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?

    var onCommit: ((UndoableAction) -> Void)?
    var onUndo: (@MainActor (UndoableAction, MedicationUndo?, AlarmService.OutcomeReminder?) async -> Bool)?

    func register(_ action: UndoableAction) {
        guard case .deleteEvent = action else { return }
        present(action, target: nil)
    }

    func register(_ action: UndoableAction, receipt: MedicationMutationReceipt?, in repo: SessionRepository, expected: UUID?,
                  priorAlarm: AlarmService.OutcomeReminder? = nil) {
        guard registrationID == expected, let target = repo.medicationUndo, target.eventID == receipt?.eventID,
              target.sessionId == receipt?.sessionId, repo.verifyMedicationForAction() else { return }
        switch (action, target.kind) {
        case (.takeDose1, .dose1), (.takeDose2, .dose2), (.skipDose, .dose2Skipped), (.snooze, .snooze): break
        default: return
        }
        present(action, target: target)
        self.priorAlarm = priorAlarm
        // Dependent commits retire the old action immediately. The committing command
        // can still present its own receipt unless the user dismissed or replaced it.
        invalidation = repo.medicationUndoChanges.dropFirst().sink { [weak self] _ in self?.discard() }
    }

    private func present(_ action: UndoableAction, target: MedicationUndo?) {
        if let currentAction { onCommit?(currentAction) }
        dismiss()
        clearFailureBanner()
        let id = registrationID
        let settings = UserSettingsManager.shared
        let window = settings.validUndoWindowOptions.contains(settings.undoWindowSeconds)
            ? settings.undoWindowSeconds : DoseUndoManager.defaultWindowSeconds
        let deadline = ContinuousClock.now.advanced(by: .seconds(window))
        self.deadline = deadline
        self.target = target
        currentAction = action
        remainingTime = window
        activeTotalTime = window
        isVisible = true
        let sessionId = target?.sessionId ?? SessionRepository.shared.currentSessionIdString()
        let targetType = undoTargetType(for: action)
        Task {
            await DiagnosticLogger.shared.logUndoWindowOpened(sessionId: sessionId, targetType: targetType)
        }
        countdown = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, registrationID == id else { return }
                let left = ContinuousClock.now.duration(to: deadline)
                guard left > .zero else { handleCommit(action); return }
                remainingTime = Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18
            }
        }
    }

    func performUndo(expected: UUID) {
        Task {
            if case .expired = await performUndoResult(expected: expected) {
                reportFailure("Undo window expired — edit tonight's doses in History.")
            }
        }
    }

    func reportFailure(_ message: String) {
        failureDismissTask?.cancel()
        failureBannerMessage = message
        failureDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            self?.failureBannerMessage = nil
        }
    }

    func clearFailureBanner() {
        failureDismissTask?.cancel()
        failureDismissTask = nil
        failureBannerMessage = nil
    }

    @discardableResult
    func performUndoResult(expected: UUID? = nil) async -> UndoResult {
        guard expected == nil || registrationID == expected, let action = currentAction,
              let deadline else { return .noAction }
        guard ContinuousClock.now < deadline else {
            handleCommit(action)
            return .expired
        }
        let target = self.target, priorAlarm = self.priorAlarm
        dismiss()
        guard await onUndo?(action, target, priorAlarm) == true else { return .noAction }
        let sessionId = target?.sessionId ?? SessionRepository.shared.currentSessionIdString()
        let targetType = undoTargetType(for: action)
        Task {
            await DiagnosticLogger.shared.logUndoExecuted(sessionId: sessionId, targetType: targetType)
        }
        return .success(action: action)
    }

    func invalidateAfterRestore() {
        dismiss()
        clearFailureBanner()
    }

    func dismiss() {
        registrationID = UUID()
        discard()
    }

    private func discard() {
        invalidation = nil
        countdown?.cancel()
        countdown = nil
        target = nil
        priorAlarm = nil
        deadline = nil
        isVisible = false
        currentAction = nil
    }

    private func handleCommit(_ action: UndoableAction) {
        // Diagnostic logging: undo expired (user didn't press undo)
        let sessionId = target?.sessionId ?? SessionRepository.shared.currentSessionIdString()
        let targetType = undoTargetType(for: action)
        Task {
            await DiagnosticLogger.shared.logUndoExpired(sessionId: sessionId, targetType: targetType)
        }
        
        onCommit?(action)
        dismiss()
    }
    
    /// Convert action to target type string for logging
    private func undoTargetType(for action: UndoableAction) -> String {
        switch action {
        case .takeDose1: return "dose1"
        case .takeDose2: return "dose2"
        case .skipDose: return "skipDose"
        case .snooze: return "snooze"
        case .deleteEvent: return "deleteEvent"
        }
    }
}
