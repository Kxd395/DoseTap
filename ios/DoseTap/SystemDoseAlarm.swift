import Foundation
import AlarmKit
import AppIntents
import SwiftUI

enum SystemDoseAlarmError: LocalizedError {
    case permission, verification, cancelled, cleanup
    var errorDescription: String? {
        switch self {
        case .permission: return "Allow Alarms for DoseTap in iOS Settings, then retry the Dose 2 alarm."
        case .verification: return "iOS did not confirm the Dose 2 system alarm. Retry the alarm."
        case .cancelled: return "The Dose 2 system alarm was cancelled while scheduling."
        case .cleanup: return "iOS could not confirm cancellation. The alarm may still sound."
        }
    }
}

/// AlarmKit readback can have lower precision than the requested Date.
/// Keep the original instant in the diary. Accept only millisecond serialization
/// or a whole-second representation of that instant. A missing or shifted
/// alarm always needs repair.
enum SystemAlarmDeadline {
    static func matches(_ actual: Date?, _ requested: Date) -> Bool {
        guard let actual else { return false }
        let observed = actual.timeIntervalSince1970
        let expected = requested.timeIntervalSince1970
        guard observed.isFinite, expected.isFinite else { return false }
        if abs(observed - expected) <= 0.001 { return true }
        // Accept only the two possible integral representations. For a whole
        // second both bounds coincide, so a one-second shift still fails.
        return observed == expected.rounded(.down) || observed == expected.rounded(.up)
    }

    @available(iOS 26.0, *)
    static func fixed(_ schedule: Alarm.Schedule?, state: Alarm.State, includingAlerting: Bool = false) -> Date? {
        guard state == .scheduled || (includingAlerting && state == .alerting),
              case .fixed(let date) = schedule else { return nil }
        return date
    }
}

@MainActor
protocol SystemDoseAlarmScheduling: AnyObject {
    var authorizationDescription: String { get }
    func requestAuthorization() async throws
    func schedule(at date: Date) async throws
    func deadline(includingAlerting: Bool) throws -> Date?
    func containsAlarm() throws -> Bool
    func cancel() throws
    func cancelUnverifiedWrite() throws
}

extension SystemDoseAlarmScheduling {
    func deadline() throws -> Date? { try deadline(includingAlerting: false) }
    func containsAlarm() throws -> Bool { try deadline() != nil }
    func cancelUnverifiedWrite() throws { try cancel() }

    /// A write that cannot be read back must not leave an unverified alarm armed.
    func verifyScheduled(at date: Date) throws {
        do {
            guard SystemAlarmDeadline.matches(try deadline(), date) else { throw SystemDoseAlarmError.verification }
        } catch {
            do {
                try cancelUnverifiedWrite()
                guard try !containsAlarm() else { throw SystemDoseAlarmError.cleanup }
            } catch { throw SystemDoseAlarmError.cleanup }
            throw error
        }
    }
}

enum SystemDoseAlarmFactory {
    static let requestIdentifier = "6D6F7365-7461-4070-9000-000000000002"
    @MainActor static func make() -> (any SystemDoseAlarmScheduling)? {
        if #available(iOS 26.0, *) { return SystemDoseAlarmClient.shared }
        return nil
    }
    @MainActor static func makeTestAlarm() -> (any SystemDoseAlarmScheduling)? {
        if #available(iOS 26.0, *) { return SystemDoseAlarmClient.testAlarm }
        return nil
    }
}

@available(iOS 26.0, *)
struct DoseAlarmMetadata: AlarmMetadata {}

@available(iOS 26.0, *)
struct OpenDoseTapAlarmIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Open DoseTap"
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        URLRouter.shared.selectedTab = .tonight
        return .result()
    }
}

/// System delivery is separate from medication intent. No database access here.
@available(iOS 26.0, *)
@MainActor
final class SystemDoseAlarmClient: SystemDoseAlarmScheduling {
    static let shared = SystemDoseAlarmClient()
    static let testAlarm = SystemDoseAlarmClient(id: UUID(uuidString: "6D6F7365-7461-4070-9000-00000000FFFF")!, title: "DoseTap alarm test")
    static let identifier = UUID(uuidString: SystemDoseAlarmFactory.requestIdentifier)!
    private let manager = AlarmManager.shared
    private var generation: UInt = 0
    private let id: UUID
    private let title: LocalizedStringResource

    private init(id: UUID? = nil, title: LocalizedStringResource = "Dose 2 reminder") {
        self.id = id ?? Self.identifier
        self.title = title
    }

    var authorizationDescription: String {
        switch manager.authorizationState {
        case .authorized: return "Allowed — system alarms work while locked, including Silent and Focus."
        case .denied: return "Not allowed — enable Alarms for DoseTap in iOS Settings."
        case .notDetermined: return "Permission needed for locked-phone alarms."
        @unknown default: return "Alarm permission could not be verified."
        }
    }

    func requestAuthorization() async throws {
        if manager.authorizationState == .notDetermined { _ = try await manager.requestAuthorization() }
        guard manager.authorizationState == .authorized else { throw SystemDoseAlarmError.permission }
    }

    func containsAlarm() throws -> Bool {
        try manager.alarms.contains(where: { $0.id == id })
    }

    func deadline(includingAlerting: Bool) throws -> Date? {
        guard manager.authorizationState == .authorized else { throw SystemDoseAlarmError.permission }
        guard let alarm = try manager.alarms.first(where: { $0.id == id }) else { return nil }
        return SystemAlarmDeadline.fixed(alarm.schedule, state: alarm.state, includingAlerting: includingAlerting)
    }

    func schedule(at date: Date) async throws {
        let ticket = generation
        try await requestAuthorization()
        guard ticket == generation else { throw SystemDoseAlarmError.cancelled }
        if let existing = try manager.alarms.first(where: { $0.id == id }) {
            let scheduled = SystemAlarmDeadline.fixed(existing.schedule, state: existing.state)
            if SystemAlarmDeadline.matches(scheduled, date) { return }
            try manager.cancel(id: id)
        }
        let open = AlarmButton(text: "Open DoseTap", textColor: .white, systemImageName: "arrow.up.right")
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: title, secondaryButton: open, secondaryButtonBehavior: .custom)
        } else {
            alert = AlarmPresentation.Alert(title: title,
                stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"),
                secondaryButton: open, secondaryButtonBehavior: .custom)
        }
        let attributes = AlarmAttributes(presentation: AlarmPresentation(alert: alert), metadata: DoseAlarmMetadata(), tintColor: .blue)
        let configuration = AlarmManager.AlarmConfiguration.alarm(schedule: .fixed(date), attributes: attributes,
            secondaryIntent: OpenDoseTapAlarmIntent())
        _ = try await manager.schedule(id: id, configuration: configuration)
        guard ticket == generation else {
            try manager.cancel(id: id)
            throw SystemDoseAlarmError.cancelled
        }
        try verifyScheduled(at: date)
    }

    func cancel() throws {
        generation &+= 1
        if try containsAlarm() { try manager.cancel(id: id) }
        guard try !containsAlarm() else { throw SystemDoseAlarmError.cleanup }
    }

    func cancelUnverifiedWrite() throws {
        // After a successful write even a missing or unreadable entry requires
        // an explicit cancellation attempt. verifyScheduled checks absence.
        generation &+= 1
        try manager.cancel(id: id)
    }
}
