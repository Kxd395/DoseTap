// DoseTapIntents.swift — P2-2 Siri Shortcuts / AppIntents
// Requires iOS 16+ AppIntents framework.
import AppIntents
import DoseCore
import Foundation
import os.log

private let intentLog = Logger(subsystem: "com.dosetap.app", category: "AppIntents")

// MARK: - Canonical Dose Status Intent Formatting (DOSETAP-105)

struct DoseStatusIntentSnapshot: Sendable {
    let dose1Time: Date?
    let dose2Time: Date?
    let dose2Skipped: Bool
    let snoozeCount: Int
    let wakeFinalTime: Date?
    let checkInCompleted: Bool
    let dose1NonExact: Bool
    let dose2NonExact: Bool
    let storageUnavailable: Bool
    let historyReviewRequired: Bool
    let dose1TimeUnknown: Bool
    let dose2TimeUnknown: Bool

    init(
        dose1Time: Date?,
        dose2Time: Date?,
        dose2Skipped: Bool,
        snoozeCount: Int,
        wakeFinalTime: Date?,
        checkInCompleted: Bool,
        dose1NonExact: Bool,
        dose2NonExact: Bool,
        storageUnavailable: Bool = false,
        historyReviewRequired: Bool = false,
        dose1TimeUnknown: Bool = false,
        dose2TimeUnknown: Bool = false
    ) {
        self.dose1Time = dose1Time
        self.dose2Time = dose2Time
        self.dose2Skipped = dose2Skipped
        self.snoozeCount = snoozeCount
        self.wakeFinalTime = wakeFinalTime
        self.checkInCompleted = checkInCompleted
        self.dose1NonExact = dose1NonExact
        self.dose2NonExact = dose2NonExact
        self.storageUnavailable = storageUnavailable
        self.historyReviewRequired = historyReviewRequired
        self.dose1TimeUnknown = dose1TimeUnknown
        self.dose2TimeUnknown = dose2TimeUnknown
    }

    @MainActor
    static func read(from repo: SessionRepository) -> DoseStatusIntentSnapshot {
        repo.refreshForTimeChange()
        let activeEvents = repo.checkedActiveDoseEvents
        let dose1TimeUnknown = repo.isDose1TimeUnknown
        let dose2TimeUnknown = repo.isDose2TimeUnknown
        let dose1NonExact = dose1TimeUnknown || activeEvents.contains {
            CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 && $0.hasNonExactOccurrenceTime
        }
        let dose2NonExact = dose2TimeUnknown || activeEvents.contains {
            CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2 && $0.hasNonExactOccurrenceTime
        }
        return DoseStatusIntentSnapshot(
            dose1Time: repo.measurableDose1Time,
            dose2Time: repo.measurableDose2Time,
            dose2Skipped: repo.dose2Skipped,
            snoozeCount: repo.snoozeCount,
            wakeFinalTime: repo.wakeFinalTime,
            checkInCompleted: repo.checkInCompleted,
            dose1NonExact: dose1NonExact,
            dose2NonExact: dose2NonExact,
            storageUnavailable: repo.lastStorageReadFailed,
            historyReviewRequired: repo.hasUnprojectedMedicationEvidence,
            dose1TimeUnknown: dose1TimeUnknown,
            dose2TimeUnknown: dose2TimeUnknown
        )
    }
}

enum DoseStatusIntentFormatter {
    static func dialog(
        for snapshot: DoseStatusIntentSnapshot,
        now: Date,
        config: DoseCore.DoseWindowConfig = DoseCore.DoseWindowConfig()
    ) -> String {
        if snapshot.storageUnavailable {
            return "DoseTap cannot read your medication log right now. Open DoseTap to check tonight's status."
        }

        if snapshot.historyReviewRequired {
            return "Tonight has a medication record in History. Open DoseTap to review it before continuing."
        }

        let measurableDose1 = snapshot.dose1TimeUnknown ? nil : snapshot.dose1Time
        let measurableDose2 = snapshot.dose2TimeUnknown ? nil : snapshot.dose2Time
        let hasDose1 = snapshot.dose1Time != nil || snapshot.dose1TimeUnknown
        let hasDose2 = snapshot.dose2Time != nil || snapshot.dose2TimeUnknown

        let context = DoseWindowCalculator(config: config, now: { now }).context(
            dose1At: measurableDose1,
            dose2TakenAt: measurableDose2,
            dose2Skipped: snapshot.dose2Skipped,
            snoozeCount: snapshot.snoozeCount,
            wakeFinalAt: snapshot.wakeFinalTime,
            checkInCompleted: snapshot.checkInCompleted,
            dose1TimeUnknown: snapshot.dose1TimeUnknown,
            dose2TimeUnknown: snapshot.dose2TimeUnknown
        )

        switch context.phase {
        case .noDose1:
            return "No dose logged tonight. Dose 1 hasn't been recorded yet."

        case .dose1TimeUnknown:
            return "Dose 1 is logged with an unconfirmed time. Open DoseTap to review tonight's doses."

        case .beforeWindow:
            if snapshot.dose1NonExact {
                return "Dose 1 is logged with an unconfirmed time. Open DoseTap to review tonight's timing."
            }
            let elapsedSec = max(0, context.elapsedSinceDose1 ?? 0)
            let elapsed = Int(elapsedSec / 60)
            let opensInSec: TimeInterval
            if case .waitingUntilEarliest(let remaining) = context.primary {
                opensInSec = remaining
            } else {
                opensInSec = max(0, Double(config.minIntervalMin) * 60 - elapsedSec)
            }
            let opensIn = max(1, Int(ceil(opensInSec / 60)))
            return "Dose 1 logged \(elapsed) minutes ago. The Dose 2 window opens in \(opensIn) minutes."

        case .active, .nearClose:
            if snapshot.dose1NonExact {
                return "Dose 1 is logged with an unconfirmed time. Open DoseTap to review tonight's timing."
            }
            let remaining = max(0, context.remainingToMax.map { Int($0 / 60) } ?? 0)
            if context.phase == .nearClose {
                return "The Dose 2 window is nearing close with \(remaining) minutes remaining. Open DoseTap to log Dose 2 or mark skipped."
            }
            return "The Dose 2 window is open with \(remaining) minutes remaining. Open DoseTap to log Dose 2."

        case .closed:
            if snapshot.dose1NonExact {
                return "Dose 1 is logged with an unconfirmed time. Open DoseTap to review tonight's record."
            }
            let elapsed = max(config.maxIntervalMin, context.elapsedSinceDose1.map { Int($0 / 60) } ?? config.maxIntervalMin)
            return "The Dose 2 window has closed (\(elapsed) minutes since Dose 1). Open DoseTap to record what happened or mark Dose 2 skipped."

        case .finalizing:
            if snapshot.dose2Skipped {
                return "Dose 1 logged and Dose 2 marked skipped. Tonight's session is ready for morning check-in."
            }
            guard hasDose1, hasDose2 else {
                if hasDose1 {
                    return (snapshot.dose1NonExact || snapshot.dose1TimeUnknown)
                        ? "Dose 1 is logged with an unconfirmed time and Dose 2 has not been recorded. Open DoseTap to review tonight's doses."
                        : "Dose 1 is logged and Dose 2 has not been recorded. Open DoseTap to review tonight's doses."
                }
                return "No doses are recorded for tonight. Open DoseTap to review or complete morning check-in."
            }
            if snapshot.dose1NonExact || snapshot.dose2NonExact || snapshot.dose1TimeUnknown || snapshot.dose2TimeUnknown {
                return "Both doses are logged for tonight with an unconfirmed time. Ready for morning check-in."
            }
            guard let d1 = measurableDose1, let d2 = measurableDose2 else {
                return "Both doses are logged for tonight with an unconfirmed time. Ready for morning check-in."
            }
            let interval = TimeIntervalMath.minutesBetween(start: d1, end: d2)
            return "Both doses logged with a \(interval)-minute interval. Ready for morning check-in."

        case .completed:
            if snapshot.dose2Skipped {
                return "Dose 1 logged and Dose 2 marked skipped for tonight."
            }
            guard hasDose1, hasDose2 else {
                if hasDose1 {
                    return (snapshot.dose1NonExact || snapshot.dose1TimeUnknown)
                        ? "Dose 1 is logged with an unconfirmed time and Dose 2 has not been recorded. Open DoseTap to review tonight's record."
                        : "Dose 1 is logged and Dose 2 has not been recorded. Open DoseTap to review tonight's record."
                }
                return "Tonight's session is complete."
            }
            if snapshot.dose1NonExact || snapshot.dose2NonExact || snapshot.dose1TimeUnknown || snapshot.dose2TimeUnknown {
                return "Both doses are logged for tonight. Exact interval is unavailable because a dose time was unconfirmed."
            }
            guard let d1 = measurableDose1, let d2 = measurableDose2 else {
                return "Both doses are logged for tonight. Exact interval is unavailable because a dose time was unconfirmed."
            }
            let interval = TimeIntervalMath.minutesBetween(start: d1, end: d2)
            return "Both doses logged for tonight. Interval was \(interval) minutes."
        }
    }
}

// MARK: - Check Dose Status Intent

struct CheckDoseStatusIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var title: LocalizedStringResource = "Check Dose Status"
    static var description = IntentDescription("Check your current dosing status and remaining window time.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let repo = SessionRepository.shared
        let snapshot = DoseStatusIntentSnapshot.read(from: repo)
        let config = DoseCore.DoseWindowConfig(maxSnoozes: UserSettingsManager.shared.maxSnoozes)
        let message = DoseStatusIntentFormatter.dialog(for: snapshot, now: repo.clock(), config: config)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - Sleep Event Type Enum

enum SleepEventTypeEnum: String, AppEnum {
    case bathroom = "bathroom"
    case anxiety = "anxiety"
    case briefWake = "brief_wake"
    case lightsOut = "lights_out"
    case wakeFinal = "wake_final"
    
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Sleep Event Type"
    static var caseDisplayRepresentations: [SleepEventTypeEnum: DisplayRepresentation] = [
        .bathroom: "Bathroom",
        .anxiety: "Anxiety",
        .briefWake: "Brief Wake",
        .lightsOut: "Lights Out",
        .wakeFinal: "Wake Final"
    ]
}

// MARK: - Log Event Intent

struct LogSleepEventIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var title: LocalizedStringResource = "Log Sleep Event"
    static var description = IntentDescription("Log a sleep event like bathroom, anxiety, or brief wake.")

    @Parameter(title: "Event Type")
    var eventType: SleepEventTypeEnum

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let repo = SessionRepository.shared
        var cleanupWarning: String?
        let saved = try await Self.record(eventType, in: repo, logger: .shared, finalWakeCommitted: { sessionId, wakeTime in
            let cleanup = await AlarmService.shared.completeFinalWake(in: repo, sessionId: sessionId,
                                                                      wakeTime: wakeTime, fromWakeLog: true)
            if cleanup == .unverified { cleanupWarning = AlarmService.finalWakeWarning }
        }) {
            let prompt: IntentDialog = "Log your final wake and end this sleep session?"
            if #available(iOS 18.0, *) {
                try await requestConfirmation(dialog: prompt)
            } else {
                try await requestConfirmation(result: .result(dialog: prompt))
            }
        }
        guard saved else {
            return .result(dialog: "Event not saved. Try again in DoseTap.")
        }
        if let cleanupWarning {
            return .result(dialog: IntentDialog(stringLiteral: cleanupWarning))
        }
        intentLog.info("Siri logged a sleep event")
        return .result(dialog: "Logged \(EventType(eventType.rawValue).displayName).")
    }

    @MainActor
    static func record(_ event: SleepEventTypeEnum, in repo: SessionRepository, logger: EventLogger,
                       finalWakeCommitted: @MainActor (String?, Date?) async -> Void = { _, _ in },
                       confirmFinalWake: () async throws -> Void) async throws -> Bool {
        // A background shortcut can outlive the treatment day or a restore.
        repo.refreshForTimeChange()
        guard !repo.lastStorageReadFailed, !repo.hasUnprojectedMedicationEvidence else { return false }
        let name = EventType(event.rawValue).displayName
        guard !logger.isOnCooldown(name) else { return false }
        if event == .wakeFinal {
            let session = repo.currentSessionIdString(), revision = repo.dataResetGeneration
            guard repo.wakeFinalTime == nil, !repo.checkInCompleted else { return false }
            try await confirmFinalWake()
            repo.refreshForTimeChange()
            guard !repo.lastStorageReadFailed, !repo.hasUnprojectedMedicationEvidence,
                  repo.currentSessionIdString() == session, repo.dataResetGeneration == revision,
                  repo.wakeFinalTime == nil, !repo.checkInCompleted else { return false }
        }
        let interval = event == .wakeFinal ? EventLogger.finalWakeCooldown : UserSettingsManager.shared.cooldown(for: name)
        let saved = logger.logEvent(name: name, color: .gray, cooldownSeconds: interval)
        if saved, event == .wakeFinal {
            // Bind cleanup to this commit before another actor turn can switch nights.
            await finalWakeCommitted(repo.activeSessionId, repo.wakeFinalTime)
        }
        return saved
    }
}

// MARK: - Shortcuts Provider

struct DoseTapShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckDoseStatusIntent(),
            phrases: [
                "Check my dose status in \(.applicationName)",
                "What's my dose status in \(.applicationName)",
                "How's my dosing tonight in \(.applicationName)"
            ],
            shortTitle: "Dose Status",
            systemImageName: "pills.fill"
        )
        AppShortcut(
            intent: LogSleepEventIntent(),
            phrases: [
                "Log a sleep event in \(.applicationName)",
                "Log \(\.$eventType) in \(.applicationName)"
            ],
            shortTitle: "Log Event",
            systemImageName: "list.bullet"
        )
    }
}
