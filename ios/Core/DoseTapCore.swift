import Foundation
import Combine
#if canImport(SwiftUI)
import SwiftUI
#endif

// MARK: - Legacy Bridge Types
// This file provides compatibility types for the legacy SwiftUI app

public enum DoseStatus: Equatable {
    case noDose1
    case dose1TimeUnknown
    case beforeWindow
    case active
    case nearClose
    case closed
    case completed
    case finalizing  // User pressed Wake Up, awaiting morning check-in
    
    init(from phase: DoseWindowPhase) {
        switch phase {
        case .noDose1: self = .noDose1
        case .dose1TimeUnknown: self = .dose1TimeUnknown
        case .beforeWindow: self = .beforeWindow
        case .active: self = .active
        case .nearClose: self = .nearClose
        case .closed: self = .closed
        case .completed: self = .completed
        case .finalizing: self = .finalizing
        }
    }
}

// MARK: - Session Repository Protocol
// Allows DoseTapCore to delegate to the app's SessionRepository without tight coupling

@available(iOS 13.0, macOS 10.15, watchOS 6.0, tvOS 13.0, *)
public protocol DoseTapSessionStateProviding: AnyObject {
    var dose1Time: Date? { get }
    var dose2Time: Date? { get }
    var snoozeCount: Int { get }
    var doseWindowSnoozeLimit: Int { get }
    var dose2Skipped: Bool { get }
    var wakeFinalTime: Date? { get }
    var checkInCompleted: Bool { get }
    var isDose1TimeUnknown: Bool { get }
    var isDose2TimeUnknown: Bool { get }
    var sessionDidChange: PassthroughSubject<Void, Never> { get }
}

@available(iOS 13.0, macOS 10.15, watchOS 6.0, tvOS 13.0, *)
public extension DoseTapSessionStateProviding {
    var isDose1TimeUnknown: Bool { false }
    var isDose2TimeUnknown: Bool { false }
    var doseWindowSnoozeLimit: Int { DoseWindowConfig().maxSnoozes }
}

// MARK: - Core Bridge Class
// P0 FIX: Now delegates to SessionRepository for all state. No stored dose state.
// Provides an ObservableObject wrapper around the Core module for SwiftUI

#if canImport(SwiftUI)
@available(iOS 15.0, watchOS 8.0, macOS 12.0, *)
@MainActor
public class DoseTapCore: ObservableObject {
    // MARK: - State is now computed from repository (P0 FIX)
    
    /// Read-only session state provider set by the composition root.
    private var sessionRepository: DoseTapSessionStateProviding?
    
    /// Current status computed from repository state
    public var currentStatus: DoseStatus {
        let context = windowContext
        return DoseStatus(from: context.phase)
    }
    
    /// Full window context — use for snooze/skip state checks.
    /// All surfaces MUST use this instead of manual boolean checks per SSOT.
    public var windowContext: DoseWindowContext {
        let dose1Unknown = isDose1TimeUnknown
        let dose2Unknown = isDose2TimeUnknown
        return windowCalculator.context(
            dose1At: dose1Unknown ? nil : sessionRepository?.dose1Time,
            dose2TakenAt: dose2Unknown ? nil : sessionRepository?.dose2Time,
            dose2Skipped: sessionRepository?.dose2Skipped ?? false,
            snoozeCount: sessionRepository?.snoozeCount ?? 0,
            wakeFinalAt: sessionRepository?.wakeFinalTime,
            checkInCompleted: sessionRepository?.checkInCompleted ?? false,
            dose1TimeUnknown: dose1Unknown,
            dose2TimeUnknown: dose2Unknown
        )
    }
    
    /// Dose 1 time - computed from repository
    public var dose1Time: Date? {
        sessionRepository?.dose1Time
    }

    /// True when Dose 1 was logged without an exact/estimated time and only holds a synthetic ordering anchor (DOSETAP-124 / P0-01).
    public var isDose1TimeUnknown: Bool {
        sessionRepository?.isDose1TimeUnknown ?? false
    }

    /// True when Dose 2 was logged without an exact/estimated time and only holds a synthetic ordering anchor (DOSETAP-129 / P0-01).
    public var isDose2TimeUnknown: Bool {
        sessionRepository?.isDose2TimeUnknown ?? false
    }

    /// Measurable Dose 1 timestamp, or `nil` when absent or unknown-precision.
    public var measurableDose1Time: Date? {
        isDose1TimeUnknown ? nil : dose1Time
    }

    /// Measurable Dose 2 timestamp, or `nil` when absent or unknown-precision.
    public var measurableDose2Time: Date? {
        isDose2TimeUnknown ? nil : dose2Time
    }
    
    /// Dose 2 time - computed from repository
    public var dose2Time: Date? {
        sessionRepository?.dose2Time
    }
    
    /// Snooze count - computed from repository
    public var snoozeCount: Int {
        sessionRepository?.snoozeCount ?? 0
    }
    
    /// Is skipped - computed from repository
    public var isSkipped: Bool {
        sessionRepository?.dose2Skipped ?? false
    }
    
    private var windowCalculator: DoseWindowCalculator {
        let limit = sessionRepository?.doseWindowSnoozeLimit ?? DoseWindowConfig().maxSnoozes
        return DoseWindowCalculator(config: DoseWindowConfig(maxSnoozes: limit), now: nowProvider)
    }
    private let nowProvider: () -> Date
    private var repositoryObserver: AnyCancellable?
    
    public init() {
        self.nowProvider = Date.init
    }

    public init(now: @escaping () -> Date) {
        self.nowProvider = now
    }
    
    /// Set the session repository and observe changes
    public func setSessionRepository(_ repo: DoseTapSessionStateProviding) {
        self.sessionRepository = repo
        
        // Observe repository changes to trigger objectWillChange
        repositoryObserver = repo.sessionDidChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.objectWillChange.send()
            }
    }
}
#endif // canImport(SwiftUI)
