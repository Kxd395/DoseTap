import Foundation
import Observation
import DoseCore

@Observable
@MainActor
final class WatchNightModel {
    private(set) var snapshot: WatchSessionSnapshot?
    private(set) var link: WatchLinkState
    private(set) var queue: WatchPendingQueue
    private(set) var live: LiveCommandState?
    private(set) var localLastEventByKind: [WatchSleepEventKind: Date] = [:]
    private(set) var activeUndoBanner: ActiveUndoBanner?
    var presentedSheet: WatchSheetRoute?
    var isForeground: Bool = true

    private let client: WatchSessionClient
    private let snapshotStore: WatchSnapshotStore
    private let queueStore: WatchPendingQueueStore
    private var unknownReconcileCommand: WatchCommand?
    private var undoExpiryTask: Task<Void, Never>?

    init(
        client: WatchSessionClient = .shared,
        snapshotStore: WatchSnapshotStore = WatchSnapshotStore(),
        queueStore: WatchPendingQueueStore = WatchPendingQueueStore()
    ) {
        self.client = client
        self.snapshotStore = snapshotStore
        self.queueStore = queueStore

        let cachedSnapshot = snapshotStore.load()
        self.snapshot = cachedSnapshot
        self.queue = queueStore.load()
        self.link = WatchLinkState(
            isReachable: client.isReachable,
            companionInstalled: client.isCompanionInstalled,
            lastSnapshotReceivedAt: cachedSnapshot?.generatedAt,
            awaitingRefresh: false,
            refreshedDuringCurrentActivation: false
        )

        bindClient()
    }

    func activate() {
        client.activate()
        requestSnapshotRefresh()
        flushPendingQueue()
    }

    func handleForegroundActivated() {
        isForeground = true
        link = WatchLinkState(
            isReachable: client.isReachable,
            companionInstalled: client.isCompanionInstalled,
            lastSnapshotReceivedAt: link.lastSnapshotReceivedAt,
            awaitingRefresh: false,
            refreshedDuringCurrentActivation: false
        )
        requestSnapshotRefresh()
        flushPendingQueue()
        reconcileUnknownCommandIfEligible()
    }

    func handleBackgrounded() {
        isForeground = false
    }

    func presentation(at now: Date, watchTimeZone: TimeZone = .autoupdatingCurrent) -> WatchNightPresentation {
        WatchNightPresentation.make(
            snapshot: snapshot,
            now: now,
            link: link,
            watchTimeZone: watchTimeZone,
            queue: queue,
            localLastBathroom: localLastEventByKind[.bathroom]
        )
    }

    func cooldownRemainingSeconds(for kind: WatchSleepEventKind, at now: Date) -> Int {
        let configured = snapshot?.sleepEventCooldownSeconds[kind.rawValue] ?? kind.defaultCooldownSeconds
        let snapshotLast = kind == .bathroom
            ? snapshot?.lastBathroomTime
            : snapshot?.recentNightEvents.first(where: { $0.eventType == kind.storageType })?.occurredAt
        return WatchBathroomCooldown.remainingSeconds(
            localLast: localLastEventByKind[kind],
            snapshotLast: snapshotLast,
            cooldownSeconds: configured,
            now: now
        )
    }

    // MARK: - Bathroom & Nighttime Sleep Events (Offline-Capable)

    func logSleepEvent(_ kind: WatchSleepEventKind, now: Date = Date()) {
        let remaining = cooldownRemainingSeconds(for: kind, at: now)
        guard remaining == 0 else {
            WatchHaptics.play(.cooldownIgnored, enabled: hapticsEnabled, isForeground: isForeground)
            return
        }

        let command = WatchCommand(
            kind: .logSleepEvent,
            issuedAt: now,
            occurredAt: now,
            expectation: WatchCommandExpectation.from(snapshot),
            payload: .sleepEvent(kind)
        )

        do {
            try queue.enqueue(command, now: now)
            queue.markSent(command.commandId, at: now)
            queueStore.save(queue)
        } catch {
            WatchHaptics.play(.deniedOrFailed, enabled: hapticsEnabled, isForeground: isForeground)
            return
        }

        localLastEventByKind[kind] = now
        WatchHaptics.play(.bathroomCaptured, enabled: hapticsEnabled, isForeground: isForeground)
        showUndoBanner(commandId: command.commandId, kind: kind, occurredAt: now)

        client.sender.enqueueSleepEventTransfer(command) { [weak self] ack, updatedSnapshot in
            self?.applyAck(ack)
            if let updatedSnapshot {
                self?.acceptSnapshot(updatedSnapshot)
            }
        }
    }

    func undoRecentSleepEvent(now: Date = Date()) {
        guard let banner = activeUndoBanner else { return }
        dismissUndoBanner()

        client.sender.cancelPendingTransfer(for: banner.commandId)

        let undoCommand = WatchCommand(
            kind: .undoSleepEvent,
            issuedAt: now,
            occurredAt: nil,
            expectation: WatchCommandExpectation.from(snapshot),
            payload: .undoSleepEvent(targetCommandId: banner.commandId)
        )

        do {
            try queue.enqueue(undoCommand, now: now)
            queue.markSent(undoCommand.commandId, at: now)
            // Also immediately reflect local cancellation for the original queued entry if still pending.
            let cancelledAck = WatchCommandAck(
                commandId: banner.commandId,
                kind: .logSleepEvent,
                outcome: .blocked(.cancelledByUndo),
                message: "Cancelled on watch.",
                decidedAt: now
            )
            queue.apply(cancelledAck)
            queueStore.save(queue)
        } catch {
            WatchHaptics.play(.deniedOrFailed, enabled: hapticsEnabled, isForeground: isForeground)
            return
        }

        if localLastEventByKind[banner.kind] == banner.occurredAt {
            localLastEventByKind.removeValue(forKey: banner.kind)
        }
        WatchHaptics.play(.undo, enabled: hapticsEnabled, isForeground: isForeground)

        client.sender.enqueueSleepEventTransfer(undoCommand) { [weak self] ack, updatedSnapshot in
            self?.applyAck(ack)
            if let updatedSnapshot {
                self?.acceptSnapshot(updatedSnapshot)
            }
        }
    }

    func dismissFailedEntry(_ commandId: UUID) {
        queue.dismiss(commandId)
        queueStore.save(queue)
    }

    // MARK: - Medication Commands (Live-Only, Explicit Confirmation)

    func submitDose1(reminder: WatchDose1Reminder, now: Date = Date()) {
        let command = WatchCommand(
            kind: .confirmDose1,
            issuedAt: now,
            expectation: WatchCommandExpectation.from(snapshot),
            payload: .dose1(reminder: reminder)
        )
        sendLiveMedicationCommand(command)
    }

    func submitDose2(wakeMethod: Dose2WakeKind, now: Date = Date()) {
        let command = WatchCommand(
            kind: .confirmDose2,
            issuedAt: now,
            expectation: WatchCommandExpectation.from(snapshot),
            payload: .dose2(wakeMethod: wakeMethod)
        )
        sendLiveMedicationCommand(command)
    }

    func submitSnooze(now: Date = Date()) {
        let command = WatchCommand(
            kind: .snooze,
            issuedAt: now,
            expectation: WatchCommandExpectation.from(snapshot),
            payload: .snooze
        )
        presentedSheet = .commandStatus
        sendLiveMedicationCommand(command)
    }

    func confirmSkipDose2(now: Date = Date()) {
        let command = WatchCommand(
            kind: .skipDose2,
            issuedAt: now,
            expectation: WatchCommandExpectation.from(snapshot),
            payload: .skipDose2(userConfirmed: true)
        )
        sendLiveMedicationCommand(command)
    }

    func clearLiveCommandState() {
        live = nil
        unknownReconcileCommand = nil
    }

    func requestSnapshotRefresh(now: Date = Date()) {
        guard client.isReachable else {
            link = WatchLinkState(
                isReachable: false,
                companionInstalled: client.isCompanionInstalled,
                lastSnapshotReceivedAt: link.lastSnapshotReceivedAt,
                awaitingRefresh: false,
                refreshedDuringCurrentActivation: link.refreshedDuringCurrentActivation
            )
            return
        }

        link = WatchLinkState(
            isReachable: true,
            companionInstalled: client.isCompanionInstalled,
            lastSnapshotReceivedAt: link.lastSnapshotReceivedAt,
            awaitingRefresh: true,
            refreshedDuringCurrentActivation: link.refreshedDuringCurrentActivation
        )

        let request = WatchCommand(
            kind: .requestSnapshot,
            issuedAt: now,
            expectation: WatchCommandExpectation.from(snapshot),
            payload: .snapshotRequest
        )
        client.sender.sendLiveCommand(request, timeoutSeconds: 5) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let pair):
                if let updated = pair.1 {
                    self.acceptSnapshot(updated, markRefreshed: true)
                } else {
                    self.finishRefreshAttempt(refreshed: false)
                }
            case .failure:
                self.finishRefreshAttempt(refreshed: false)
            }
        }
    }

    // MARK: - Private Pipeline

    private var hapticsEnabled: Bool {
        snapshot?.hapticsEnabled ?? true
    }

    private func bindClient() {
        client.onSnapshotReceived = { [weak self] snapshot in
            self?.acceptSnapshot(snapshot, markRefreshed: true)
            self?.flushPendingQueue()
        }
        client.onAcksReceived = { [weak self] acks in
            guard let self else { return }
            for ack in acks {
                self.applyAck(ack)
            }
        }
        client.onLinkChanged = { [weak self] reachable, installed in
            guard let self else { return }
            let becameReachable = reachable && !self.link.isReachable
            self.link = WatchLinkState(
                isReachable: reachable,
                companionInstalled: installed,
                lastSnapshotReceivedAt: self.link.lastSnapshotReceivedAt,
                awaitingRefresh: self.link.awaitingRefresh && reachable,
                refreshedDuringCurrentActivation: self.link.refreshedDuringCurrentActivation
            )
            if becameReachable {
                self.requestSnapshotRefresh()
                self.flushPendingQueue()
                self.reconcileUnknownCommandIfEligible()
            }
        }
    }

    private func sendLiveMedicationCommand(_ command: WatchCommand) {
        guard command.kind.isMedication else { return }
        live = .sending(commandId: command.commandId, kind: command.kind, issuedAt: command.issuedAt)

        client.sender.sendLiveCommand(command, timeoutSeconds: 15) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let pair):
                let (ack, updatedSnapshot) = pair
                if let updatedSnapshot {
                    self.acceptSnapshot(updatedSnapshot, markRefreshed: true)
                }
                self.unknownReconcileCommand = nil
                self.live = .result(ack)
                self.playHaptic(for: ack)

            case .failure(.notReachable):
                let ack = WatchCommandAck(
                    commandId: command.commandId,
                    kind: command.kind,
                    outcome: .retryLater(.phoneNotConfigured),
                    message: "iPhone not reachable. Bring it closer or record on iPhone. Nothing was recorded.",
                    decidedAt: Date()
                )
                self.live = .result(ack)
                WatchHaptics.play(.deniedOrFailed, enabled: self.hapticsEnabled, isForeground: self.isForeground)

            case .failure(.timedOut), .failure(.transportFailed), .failure(.malformedReply):
                self.unknownReconcileCommand = command
                self.live = .unknown(commandId: command.commandId, kind: command.kind, issuedAt: command.issuedAt)
                WatchHaptics.play(.statusUnknown, enabled: self.hapticsEnabled, isForeground: self.isForeground)

            case .failure(.encodingFailed):
                let ack = WatchCommandAck(
                    commandId: command.commandId,
                    kind: command.kind,
                    outcome: .rejected(.malformed),
                    message: "Command could not be prepared. Nothing was recorded.",
                    decidedAt: Date()
                )
                self.live = .result(ack)
                WatchHaptics.play(.deniedOrFailed, enabled: self.hapticsEnabled, isForeground: self.isForeground)
            }
        }
    }

    private func reconcileUnknownCommandIfEligible(now: Date = Date()) {
        guard let command = unknownReconcileCommand,
              case .unknown(let id, _, let issuedAt) = live,
              id == command.commandId else {
            return
        }
        if let matched = snapshot?.recentAcks.first(where: { $0.commandId == id }) {
            unknownReconcileCommand = nil
            live = .result(matched)
            playHaptic(for: matched)
            return
        }
        guard client.isReachable, now.timeIntervalSince(issuedAt) <= 120 else { return }
        client.sender.sendLiveCommand(command, timeoutSeconds: 10) { [weak self] result in
            guard let self else { return }
            if case .success(let pair) = result {
                if let updated = pair.1 {
                    self.acceptSnapshot(updated, markRefreshed: true)
                }
                self.unknownReconcileCommand = nil
                self.live = .result(pair.0)
                self.playHaptic(for: pair.0)
            }
        }
    }

    private func acceptSnapshot(_ incoming: WatchSessionSnapshot, markRefreshed: Bool = false) {
        let now = Date()
        if WatchSessionSnapshot.shouldAccept(incoming: incoming, over: snapshot) {
            snapshot = incoming
            snapshotStore.save(incoming)
        }
        queue.apply(recent: incoming.recentAcks)
        queue.prune(acknowledgedBefore: now.addingTimeInterval(-24 * 3600))
        queueStore.save(queue)

        // Check if an unknown live command was reconciled via snapshot.recentAcks.
        if case .unknown(let id, _, _) = live,
           let matched = incoming.recentAcks.first(where: { $0.commandId == id }) {
            unknownReconcileCommand = nil
            live = .result(matched)
            playHaptic(for: matched)
        }

        link = WatchLinkState(
            isReachable: client.isReachable,
            companionInstalled: client.isCompanionInstalled,
            lastSnapshotReceivedAt: now,
            awaitingRefresh: false,
            refreshedDuringCurrentActivation: markRefreshed || link.refreshedDuringCurrentActivation
        )
    }

    private func finishRefreshAttempt(refreshed: Bool) {
        link = WatchLinkState(
            isReachable: client.isReachable,
            companionInstalled: client.isCompanionInstalled,
            lastSnapshotReceivedAt: link.lastSnapshotReceivedAt,
            awaitingRefresh: false,
            refreshedDuringCurrentActivation: refreshed || link.refreshedDuringCurrentActivation
        )
    }

    private func applyAck(_ ack: WatchCommandAck) {
        queue.apply(ack)
        queueStore.save(queue)
        if case .unknown(let id, _, _) = live, id == ack.commandId {
            unknownReconcileCommand = nil
            live = .result(ack)
            playHaptic(for: ack)
        }
    }

    private func flushPendingQueue(now: Date = Date()) {
        guard client.isReachable else { return }
        let candidates = queue.resendCandidates(now: now)
        for command in candidates {
            queue.markSent(command.commandId, at: now)
            client.sender.resendPendingLive(command) { [weak self] ack, updatedSnapshot in
                self?.applyAck(ack)
                if let updatedSnapshot {
                    self?.acceptSnapshot(updatedSnapshot)
                }
            }
        }
        if !candidates.isEmpty {
            queueStore.save(queue)
        }
    }

    private func showUndoBanner(commandId: UUID, kind: WatchSleepEventKind, occurredAt: Date) {
        undoExpiryTask?.cancel()
        let expiresAt = occurredAt.addingTimeInterval(WatchCompanionSchema.undoWindow)
        activeUndoBanner = ActiveUndoBanner(commandId: commandId, kind: kind, occurredAt: occurredAt, expiresAt: expiresAt)
        undoExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(WatchCompanionSchema.undoWindow * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismissUndoBanner()
        }
    }

    private func dismissUndoBanner() {
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        activeUndoBanner = nil
    }

    private func playHaptic(for ack: WatchCommandAck) {
        switch ack.outcome {
        case .committed, .alreadyApplied:
            switch ack.kind {
            case .confirmDose1, .confirmDose2:
                WatchHaptics.play(.doseRecorded, enabled: hapticsEnabled, isForeground: isForeground)
            case .snooze:
                WatchHaptics.play(.snoozeRecorded, enabled: hapticsEnabled, isForeground: isForeground)
            case .skipDose2:
                WatchHaptics.play(.skipRecorded, enabled: hapticsEnabled, isForeground: isForeground)
            default:
                break
            }
        case .committedAttention:
            WatchHaptics.play(.attentionRequired, enabled: hapticsEnabled, isForeground: isForeground)
        case .needsPhone, .blocked, .stale, .retryLater, .failed, .rejected:
            WatchHaptics.play(.deniedOrFailed, enabled: hapticsEnabled, isForeground: isForeground)
        }
    }
}
