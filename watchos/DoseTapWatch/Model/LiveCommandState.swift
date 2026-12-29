import Foundation
import DoseCore

enum WatchSheetRoute: Identifiable, Equatable {
    case dose1Confirm
    case dose2Confirm
    case skipConfirm(isClosedPhase: Bool)
    case commandStatus

    var id: String {
        switch self {
        case .dose1Confirm: return "dose1"
        case .dose2Confirm: return "dose2"
        case .skipConfirm(let closed): return closed ? "skip-closed" : "skip-open"
        case .commandStatus: return "status"
        }
    }
}

enum LiveCommandState: Equatable {
    case sending(commandId: UUID, kind: WatchCommandKind, issuedAt: Date)
    case result(WatchCommandAck)
    case unknown(commandId: UUID, kind: WatchCommandKind, issuedAt: Date)
}

struct ActiveUndoBanner: Equatable, Identifiable {
    let commandId: UUID
    let kind: WatchSleepEventKind
    let occurredAt: Date
    let expiresAt: Date

    var id: UUID { commandId }
}
