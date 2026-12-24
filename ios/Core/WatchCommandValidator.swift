import Foundation

public enum WatchCommandValidator {
    public static func validate(
        _ command: WatchCommand,
        transport: WatchTransport,
        receivedAt: Date
    ) -> WatchRejectCode? {
        guard command.schemaVersion == WatchCompanionSchema.version else {
            return .unsupportedSchema
        }
        guard command.kind == command.payload.kind else {
            return .kindPayloadMismatch
        }
        guard command.issuedAt.timeIntervalSince1970.isFinite,
              receivedAt.timeIntervalSince1970.isFinite else {
            return .malformed
        }
        guard command.issuedAt <= receivedAt.addingTimeInterval(WatchCompanionSchema.maxFutureSkew) else {
            return .futureIssuedAt
        }

        if command.kind.isMedication {
            guard transport == .live else {
                return .liveTransportRequired
            }
            let maxAge = command.kind == .snooze
                ? WatchCompanionSchema.snoozeCommandMaxAge
                : WatchCompanionSchema.liveDoseCommandMaxAge
            let age = receivedAt.timeIntervalSince(command.issuedAt)
            if age > maxAge {
                return .expired
            }
        }

        switch command.payload {
        case .sleepEvent:
            guard let occurredAt = command.occurredAt, occurredAt.timeIntervalSince1970.isFinite else {
                return .missingOccurrence
            }
            if occurredAt > command.issuedAt.addingTimeInterval(1.0) {
                return .futureIssuedAt
            }

        case .undoSleepEvent(let targetCommandId):
            if targetCommandId == command.commandId {
                return .malformed
            }

        case .dose1(let reminder):
            if case .interval(let minutes) = reminder,
               !WatchCompanionSchema.validDose1Targets.contains(minutes) {
                return .invalidReminderInterval
            }

        case .dose2:
            break

        case .snooze:
            break

        case .skipDose2(let userConfirmed):
            if !userConfirmed {
                return .confirmationMissing
            }

        case .snapshotRequest:
            break
        }

        return nil
    }
}
