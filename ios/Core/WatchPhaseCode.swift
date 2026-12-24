import Foundation

public enum WatchPhaseCode: String, Codable, Equatable, Sendable, CaseIterable {
    case noDose1
    case beforeWindow
    case active
    case nearClose
    case closed
    case completed
    case finalizing

    public init(_ phase: DoseWindowPhase) {
        switch phase {
        case .noDose1: self = .noDose1
        case .beforeWindow: self = .beforeWindow
        case .active: self = .active
        case .nearClose: self = .nearClose
        case .closed: self = .closed
        case .completed: self = .completed
        case .finalizing: self = .finalizing
        }
    }

    public var phase: DoseWindowPhase {
        switch self {
        case .noDose1: return .noDose1
        case .beforeWindow: return .beforeWindow
        case .active: return .active
        case .nearClose: return .nearClose
        case .closed: return .closed
        case .completed: return .completed
        case .finalizing: return .finalizing
        }
    }
}
