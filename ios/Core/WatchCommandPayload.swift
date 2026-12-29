import Foundation

public enum WatchCommandKind: String, Codable, Equatable, Sendable, CaseIterable {
    case logSleepEvent
    case undoSleepEvent
    case confirmDose1
    case confirmDose2
    case snooze
    case skipDose2
    case requestSnapshot

    public var isMedication: Bool {
        switch self {
        case .confirmDose1, .confirmDose2, .snooze, .skipDose2:
            return true
        case .logSleepEvent, .undoSleepEvent, .requestSnapshot:
            return false
        }
    }

    public var isQueueable: Bool {
        switch self {
        case .logSleepEvent, .undoSleepEvent:
            return true
        case .confirmDose1, .confirmDose2, .snooze, .skipDose2, .requestSnapshot:
            return false
        }
    }
}

public enum WatchSleepEventKind: String, Codable, Equatable, Sendable, CaseIterable {
    case bathroom = "bathroom"
    case water = "water"
    case wakeTemp = "wake_temp"
    case lightsOut = "lights_out"

    public var storageType: String { rawValue }

    public var displayName: String {
        switch self {
        case .bathroom: return "Bathroom"
        case .water: return "Water"
        case .wakeTemp: return "Brief Wake"
        case .lightsOut: return "Lights Out"
        }
    }

    public var iconName: String {
        switch self {
        case .bathroom: return "toilet.fill"
        case .water: return "drop.fill"
        case .wakeTemp: return "moon.zzz.fill"
        case .lightsOut: return "light.max"
        }
    }

    public var defaultCooldownSeconds: Int {
        switch self {
        case .bathroom: return 30
        case .water: return 30
        case .wakeTemp: return 60
        case .lightsOut: return 1800
        }
    }

    public var defaultColorHex: String {
        switch self {
        case .bathroom: return "#007AFF"
        case .water: return "#00CED1"
        case .wakeTemp: return "#5856D6"
        case .lightsOut: return "#5856D6"
        }
    }
}

public enum WatchDose1Reminder: Codable, Equatable, Sendable {
    case interval(minutes: Int)
    case noAlarm
}

public enum WatchCommandPayload: Codable, Equatable, Sendable {
    case sleepEvent(WatchSleepEventKind)
    case undoSleepEvent(targetCommandId: UUID)
    case dose1(reminder: WatchDose1Reminder)
    case dose2(wakeMethod: Dose2WakeKind)
    case snooze
    case skipDose2(userConfirmed: Bool)
    case snapshotRequest

    public var kind: WatchCommandKind {
        switch self {
        case .sleepEvent: return .logSleepEvent
        case .undoSleepEvent: return .undoSleepEvent
        case .dose1: return .confirmDose1
        case .dose2: return .confirmDose2
        case .snooze: return .snooze
        case .skipDose2: return .skipDose2
        case .snapshotRequest: return .requestSnapshot
        }
    }
}
