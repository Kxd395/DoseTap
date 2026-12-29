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
        "cooldown_wake_temp",
        "cooldown_lights_out",
        "haptics_enabled"
    ]

    private let builder: WatchSnapshotBuilder
    private let sessionRepository: SessionRepository
    private let eventLogger: EventLogger
    private let alarmService: AlarmService
    private let themeManager: ThemeManager
    private let defaults: UserDefaults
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
        guard let snapshot = buildNextSnapshot() else { return }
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
            .sink { [weak self] _ in self?.scheduleDebouncedPublish(reason: "settings_changed") }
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
