import Foundation
import DoseCore

enum WatchSheetRoute: Identifiable, Equatable {
    case review(WatchMedicationReview)
    case commandStatus

    var id: String {
        switch self {
        case .review(let review): return review.id.uuidString
        case .commandStatus: return "status"
        }
    }
}

typealias LiveCommandState = WatchLiveCommandState

struct ActiveUndoBanner: Equatable, Identifiable {
    let commandId: UUID
    let kind: WatchSleepEventKind
    let occurredAt: Date
    let expiresAt: Date

    var id: UUID { commandId }
}
