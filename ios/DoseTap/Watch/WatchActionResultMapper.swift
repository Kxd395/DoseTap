import Foundation
import DoseCore
import os.log

private let mapperLog = Logger(subsystem: "com.dosetap.app", category: "WatchActionResultMapper")

@available(iOS 15.0, *)
enum WatchActionResultMapper {
    static func map(
        _ result: DoseActionCoordinator.ActionResult,
        kind: WatchCommandKind,
        decisionPhase: DoseWindowPhase,
        snoozeCount: Int,
        maxSnoozes: Int = DoseCore.DoseWindowConfig().maxSnoozes
    ) -> (outcome: WatchCommandOutcome, message: String) {
        switch result {
        case .success(let message):
            return (.committed, message)

        case .attentionRequired(let message):
            return (.committedAttention, message)

        case .retryRequired(let message):
            return (.failed(.persistence), message)

        case .needsConfirm(let type):
            switch type {
            case .workWake:
                return (.needsPhone(.workWakeWarning), "Work wake warning. Review it on iPhone before recording Dose 2.")
            case .earlyDose:
                return (.needsPhone(.earlyDose), "Early Dose 2 needs review on iPhone.")
            case .extraDose:
                return (.needsPhone(.extraDose), "Dose 2 is already recorded. An extra dose can only be recorded on iPhone.")
            case .outsideWindowOccurrence:
                return (.needsPhone(.outsideWindowOccurrence), "Outside-window occurrence needs review on iPhone.")
            case .afterSkip:
                return (.needsPhone(.afterSkip), "Dose 2 was skipped. Review on iPhone to correct.")
            case .dose1Record, .dose2Record, .skipDose:
                mapperLog.error("Watch mapper received unexpected unconsumed confirmation for kind=\(kind.rawValue, privacy: .private)")
                return (.failed(.persistence), "Confirmation could not be completed on iPhone. Open DoseTap to review.")
            }

        case .blocked(let reason):
            switch kind {
            case .confirmDose2 where decisionPhase == .dose1TimeUnknown,
                 .snooze where decisionPhase == .dose1TimeUnknown,
                 .skipDose2 where decisionPhase == .dose1TimeUnknown:
                return (.needsPhone(.dose1TimeUnknown), "Dose 1 time needs review on iPhone.")
            case .confirmDose2 where decisionPhase == .closed:
                return (.needsPhone(.expiredWindowResolution), "The Dose 2 window ended. Record the actual time or mark it missed on iPhone.")
            case .snooze where decisionPhase == .nearClose:
                return (.blocked(.snoozeNearClose), reason)
            case .snooze where snoozeCount >= maxSnoozes:
                return (.blocked(.snoozeLimit), reason)
            case .snooze where decisionPhase == .active:
                return (.blocked(.noAlarmToSnooze), reason)
            case .skipDose2 where decisionPhase == .beforeWindow:
                return (.blocked(.skipBeforeWindow), reason)
            default:
                return (.blocked(.policyBlocked), reason)
            }
        }
    }
}
