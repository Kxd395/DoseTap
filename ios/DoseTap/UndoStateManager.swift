import SwiftUI
import DoseCore
import os.log

private let undoStateLog = Logger(subsystem: "com.dosetap.app", category: "UndoStateManager")

// MARK: - Undo State Manager (Observable)
/// Observable wrapper around DoseUndoManager for SwiftUI integration.
/// Manages undo snackbar visibility, countdown timer, and state.
@available(iOS 15.0, *)
@MainActor
class UndoStateManager: ObservableObject {
    @Published var currentAction: UndoableAction?
    @Published var remainingTime: TimeInterval = 0
    @Published var isVisible: Bool = false
    @Published var failureBannerMessage: String?
    @Published private(set) var activeTotalTime: TimeInterval = 5.0
    
    private var undoManager: DoseUndoManager?
    private var countdownTimer: Timer?
    private var failureDismissTask: Task<Void, Never>?
    private var totalTime: TimeInterval = 5.0
    
    var onCommit: ((UndoableAction) -> Void)?
    var onUndo: ((UndoableAction) -> Void)?
    
    init() {
        // Use user's configured undo window
        let windowSeconds = UserSettingsManager.shared.undoWindowSeconds
        self.totalTime = windowSeconds
        self.activeTotalTime = windowSeconds
        
        // Create undo manager with configured window
        self.undoManager = DoseUndoManager(windowSeconds: windowSeconds)
        
        // Setup callbacks
        Task {
            await setupCallbacks()
        }
    }
    
    private func setupCallbacks() async {
        await undoManager?.setCallbacks(
            onCommit: { [weak self] action in
                Task { @MainActor in
                    self?.handleCommit(action)
                }
            },
            onUndo: { [weak self] action in
                Task { @MainActor in
                    self?.handleUndo(action)
                }
            }
        )
    }
    
    func register(_ action: UndoableAction) {
        Task {
            // Update window from settings each time and pass it through to DoseUndoManager
            let windowSeconds = UserSettingsManager.shared.undoWindowSeconds
            totalTime = windowSeconds
            activeTotalTime = windowSeconds
            clearFailureBanner()
            
            if let manager = undoManager {
                await MainActor.run {
                    currentAction = action
                    remainingTime = windowSeconds
                    isVisible = true
                    startCountdown()
                    
                    // Diagnostic logging: undo window opened
                    let sessionId = SessionRepository.shared.currentSessionIdString()
                    let targetType = undoTargetType(for: action)
                    Task {
                        await DiagnosticLogger.shared.logUndoWindowOpened(sessionId: sessionId, targetType: targetType)
                    }
                }
                
                await manager.register(action, windowSeconds: windowSeconds)
            }
        }
    }
    
    func performUndo() {
        Task {
            let result = await performUndoResult()
            if case .expired = result {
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
    func performUndoResult() async -> UndoResult {
        guard let manager = undoManager else {
            dismiss()
            return .noAction
        }

        let action = currentAction
        let result = await manager.undo()

        #if DEBUG
        switch result {
        case .success(let action):
            undoStateLog.debug("Undo successful: \(String(describing: action), privacy: .private)")
        case .expired:
            undoStateLog.debug("Undo window expired")
        case .noAction:
            undoStateLog.debug("No action to undo")
        }
        #endif

        if case .success = result, let action = action {
            let sessionId = SessionRepository.shared.currentSessionIdString()
            let targetType = undoTargetType(for: action)
            Task {
                await DiagnosticLogger.shared.logUndoExecuted(sessionId: sessionId, targetType: targetType)
            }
        }

        dismiss()
        return result
    }
    
    func dismiss() {
        stopCountdown()
        isVisible = false
        currentAction = nil
    }

    func invalidateForHistoryReview() async {
        await undoManager?.invalidate()
        dismiss()
    }
    
    // MARK: - Private
    
    private func startCountdown() {
        stopCountdown()
        
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.remainingTime -= 0.1
                
                if self.remainingTime <= 0 {
                    self.dismiss()
                }
            }
        }
    }
    
    private func stopCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
    }
    
    private func handleCommit(_ action: UndoableAction) {
        // Diagnostic logging: undo expired (user didn't press undo)
        let sessionId = SessionRepository.shared.currentSessionIdString()
        let targetType = undoTargetType(for: action)
        Task {
            await DiagnosticLogger.shared.logUndoExpired(sessionId: sessionId, targetType: targetType)
        }
        
        onCommit?(action)
        dismiss()
    }
    
    private func handleUndo(_ action: UndoableAction) {
        onUndo?(action)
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

// MARK: - DoseUndoManager Extension for callbacks
extension DoseUndoManager {
    func setCallbacks(
        onCommit: @escaping (UndoableAction) -> Void,
        onUndo: @escaping (UndoableAction) -> Void
    ) {
        self.onCommit = onCommit
        self.onUndo = onUndo
    }
}
