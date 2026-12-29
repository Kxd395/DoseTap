import Foundation

public struct WatchLinkState: Equatable, Sendable {
    public let isReachable: Bool
    public let companionInstalled: Bool
    public let lastSnapshotReceivedAt: Date?
    public let awaitingRefresh: Bool
    public let refreshedDuringCurrentActivation: Bool

    public init(
        isReachable: Bool,
        companionInstalled: Bool = true,
        lastSnapshotReceivedAt: Date? = nil,
        awaitingRefresh: Bool = false,
        refreshedDuringCurrentActivation: Bool = false
    ) {
        self.isReachable = isReachable
        self.companionInstalled = companionInstalled
        self.lastSnapshotReceivedAt = lastSnapshotReceivedAt
        self.awaitingRefresh = awaitingRefresh
        self.refreshedDuringCurrentActivation = refreshedDuringCurrentActivation
    }
}

public enum WatchSyncFreshness: Equatable, Sendable {
    case live(syncedAt: Date)
    case checking
    case cached(asOf: Date)
    case stale(lastSyncedAt: Date?)
    case companionNotInstalled
    case timezoneChanged
}

public enum WatchDoseControl: Equatable, Sendable {
    case dose1Available
    case blockedByPriorReview(WatchHandoffReason)
    case waitingBeforeWindow(opensAt: Date, remaining: TimeInterval)
    case dose2Available(closesAt: Date, remaining: TimeInterval, isNearClose: Bool)
    case requiresPhone(WatchHandoffReason, closedAt: Date? = nil, elapsedPastClose: TimeInterval? = nil)
    case completedTaken(dose2At: Date?, intervalSeconds: TimeInterval?)
    case completedSkipped
    case completedCheckIn
    case finalizing
    case checkingPhone
    case phoneRequired(message: String)
}

public enum WatchSnoozeControl: Equatable, Sendable {
    case enabled(durationMinutes: Int)
    case disabled(reason: String)
    case hidden
}

public enum WatchSkipControl: Equatable, Sendable {
    case enabled(label: String, isClosedPhase: Bool)
    case disabled(reason: String)
    case hidden
}

public enum WatchBathroomSyncBadge: Equatable, Sendable {
    case ready
    case saved
    case queued(count: Int)
    case failed(count: Int)
    case cooldown(remainingSeconds: Int)
}

public struct WatchBathroomTileState: Equatable, Sendable {
    public let tonightCount: Int
    public let lastBathroomTime: Date?
    public let cooldownRemainingSeconds: Int
    public let badge: WatchBathroomSyncBadge
    public let isInteractive: Bool

    public init(
        tonightCount: Int,
        lastBathroomTime: Date?,
        cooldownRemainingSeconds: Int,
        badge: WatchBathroomSyncBadge,
        isInteractive: Bool
    ) {
        self.tonightCount = tonightCount
        self.lastBathroomTime = lastBathroomTime
        self.cooldownRemainingSeconds = cooldownRemainingSeconds
        self.badge = badge
        self.isInteractive = isInteractive
    }
}

public struct WatchNightPresentation: Equatable, Sendable {
    public let syncState: WatchSyncFreshness
    public let canSendMedication: Bool
    public let phase: DoseWindowPhase?
    public let canonicalContext: DoseWindowContext?
    public let phaseTitle: String
    public let countdownTarget: Date?
    public let countdownRemainingSeconds: TimeInterval?
    public let opensAt: Date?
    public let closesAt: Date?
    public let doseControl: WatchDoseControl
    public let snoozeControl: WatchSnoozeControl
    public let skipControl: WatchSkipControl
    public let showSkipButtonInUI: Bool
    public let bathroomTile: WatchBathroomTileState
    public let isDeepNight: Bool

    public static func make(
        snapshot: WatchSessionSnapshot?,
        now: Date,
        link: WatchLinkState,
        watchTimeZone: TimeZone,
        queue: WatchPendingQueue,
        localLastBathroom: Date?
    ) -> WatchNightPresentation {
        let bathroomTile = makeBathroomTile(
            snapshot: snapshot,
            now: now,
            queue: queue,
            localLastBathroom: localLastBathroom
        )

        if !link.companionInstalled {
            return WatchNightPresentation(
                syncState: .companionNotInstalled,
                canSendMedication: false,
                phase: nil,
                canonicalContext: nil,
                phaseTitle: "Install DoseTap on iPhone",
                countdownTarget: nil,
                countdownRemainingSeconds: nil,
                opensAt: nil,
                closesAt: nil,
                doseControl: .phoneRequired(message: "Open DoseTap on iPhone."),
                snoozeControl: .hidden,
                skipControl: .hidden,
                showSkipButtonInUI: false,
                bathroomTile: bathroomTile,
                isDeepNight: false
            )
        }

        guard let snapshot else {
            let syncState: WatchSyncFreshness = link.awaitingRefresh ? .checking : .stale(lastSyncedAt: link.lastSnapshotReceivedAt)
            return WatchNightPresentation(
                syncState: syncState,
                canSendMedication: false,
                phase: nil,
                canonicalContext: nil,
                phaseTitle: link.awaitingRefresh ? "Checking iPhone…" : "No recent iPhone data",
                countdownTarget: nil,
                countdownRemainingSeconds: nil,
                opensAt: nil,
                closesAt: nil,
                doseControl: link.awaitingRefresh ? .checkingPhone : .phoneRequired(message: "Open DoseTap on iPhone."),
                snoozeControl: .hidden,
                skipControl: .hidden,
                showSkipButtonInUI: false,
                bathroomTile: bathroomTile,
                isDeepNight: false
            )
        }

        let referenceSyncTime = min(snapshot.generatedAt, link.lastSnapshotReceivedAt ?? snapshot.generatedAt)
        let snapshotAge = max(0, now.timeIntervalSince(referenceSyncTime))
        let phoneTZ = TimeZone(identifier: snapshot.timezoneIdentifier) ?? watchTimeZone
        let expectedSessionKey = sessionKey(for: now, timeZone: phoneTZ, rolloverHour: 18)
        let sessionKeyMatches = snapshot.phoneSessionKey == expectedSessionKey
        let watchOffsetMinutes = watchTimeZone.secondsFromGMT(for: now) / 60
        let timezoneChanged = watchOffsetMinutes != snapshot.timezoneOffsetMinutes
        let isFreshForMedication = snapshotAge <= WatchCompanionSchema.freshSnapshotAge || link.refreshedDuringCurrentActivation
        let isStaleAge = snapshotAge > WatchCompanionSchema.staleSnapshotAge

        let syncState: WatchSyncFreshness
        if timezoneChanged {
            syncState = .timezoneChanged
        } else if link.awaitingRefresh {
            syncState = .checking
        } else if !sessionKeyMatches || isStaleAge {
            syncState = .stale(lastSyncedAt: referenceSyncTime)
        } else if !link.isReachable || !isFreshForMedication {
            syncState = .cached(asOf: referenceSyncTime)
        } else {
            syncState = .live(syncedAt: referenceSyncTime)
        }

        let canSendMedication = link.companionInstalled
            && link.isReachable
            && !link.awaitingRefresh
            && isFreshForMedication
            && sessionKeyMatches
            && !timezoneChanged

        // Stale or session-mismatched snapshot displays honest stale state; Bathroom remains enabled.
        if case .stale = syncState {
            return WatchNightPresentation(
                syncState: syncState,
                canSendMedication: false,
                phase: nil,
                canonicalContext: nil,
                phaseTitle: "No recent iPhone data",
                countdownTarget: nil,
                countdownRemainingSeconds: nil,
                opensAt: nil,
                closesAt: nil,
                doseControl: .phoneRequired(message: "Open DoseTap on iPhone."),
                snoozeControl: .hidden,
                skipControl: .hidden,
                showSkipButtonInUI: false,
                bathroomTile: bathroomTile,
                isDeepNight: snapshot.nightModeActive
            )
        }

        // Phone review can represent evidence outside the active projection.
        // An empty payload in that case must never advertise Dose 1 as ready.
        if snapshot.isSessionBlockedByPriorReview, !snapshot.dose1Recorded,
           let reason = snapshot.blockedReason, reason != .morningCheckIn {
            return WatchNightPresentation(
                syncState: syncState, canSendMedication: false, phase: nil, canonicalContext: nil,
                phaseTitle: "Review on iPhone", countdownTarget: nil, countdownRemainingSeconds: nil,
                opensAt: nil, closesAt: nil, doseControl: .blockedByPriorReview(reason),
                snoozeControl: .hidden, skipControl: .hidden, showSkipButtonInUI: false,
                bathroomTile: bathroomTile, isDeepNight: snapshot.nightModeActive
            )
        }

        let dose1TimeUnknown = snapshot.dose1TimeUnknown || (snapshot.dose1Recorded && snapshot.dose1Time == nil)
        let dose2TimeUnknown = snapshot.dose2TimeUnknown || (snapshot.dose2Recorded && snapshot.dose2Time == nil)
        let measurableDose1 = dose1TimeUnknown ? nil : snapshot.dose1Time
        let measurableDose2 = dose2TimeUnknown ? nil : snapshot.dose2Time

        let config = DoseWindowConfig(maxSnoozes: snapshot.maxSnoozes)
        let calculator = DoseWindowCalculator(config: config, now: { now })
        let context = calculator.context(
            dose1At: measurableDose1,
            dose2TakenAt: measurableDose2,
            dose2Skipped: snapshot.dose2Skipped,
            snoozeCount: snapshot.snoozeCount,
            wakeFinalAt: snapshot.wakeFinalTime,
            checkInCompleted: snapshot.checkInCompleted,
            dose1TimeUnknown: dose1TimeUnknown,
            dose2TimeUnknown: dose2TimeUnknown
        )

        let opensAt = measurableDose1?.addingTimeInterval(Double(config.minIntervalMin) * 60)
        let closesAt = measurableDose1?.addingTimeInterval(Double(config.maxIntervalMin) * 60)

        let phaseTitle: String
        let countdownTarget: Date?
        let countdownRemaining: TimeInterval?

        switch context.phase {
        case .noDose1:
            phaseTitle = "Ready for Dose 1"
            countdownTarget = nil
            countdownRemaining = nil
        case .dose1TimeUnknown:
            phaseTitle = "Dose 1 time needs review"
            countdownTarget = nil
            countdownRemaining = nil
        case .beforeWindow:
            phaseTitle = "Dose 2 window opens"
            countdownTarget = opensAt
            countdownRemaining = opensAt.map { max(0, $0.timeIntervalSince(now)) }
        case .active:
            phaseTitle = "Dose 2 window open"
            countdownTarget = closesAt
            countdownRemaining = context.remainingToMax.map { max(0, $0) }
        case .nearClose:
            phaseTitle = "Window closing"
            countdownTarget = closesAt
            countdownRemaining = context.remainingToMax.map { max(0, $0) }
        case .closed:
            phaseTitle = "Dose 2 not recorded"
            countdownTarget = nil
            countdownRemaining = nil
        case .completed:
            if snapshot.checkInCompleted {
                phaseTitle = "Night complete"
            } else if snapshot.dose2Skipped {
                phaseTitle = "Dose 2 skipped"
            } else {
                phaseTitle = "Dose 2 recorded"
            }
            countdownTarget = nil
            countdownRemaining = nil
        case .finalizing:
            phaseTitle = "Wake logged"
            countdownTarget = nil
            countdownRemaining = nil
        }

        let doseControl: WatchDoseControl
        let snoozeControl: WatchSnoozeControl
        let skipControl: WatchSkipControl
        let showSkipButtonInUI: Bool

        // Canonical snooze & skip state derived directly from DoseWindowContext / DoseRegistrationPolicy.
        let canonicalSkipState = context.skip
        let canonicalSnoozeState = context.snooze

        let effectiveCanSendMedication = canSendMedication && context.phase != .dose1TimeUnknown

        if !effectiveCanSendMedication {
            let blockedMessage: String
            switch syncState {
            case .checking:
                doseControl = .checkingPhone
            case .timezoneChanged:
                doseControl = .phoneRequired(message: "Time zone changed — syncing with iPhone.")
            default:
                blockedMessage = "iPhone required · Nothing can be recorded from the watch right now."
                // Keep completed/finalizing/unknown informational states visible even offline.
                switch context.phase {
                case .dose1TimeUnknown:
                    doseControl = .requiresPhone(.dose1TimeUnknown)
                case .completed:
                    if snapshot.checkInCompleted {
                        doseControl = .completedCheckIn
                    } else if snapshot.dose2Skipped {
                        doseControl = .completedSkipped
                    } else if snapshot.dose2Recorded || measurableDose2 != nil {
                        let interval: TimeInterval? = (measurableDose1 != nil && measurableDose2 != nil)
                            ? measurableDose2!.timeIntervalSince(measurableDose1!)
                            : nil
                        doseControl = .completedTaken(dose2At: measurableDose2, intervalSeconds: interval)
                    } else {
                        doseControl = .phoneRequired(message: blockedMessage)
                    }
                case .finalizing:
                    doseControl = .finalizing
                default:
                    doseControl = .phoneRequired(message: blockedMessage)
                }
            }
            snoozeControl = .hidden
            skipControl = .hidden
            showSkipButtonInUI = false
        } else {
            switch context.phase {
            case .noDose1:
                if snapshot.isSessionBlockedByPriorReview {
                    doseControl = .blockedByPriorReview(snapshot.blockedReason ?? .sessionBoundary)
                } else {
                    doseControl = .dose1Available
                }
                snoozeControl = .hidden
                skipControl = mapSkip(canonicalSkipState, isClosed: false)
                showSkipButtonInUI = false

            case .dose1TimeUnknown:
                doseControl = .requiresPhone(.dose1TimeUnknown)
                snoozeControl = .hidden
                skipControl = .hidden
                showSkipButtonInUI = false

            case .beforeWindow:
                let opens = opensAt ?? now
                doseControl = .waitingBeforeWindow(opensAt: opens, remaining: max(0, opens.timeIntervalSince(now)))
                snoozeControl = .hidden
                skipControl = mapSkip(canonicalSkipState, isClosed: false)
                showSkipButtonInUI = false

            case .active:
                let closes = closesAt ?? now
                doseControl = .dose2Available(
                    closesAt: closes,
                    remaining: max(0, closes.timeIntervalSince(now)),
                    isNearClose: false
                )
                if !snapshot.dose2ReminderEnabled {
                    snoozeControl = .hidden
                } else {
                    switch canonicalSnoozeState {
                    case .snoozeEnabled:
                        snoozeControl = .enabled(durationMinutes: snapshot.snoozeDurationMinutes)
                    case .snoozeDisabled(let reason):
                        if snapshot.maxSnoozes > 0 && snapshot.snoozeCount >= snapshot.maxSnoozes {
                            snoozeControl = .disabled(reason: "Snooze limit reached (\(snapshot.maxSnoozes))")
                        } else {
                            snoozeControl = .disabled(reason: reason)
                        }
                    default:
                        snoozeControl = .hidden
                    }
                }
                skipControl = mapSkip(canonicalSkipState, isClosed: false)
                showSkipButtonInUI = true

            case .nearClose:
                let closes = closesAt ?? now
                doseControl = .dose2Available(
                    closesAt: closes,
                    remaining: max(0, closes.timeIntervalSince(now)),
                    isNearClose: true
                )
                if !snapshot.dose2ReminderEnabled {
                    snoozeControl = .hidden
                } else {
                    snoozeControl = .disabled(reason: "Snooze unavailable — under \(config.nearWindowThresholdMin) min left")
                }
                skipControl = mapSkip(canonicalSkipState, isClosed: false)
                showSkipButtonInUI = true

            case .closed:
                let closedAt = closesAt
                let past = closedAt.map { max(0, now.timeIntervalSince($0)) }
                doseControl = .requiresPhone(.expiredWindowResolution, closedAt: closedAt, elapsedPastClose: past)
                snoozeControl = .hidden
                skipControl = mapSkip(canonicalSkipState, isClosed: true)
                showSkipButtonInUI = true

            case .completed:
                if snapshot.checkInCompleted {
                    doseControl = .completedCheckIn
                } else if snapshot.dose2Skipped {
                    doseControl = .completedSkipped
                } else if snapshot.dose2Recorded || measurableDose2 != nil {
                    let interval: TimeInterval? = (measurableDose1 != nil && measurableDose2 != nil)
                        ? measurableDose2!.timeIntervalSince(measurableDose1!)
                        : nil
                    doseControl = .completedTaken(dose2At: measurableDose2, intervalSeconds: interval)
                } else {
                    doseControl = .completedCheckIn
                }
                snoozeControl = .hidden
                skipControl = .hidden
                showSkipButtonInUI = false

            case .finalizing:
                doseControl = .finalizing
                snoozeControl = .hidden
                skipControl = .hidden
                showSkipButtonInUI = false
            }
        }

        return WatchNightPresentation(
            syncState: syncState,
            canSendMedication: effectiveCanSendMedication,
            phase: context.phase,
            canonicalContext: context,
            phaseTitle: phaseTitle,
            countdownTarget: countdownTarget,
            countdownRemainingSeconds: countdownRemaining,
            opensAt: opensAt,
            closesAt: closesAt,
            doseControl: doseControl,
            snoozeControl: snoozeControl,
            skipControl: skipControl,
            showSkipButtonInUI: showSkipButtonInUI,
            bathroomTile: bathroomTile,
            isDeepNight: snapshot.nightModeActive
        )
    }

    private static func mapSkip(_ state: DoseSecondaryActionState, isClosed: Bool) -> WatchSkipControl {
        switch state {
        case .skipEnabled:
            return .enabled(label: isClosed ? "Mark not taken…" : "Skip…", isClosedPhase: isClosed)
        case .skipDisabled(let reason):
            return .disabled(reason: reason)
        default:
            return .hidden
        }
    }

    private static func makeBathroomTile(
        snapshot: WatchSessionSnapshot?,
        now: Date,
        queue: WatchPendingQueue,
        localLastBathroom: Date?
    ) -> WatchBathroomTileState {
        let snapshotEventIds = Set((snapshot?.recentNightEvents ?? []).map(\.id))
        let pendingBathrooms = queue.pendingActions(of: .bathroom).filter {
            !snapshotEventIds.contains($0.id.uuidString)
        }
        let failedBathrooms = queue.failedSleepEventActions(of: .bathroom)
        let tonightCount = (snapshot?.bathroomCount ?? 0) + pendingBathrooms.count

        let pendingLatest = pendingBathrooms.compactMap(\.command.occurredAt).max()
        let latestCandidates = [localLastBathroom, snapshot?.lastBathroomTime, pendingLatest].compactMap { $0 }
        let lastBathroomTime = latestCandidates.max()

        let cooldownSeconds = snapshot?.bathroomCooldownSeconds ?? WatchSleepEventKind.bathroom.defaultCooldownSeconds
        let remaining = WatchBathroomCooldown.remainingSeconds(
            localLast: localLastBathroom ?? pendingLatest,
            snapshotLast: snapshot?.lastBathroomTime,
            cooldownSeconds: cooldownSeconds,
            now: now
        )

        let badge: WatchBathroomSyncBadge
        if remaining > 0 {
            badge = .cooldown(remainingSeconds: remaining)
        } else if !failedBathrooms.isEmpty {
            badge = .failed(count: failedBathrooms.count)
        } else if !pendingBathrooms.isEmpty {
            badge = .queued(count: pendingBathrooms.count)
        } else if tonightCount > 0 {
            badge = .saved
        } else {
            badge = .ready
        }

        return WatchBathroomTileState(
            tonightCount: tonightCount,
            lastBathroomTime: lastBathroomTime,
            cooldownRemainingSeconds: remaining,
            badge: badge,
            isInteractive: remaining == 0
        )
    }
}

/// The sheet owns one consent token. Revision, countdown and event-list updates
/// do not change the medication facts that the user reviewed.
public struct WatchMedicationReview: Identifiable, Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case dose1
        case dose2
        case skip(isClosed: Bool)

        fileprivate var kind: WatchCommandKind {
            switch self {
            case .dose1: return .confirmDose1
            case .dose2: return .confirmDose2
            case .skip: return .skipDose2
            }
        }
    }

    public let id = UUID()
    public let action: Action
    public let expectation: WatchCommandExpectation
    public let closesAt: Date?
    public let preferredTarget: Int
    public let preferredReminderEnabled: Bool

    public init?(action: Action, snapshot: WatchSessionSnapshot?, presentation: WatchNightPresentation, isForeground: Bool) {
        guard let snapshot, isForeground, Self.permits(action, snapshot, presentation) else { return nil }
        self.action = action
        expectation = .from(snapshot)
        closesAt = presentation.closesAt
        preferredTarget = snapshot.preferredTargetIntervalMinutes
        preferredReminderEnabled = snapshot.preferredReminderEnabled
    }

    private static func permits(_ action: Action, _ snapshot: WatchSessionSnapshot, _ presentation: WatchNightPresentation) -> Bool {
        guard presentation.canSendMedication, !snapshot.isSessionBlockedByPriorReview,
              !snapshot.checkInCompleted, snapshot.wakeFinalTime == nil,
              !snapshot.dose1TimeUnknown, !snapshot.dose2TimeUnknown,
              !snapshot.dose2Recorded, snapshot.dose2Time == nil, !snapshot.dose2Skipped,
              (snapshot.sessionDate ?? snapshot.phoneSessionKey) == snapshot.phoneSessionKey else { return false }
        if action == .dose1 {
            return !snapshot.dose1Recorded && snapshot.dose1Time == nil && presentation.doseControl == .dose1Available
        }
        guard snapshot.sessionId != nil, snapshot.dose1Recorded, snapshot.dose1Time != nil else { return false }
        switch action {
        case .dose2:
            if case .dose2Available = presentation.doseControl { return true }
        case .skip(let closed):
            if case .enabled(_, let current) = presentation.skipControl { return current == closed }
        case .dose1:
            break
        }
        return false
    }

    public func isCurrent(snapshot: WatchSessionSnapshot?, presentation: WatchNightPresentation, isForeground: Bool) -> Bool {
        guard let snapshot, isForeground, Self.permits(action, snapshot, presentation) else { return false }
        return snapshot.publisherId == expectation.publisherId
            && snapshot.sessionId == expectation.sessionId
            && snapshot.phoneSessionKey == expectation.sessionDate
            && snapshot.dose1Time == expectation.dose1Time
            && snapshot.snoozeCount == expectation.snoozeCount
            && (action != .dose1 || (preferredTarget == snapshot.preferredTargetIntervalMinutes
                && preferredReminderEnabled == snapshot.preferredReminderEnabled))
    }

    public func command(_ payload: WatchCommandPayload, snapshot: WatchSessionSnapshot?, presentation: WatchNightPresentation,
                        isForeground: Bool, now: Date) -> WatchCommand? {
        guard action.kind == payload.kind, isCurrent(snapshot: snapshot, presentation: presentation, isForeground: isForeground)
        else { return nil }
        return WatchCommand(commandId: id, kind: action.kind, issuedAt: now, expectation: expectation, payload: payload)
    }
}
