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
        urlRouter: URLRouter? = nil,
        flicButtonService: FlicButtonService? = nil
    ) {
        guard !didConfigureDoseCommands else { return }

        let urlRouter = urlRouter ?? URLRouter.shared
        let flicButtonService = flicButtonService ?? FlicButtonService.shared

        core.setSessionRepository(sessionRepository)
        doseCoordinator.eventLogger = eventLogger
        doseCoordinator.undoState = undoState
        doseCoordinator.sessionRepo = sessionRepository
        urlRouter.configure(core: core, eventLogger: eventLogger, coordinator: doseCoordinator)
        flicButtonService.configure(coordinator: doseCoordinator, undoState: undoState)
        WatchConnectivityBridge.shared.configure(container: self)
        alarmService.configureNotificationSnoozeHandler { [weak doseCoordinator] in
            guard let doseCoordinator else { return false }
            if case .success = await doseCoordinator.snooze(surface: .notificationAction) {
                return true
            }
            return false
        }
        setupUndoCallbacks()
        didConfigureDoseCommands = true
    }

    private func setupUndoCallbacks() {
        undoState.onCommit = { action in
            appContainerLog.info("Action committed: \(String(describing: action), privacy: .private)")
        }

        undoState.onUndo = { [weak self] action in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch action {
                case .takeDose1(let time):
                    if sessionRepository.clearDose1().isCommitted {
                        alarmService.cancelAllAlarms()
                        alarmService.clearDose2AlarmState()
                        appContainerLog.info("Undid Dose 1 taken at \(time, privacy: .private)")
                    } else {
                        appContainerLog.error("Dose 1 undo was not committed")
                        undoState.reportFailure("Dose 1 undo was not saved — edit tonight's doses in History.")
                    }

                case .takeDose2(let time):
                    let activeSessionId = sessionRepository.activeSessionId
                    if sessionRepository.clearDose2().isCommitted {
                        appContainerLog.info("Undid Dose 2 taken at \(time, privacy: .private)")
                        let reconcile = await doseCoordinator.reconcileActiveSessionRemindersAfterUndo(sessionId: activeSessionId)
                        if case .attentionRequired(let message) = reconcile {
                            undoState.reportFailure(message)
                        }
                    } else {
                        appContainerLog.error("Dose 2 undo was not committed")
                        undoState.reportFailure("Dose 2 undo was not saved — edit tonight's doses in History.")
                    }

                case .skipDose(let seq, _):
                    let activeSessionId = sessionRepository.activeSessionId
                    if sessionRepository.clearSkip().isCommitted {
                        appContainerLog.info("Undid skip of dose \(seq)")
                        let reconcile = await doseCoordinator.reconcileActiveSessionRemindersAfterUndo(sessionId: activeSessionId)
                        if case .attentionRequired(let message) = reconcile {
                            undoState.reportFailure(message)
                        }
                    } else {
                        appContainerLog.error("Dose skip undo was not committed")
                        undoState.reportFailure("Dose skip undo was not saved — edit tonight's doses in History.")
                    }

                case .snooze(let mins):
                    let restoredAlarm = await alarmService.undoSnooze(minutes: mins, dose1Time: sessionRepository.dose1TimeForReminders)
                    if restoredAlarm {
                        if sessionRepository.decrementSnoozeCount().isCommitted {
                            appContainerLog.info("Undid snooze of \(mins) minutes")
                        } else {
                            appContainerLog.error("Alarm restored but snooze-state undo was not committed")
                            undoState.reportFailure("Alarm restored, but snooze count could not be updated.")
                        }
                    } else {
                        appContainerLog.error("Failed to undo snooze of \(mins) minutes")
                        undoState.reportFailure("Snooze undo could not restore the prior alarm.")
                    }

                case .deleteEvent(let snapshot):
                    if eventLogger.restoreDeletedEvent(snapshot) {
                        appContainerLog.info("Undid delete of event \(snapshot.displayName, privacy: .private)")
                    } else {
                        appContainerLog.error("Event restoration was not committed")
                        undoState.reportFailure("Deleted event could not be restored.")
                    }
                }
            }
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
