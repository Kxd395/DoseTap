import Foundation
import Combine
import DoseCore
import UIKit
import os.log

private let publisherLog = Logger(subsystem: "com.dosetap.app", category: "WatchSnapshotPublisher")

@MainActor
final class WatchSnapshotPublisher {
    private static let revisionKey = "watch_snapshot_revision"
    private static let publisherIdKey = "watch_snapshot_publisher_id"
    private static let observedSettingKeys: Set<String> = [
        "target_interval_minutes",
        "dose2_reminder_enabled",
        "max_snoozes",
        "snooze_duration_minutes",
        "cooldown_bathroom",
        "cooldown_water",
        "cooldown_brief_wake",
        "alarmService_no_alarm_session_v1",
        "cooldown_lights_out",
        "haptics_enabled"
    ]

    private let builder: WatchSnapshotBuilder
    private let sessionRepository: SessionRepository
    private let eventLogger: EventLogger
    private let alarmService: AlarmService
    private let themeManager: ThemeManager
    private let defaults: UserDefaults
    private let canPublish: () -> Bool
    private var lastSettings: [String: AnyHashable]
    private let onPublish: (WatchSessionSnapshot) -> Void

    private var cancellables = Set<AnyCancellable>()
    private var debounceTask: Task<Void, Never>?
    private var lastObservedResetGeneration: UInt
    private(set) var publisherId: UUID
    private(set) var currentRevision: Int64

    init(
        sessionRepository: SessionRepository,
        eventLogger: EventLogger,
        settings: UserSettingsManager? = nil,
        alarmService: AlarmService? = nil,
        themeManager: ThemeManager? = nil,
        defaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = Date.init,
        timeZoneProvider: @escaping () -> TimeZone = { TimeZone.autoupdatingCurrent },
        canPublish: @escaping () -> Bool = { true },
        onPublish: @escaping (WatchSessionSnapshot) -> Void
    ) {
        let resolvedSettings = settings ?? .shared
        let resolvedAlarmService = alarmService ?? .shared
        let resolvedThemeManager = themeManager ?? .shared
        self.sessionRepository = sessionRepository
        self.eventLogger = eventLogger
        self.alarmService = resolvedAlarmService
        self.themeManager = resolvedThemeManager
        self.defaults = defaults
        self.canPublish = canPublish
        self.lastSettings = Self.readSettings(defaults)
        self.onPublish = onPublish
        self.lastObservedResetGeneration = sessionRepository.dataResetGeneration
        self.builder = WatchSnapshotBuilder(
            sessionRepository: sessionRepository,
            settings: resolvedSettings,
            alarmService: resolvedAlarmService,
            themeManager: resolvedThemeManager,
            nowProvider: nowProvider,
            timeZoneProvider: timeZoneProvider
        )

        if let saved = defaults.string(forKey: Self.publisherIdKey), let uuid = UUID(uuidString: saved) {
            self.publisherId = uuid
        } else {
            let fresh = UUID()
            self.publisherId = fresh
            defaults.set(fresh.uuidString, forKey: Self.publisherIdKey)
        }
        self.currentRevision = Int64(defaults.integer(forKey: Self.revisionKey))

        subscribe()
    }

    deinit {
        debounceTask?.cancel()
    }

    func buildNextSnapshot() -> WatchSessionSnapshot? {
        guard sessionRepository.isWatchStorageAvailable else { return nil }
        rotatePublisherIfDataReset()
        currentRevision += 1
        defaults.set(Int(currentRevision), forKey: Self.revisionKey)
        return builder.build(publisherId: publisherId, revision: currentRevision)
    }

    func publishImmediately(reason: String) {
        debounceTask?.cancel()
        guard canPublish(), let snapshot = buildNextSnapshot() else { return }
        publisherLog.debug("Publishing watch snapshot rev=\(snapshot.snapshotRevision, privacy: .public) reason=\(reason, privacy: .private)")
        onPublish(snapshot)
    }

    func scheduleDebouncedPublish(reason: String) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.publishImmediately(reason: reason)
        }
    }

    private func rotatePublisherIfDataReset() {
        let generation = sessionRepository.dataResetGeneration
        guard generation != lastObservedResetGeneration else { return }
        lastObservedResetGeneration = generation
        let fresh = UUID()
        publisherId = fresh
        currentRevision = 0
        defaults.set(fresh.uuidString, forKey: Self.publisherIdKey)
        defaults.set(0, forKey: Self.revisionKey)
    }

    private static func readSettings(_ defaults: UserDefaults) -> [String: AnyHashable] {
        observedSettingKeys.reduce(into: [:]) { values, key in
            values[key] = defaults.object(forKey: key) as? AnyHashable
        }
    }

    /// Legacy Watches may retry a medication command on reconnect. Never dispatch
    /// an unbound command, but preserve any final receipt from before the upgrade.
    func medicationPreflight(_ command: WatchCommand, now: Date) -> WatchCommandAck? {
        guard command.kind.isMedication else { return nil }
        let expected = command.expectation
        let outcome: WatchCommandOutcome
        let message: String
        if expected.publisherId == nil {
            outcome = .rejected(.unsupportedSchema)
            message = "Check Tonight on iPhone. Update DoseTap on Apple Watch before recording."
        } else if expected.publisherId != publisherId || lastObservedResetGeneration != sessionRepository.dataResetGeneration
                    || expected.dose2Recorded || expected.dose2Skipped
                    || (command.kind == .confirmDose1) != (expected.dose1Time == nil)
                    || expected.sessionId != sessionRepository.activeSessionId
                    || expected.sessionDate != sessionRepository.currentSessionKey
                    || expected.snoozeCount != sessionRepository.snoozeCount {
            outcome = .stale(.sessionChanged)
            message = "Tonight changed on iPhone. Review again."
        } else {
            return nil
        }
        if let row = sessionRepository.watchReceipt(for: command.id) {
            guard row.status == .final, row.kind == command.kind, let ack = row.decodedAck,
                  ack.matches(id: command.id, kind: command.kind), ack.outcome.isStoredInLedger else {
                return WatchCommandAck(commandId: command.id, kind: command.kind, outcome: .stale(.interruptedReviewOnPhone),
                                       message: "Check Tonight on iPhone before recording anything else.", decidedAt: now)
            }
            return ack.asReplay()
        }
        return WatchCommandAck(commandId: command.id, kind: command.kind, outcome: outcome, message: message, decidedAt: now)
    }

    private func subscribe() {
        sessionRepository.sessionDidChange
            .sink { [weak self] in self?.scheduleDebouncedPublish(reason: "session_changed") }
            .store(in: &cancellables)

        eventLogger.$events
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleDebouncedPublish(reason: "events_changed") }
            .store(in: &cancellables)

        alarmService.$targetWakeTime
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleDebouncedPublish(reason: "alarm_time_changed") }
            .store(in: &cancellables)

        alarmService.$alarmScheduled
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleDebouncedPublish(reason: "alarm_scheduled_changed") }
            .store(in: &cancellables)

        themeManager.$isAutomaticNightActive
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleDebouncedPublish(reason: "night_mode_changed") }
            .store(in: &cancellables)

        themeManager.$currentTheme
            .dropFirst()
            .sink { [weak self] _ in self?.scheduleDebouncedPublish(reason: "theme_changed") }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let settings = Self.readSettings(self.defaults)
                guard settings != self.lastSettings else { return }
                self.lastSettings = settings
                self.scheduleDebouncedPublish(reason: "settings_changed")
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.publishImmediately(reason: "foreground") }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
            .sink { [weak self] _ in self?.publishImmediately(reason: "significant_time_change") }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .sink { [weak self] _ in self?.publishImmediately(reason: "timezone_change") }
            .store(in: &cancellables)
    }
}
