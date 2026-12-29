import SwiftUI
import DoseCore
import os.log

private let appContainerLog = Logger(subsystem: "com.dosetap.app", category: "AppContainer")

// MARK: - Date Provider
/// Protocol for injectable time source. Use `SystemDateProvider` in production,
/// inject a fixed/mock provider in tests.
protocol DateProviding: Sendable {
    func now() -> Date
}

/// Production date provider — returns the real system clock.
struct SystemDateProvider: DateProviding {
    func now() -> Date { Date() }
}

/// Fixed date provider for deterministic tests.
struct FixedDateProvider: DateProviding {
    let date: Date
    func now() -> Date { date }
}

// MARK: - App Container
/// Composition root for the app. Owns or references all key services.
///
/// **Migration plan** (incremental — do NOT rewrite everything at once):
/// 1. ✅ Created `AppContainer` with `DateProvider`.
/// 2. Pass `AppContainer` into `ContentView` via `.environmentObject()`.
/// 3. Replace `Date()` calls with `container.dateProvider.now()` one file at a time.
/// 4. Replace `.shared` singleton access with injected references one service at a time.
///
/// Each step compiles independently. Tests can inject `FixedDateProvider`.
@MainActor
final class AppContainer: ObservableObject {
    let dateProvider: DateProviding

    // Service references — currently forwarding to singletons.
    // Future: accept these via init parameters for testability.
    let core: DoseTapCore
    let eventLogger: EventLogger
    let undoState: UndoStateManager
    let sessionRepository: SessionRepository
    let settings: UserSettingsManager
    let healthKit: HealthKitService
    let alarmService: AlarmService
    let doseCoordinator: DoseActionCoordinator

    private var didConfigureDoseCommands = false

    init(
        dateProvider: DateProviding = SystemDateProvider(),
        core: DoseTapCore? = nil,
        eventLogger: EventLogger? = nil,
        undoState: UndoStateManager? = nil,
        sessionRepository: SessionRepository? = nil,
        settings: UserSettingsManager? = nil,
        healthKit: HealthKitService? = nil,
        alarmService: AlarmService? = nil
    ) {
        let resolvedCore = core ?? DoseTapCore()
        let resolvedEventLogger = eventLogger ?? .shared
        let resolvedUndoState = undoState ?? UndoStateManager()
        let resolvedSessionRepository = sessionRepository ?? .shared
        let resolvedAlarmService = alarmService ?? .shared

        self.dateProvider = dateProvider
        self.core = resolvedCore
        self.eventLogger = resolvedEventLogger
        self.undoState = resolvedUndoState
        self.sessionRepository = resolvedSessionRepository
        self.settings = settings ?? .shared
        self.healthKit = healthKit ?? .shared
        self.alarmService = resolvedAlarmService
        self.doseCoordinator = DoseActionCoordinator(
            core: resolvedCore,
            alarmService: resolvedAlarmService,
            dateProvider: dateProvider,
            eventLogger: resolvedEventLogger,
            undoState: resolvedUndoState,
            sessionRepo: resolvedSessionRepository
        )

        configureDoseCommandRoutes()
    }

    func configureDoseCommandRoutes(
        urlRouter: URLRouter? = nil
    ) {
        guard !didConfigureDoseCommands else { return }

        let urlRouter = urlRouter ?? URLRouter.shared

        core.setSessionRepository(sessionRepository)
        doseCoordinator.eventLogger = eventLogger
        doseCoordinator.undoState = undoState
        doseCoordinator.sessionRepo = sessionRepository
        urlRouter.configure(core: core, eventLogger: eventLogger, coordinator: doseCoordinator)
        #if DEBUG
        // Flic hardware SDK is stubbed and excluded from Release wiring (DOSETAP-121).
        FlicButtonService.shared.configure(coordinator: doseCoordinator, undoState: undoState)
        #endif
        #if !DOSETAP_IPHONE_ONLY
        WatchConnectivityBridge.shared.configure(container: self)
        #endif
        alarmService.configureNotificationSnoozeHandler { [weak doseCoordinator] in
            guard let doseCoordinator else { return false }
            if case .success = await doseCoordinator.snooze(surface: .notificationAction) {
                return true
            }
            return false
        }
        Self.setupUndoCallbacks(for: doseCoordinator)
        didConfigureDoseCommands = true
    }

    static func setupUndoCallbacks(for doseCoordinator: DoseActionCoordinator) {
        guard let undoState = doseCoordinator.undoState else { return }
        undoState.onCommit = { action in
            appContainerLog.info("Action committed: \(String(describing: action), privacy: .private)")
        }

        undoState.onUndo = { [weak doseCoordinator, weak undoState] action, target, priorAlarm in
            guard let doseCoordinator, let undoState, let sessionRepository = doseCoordinator.sessionRepo else { return false }
            let alarmService = doseCoordinator.alarmService
            let generation = sessionRepository.dataResetGeneration
            if case .deleteEvent(let snapshot) = action {
                guard doseCoordinator.eventLogger?.restoreDeletedEvent(snapshot) == true else {
                    undoState.reportFailure("Deleted event could not be restored.")
                    return false
                }
                return true
            }
            guard let target, sessionRepository.medicationUndo == target else { return false }
            if case .snooze = action {
                switch await alarmService.undoSnooze(target, in: sessionRepository) {
                case .restored:
                    return true
                case .unchanged:
                    undoState.reportFailure("Snooze not undone. Check Tonight for the current alarm.")
                    return false
                case .needsAlarmReview:
                    if generation == sessionRepository.dataResetGeneration, sessionRepository.activeSessionId == target.sessionId {
                        undoState.reportFailure("Snooze undone. Verify the alarm in Tonight.")
                    }
                    return true
                }
            }
            guard generation == sessionRepository.dataResetGeneration else { return false }
            if case .takeDose1 = action {
                let result = await doseCoordinator.undoRecentDose1(target)
                guard generation == sessionRepository.dataResetGeneration else { return false }
                switch result {
                case .success: return true
                case .attentionRequired(let message):
                    undoState.reportFailure(message)
                    return true
                default:
                    undoState.reportFailure("Undo was not saved. Review tonight's doses and reminders in History.")
                    return false
                }
            }
            guard alarmService.commitOutcomeUndo(target, prior: priorAlarm, in: sessionRepository) else {
                undoState.reportFailure("Undo was not saved — review tonight's doses and reminders in History.")
                return false
            }
            switch action {
            case .takeDose1: break // Already handled by the verified review path above.
            case .takeDose2, .skipDose:
                let reconcile = await doseCoordinator.reconcileActiveSessionRemindersAfterUndo(
                    sessionId: target.sessionId, target: target, priorAlarm: priorAlarm)
                guard generation == sessionRepository.dataResetGeneration else { return false }
                if case .attentionRequired(let message) = reconcile { undoState.reportFailure(message) }
            case .snooze, .deleteEvent: break
            }
            return true
        }
    }
}

// MARK: - Environment Key
private struct AppContainerKey: EnvironmentKey {
    static let defaultValue: AppContainer? = nil
}

extension EnvironmentValues {
    var appContainer: AppContainer? {
        get { self[AppContainerKey.self] }
        set { self[AppContainerKey.self] = newValue }
    }
}
