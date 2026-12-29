import Foundation

public enum WatchHandoffReason: String, Codable, Equatable, Sendable, CaseIterable {
    case workWakeWarning
    case earlyDose
    case extraDose
    case expiredWindowResolution
    case outsideWindowOccurrence
    case afterSkip
    case dose1TimeUnknown
    case morningCheckIn
    case sessionBoundary
    case phoneReviewInProgress
}

public enum WatchDenialCode: String, Codable, Equatable, Sendable, CaseIterable {
    case policyBlocked
    case snoozeLimit
    case snoozeNearClose
    case snoozeUnavailable
    case noAlarmToSnooze
    case skipBeforeWindow
    case phoneLocked
    case dose1Unavailable
    case sessionNotFound
    case noMatchingSession
    case outsideSessionBounds
    case futureTimestamp
    case tooOld
    case undoWindowExpired
    case undoTargetMissing
    case cancelledByUndo
}

public enum WatchStaleReason: String, Codable, Equatable, Sendable, CaseIterable {
    case sessionChanged
    case dose1AlreadyRecorded
    case dose1Changed
    case dose2AlreadyRecorded
    case dose2AlreadySkipped
    case snoozeCountChanged
    case interruptedReviewOnPhone
}

public enum WatchRetryCode: String, Codable, Equatable, Sendable, CaseIterable {
    case phoneStorageUnavailable
    case phoneNotConfigured
}

public enum WatchFailureCode: String, Codable, Equatable, Sendable, CaseIterable {
    case persistence
}

public enum WatchRejectCode: String, Codable, Equatable, Sendable, CaseIterable, Error {
    case unsupportedSchema
    case malformed
    case kindPayloadMismatch
    case payloadTooLarge
    case futureIssuedAt
    case expired
    case liveTransportRequired
    case confirmationMissing
    case invalidReminderInterval
    case missingOccurrence
}

public enum WatchCommandOutcome: Codable, Equatable, Sendable {
    case committed
    case committedAttention
    case alreadyApplied
    case needsPhone(WatchHandoffReason)
    case blocked(WatchDenialCode)
    case stale(WatchStaleReason)
    case retryLater(WatchRetryCode)
    case failed(WatchFailureCode)
    case rejected(WatchRejectCode)

    public var isStoredInLedger: Bool {
        if case .retryLater = self { return false }
        return true
    }

    public var isSuccessLike: Bool {
        switch self {
        case .committed, .committedAttention, .alreadyApplied:
            return true
        case .needsPhone, .blocked, .stale, .retryLater, .failed, .rejected:
            return false
        }
    }

    public var isDismissibleFailure: Bool {
        switch self {
        case .blocked, .rejected, .failed:
            return true
        case .committed, .committedAttention, .alreadyApplied, .needsPhone, .stale, .retryLater:
            return false
        }
    }
}
