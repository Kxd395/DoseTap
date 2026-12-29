import Foundation

public struct WatchSessionBounds: Equatable, Sendable {
    public let sessionId: String
    public let sessionDate: String
    public let start: Date
    public let end: Date?

    public init(sessionId: String, sessionDate: String, start: Date, end: Date?) {
        self.sessionId = sessionId
        self.sessionDate = sessionDate
        self.start = start
        self.end = end
    }
}

public enum WatchSleepEventSessionDecision: Equatable, Sendable {
    case activeSession(sessionId: String, sessionDate: String)
    case closedSession(sessionId: String, sessionDate: String)
    case createCurrentSession(sessionDate: String)
    case reject(WatchDenialCode)
}

/// Evaluates where a watch-originated sleep event should attach based on the iPhone's
/// timezone, 18:00 rollover key, active session, and optional closed expected session.
public enum WatchSleepEventSessionPolicy {
    public static let closedSessionPreStartGraceSeconds: TimeInterval = 3600
    public static let closedSessionPostEndGraceSeconds: TimeInterval = 300

    public static func decide(
        occurredAt: Date,
        expectedSessionId: String?,
        activeSession: WatchSessionBounds?,
        expectedSessionRecord: WatchSessionBounds?,
        currentSessionKey: String,
        now: Date,
        timeZone: TimeZone,
        rolloverHour: Int = 18
    ) -> WatchSleepEventSessionDecision {
        // Row 1: future timestamp
        guard occurredAt.timeIntervalSince1970.isFinite,
              now.timeIntervalSince1970.isFinite,
              occurredAt <= now.addingTimeInterval(WatchCompanionSchema.maxFutureSkew) else {
            return .reject(.futureTimestamp)
        }

        // Row 2: too old (> 7 days)
        if now.timeIntervalSince(occurredAt) > WatchCompanionSchema.sleepEventMaxAge {
            return .reject(.tooOld)
        }

        let occurredKey = sessionKey(for: occurredAt, timeZone: timeZone, rolloverHour: rolloverHour)
        let nowKey = sessionKey(for: now, timeZone: timeZone, rolloverHour: rolloverHour)

        // Row 3: open active session A and expected == A.id
        if let active = activeSession, active.end == nil,
           let expected = expectedSessionId, expected == active.sessionId {
            return .activeSession(sessionId: active.sessionId, sessionDate: active.sessionDate)
        }

        // Row 4: open active session A, expected == nil, key(occurredAt) == A.sessionDate
        if let active = activeSession, active.end == nil,
           expectedSessionId == nil,
           occurredKey == active.sessionDate {
            return .activeSession(sessionId: active.sessionId, sessionDate: active.sessionDate)
        }

        // Rows 5, 6, 7: expected == X != A.id (or no open active session)
        if expectedSessionId != nil {
            guard let record = expectedSessionRecord else {
                // Row 7: deleted or missing session
                return .reject(.sessionNotFound)
            }
            guard let end = record.end else {
                // Non-active unclosed anomaly
                return .reject(.outsideSessionBounds)
            }
            let lowerBound = record.start.addingTimeInterval(-closedSessionPreStartGraceSeconds)
            let upperBound = end.addingTimeInterval(closedSessionPostEndGraceSeconds)
            if occurredAt >= lowerBound && occurredAt <= upperBound {
                // Row 5: valid closed session bounds
                return .closedSession(sessionId: record.sessionId, sessionDate: record.sessionDate)
            }
            // Row 6: outside bounds
            return .reject(.outsideSessionBounds)
        }

        // Row 8: no open session, expected == nil, key(occurredAt) == key(now) == currentSessionKey
        if activeSession == nil || activeSession?.end != nil {
            if occurredKey == nowKey && occurredKey == currentSessionKey {
                return .createCurrentSession(sessionDate: occurredKey)
            }
        }

        // Row 9: anything else
        return .reject(.noMatchingSession)
    }
}
