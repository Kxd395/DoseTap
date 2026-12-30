import Foundation
import Combine
import UserNotifications
import AVFoundation
import AudioToolbox
import DoseCore
import os.log

private let alarmLog = Logger(subsystem: "com.dosetap.app", category: "AlarmService")

// MARK: - Notification Center Boundary

/// Narrow, injectable boundary around `UNUserNotificationCenter`.
/// Alarm scheduling must be observable and fault-injectable; direct fire-and-forget
/// calls make partial writes indistinguishable from success.
@MainActor
protocol AlarmNotificationCenterClient: AnyObject {
    func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?)
    func setNotificationCategories(_ categories: Set<UNNotificationCategory>)
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func authorizationStatus() async -> UNAuthorizationStatus
    func add(_ request: UNNotificationRequest) async throws
    func pendingRequests() async -> [UNNotificationRequest]
    func deliveredIdentifiers() async -> [String]?
    func removePendingRequests(withIdentifiers identifiers: [String])
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
}

extension AlarmNotificationCenterClient {
    // Clients without delivered-notification readback cannot attest cancellation.
    func deliveredIdentifiers() async -> [String]? { nil }
}

enum Dose2ReminderCompletion: Equatable {
    case cancelled, notApplicable, unverified

    var warning: String? {
        self == .unverified
            ? "Reminder cancellation could not be verified. Check DoseTap's alarm status in Settings."
            : nil
    }
}

@MainActor
final class SystemAlarmNotificationCenterClient: AlarmNotificationCenterClient {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func setDelegate(_ delegate: (any UNUserNotificationCenterDelegate)?) {
        center.delegate = delegate
    }

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) {
        center.setNotificationCategories(categories)
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await center.requestAuthorization(options: options)
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                continuation.resume(returning: requests)
            }
        }
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func deliveredIdentifiers() async -> [String]? {
        await withCheckedContinuation { continuation in
            center.getDeliveredNotifications { notifications in
                continuation.resume(returning: notifications.map { $0.request.identifier })
            }
        }
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

struct AlarmConfiguration: Equatable {
    var notificationsEnabled: Bool
    var windowOpenAlert: Bool
    var fifteenMinWarning: Bool
    var fiveMinWarning: Bool
    var soundEnabled: Bool
    var criticalAlertsEnabled: Bool
    var snoozeDurationMinutes: Int
    var maxSnoozes: Int

    @MainActor
    static var current: AlarmConfiguration {
        let settings = UserSettingsManager.shared
        return AlarmConfiguration(
            notificationsEnabled: settings.notificationsEnabled,
            windowOpenAlert: settings.windowOpenAlert,
            fifteenMinWarning: settings.fifteenMinWarning,
            fiveMinWarning: settings.fiveMinWarning,
            soundEnabled: settings.soundEnabled,
            criticalAlertsEnabled: settings.criticalAlertsEnabled,
            snoozeDurationMinutes: settings.snoozeDurationMinutes,
            maxSnoozes: settings.maxSnoozes
        )
    }
}

struct PersistedAlarmSchedule: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var dose1Time: Date
    var absoluteWakeDeadline: Date
    var createdAt: Date
    var originTimeZoneIdentifier: String
    var lastReconciledTimeZoneIdentifier: String
    var snoozeCount: Int
    var wakeVerified: Bool
    var remindersVerified: Bool
    var expectedWakeRequestIDs: [String]
    var expectedReminderRequestIDs: [String]

    // Optional for pre-120 schedules. Only the exact committed snooze can restore
    // the prior wake time, even if the user changes their preferred interval.
    struct SnoozeLink: Codable, Equatable {
        let sessionID: String
        let eventID: String
        let priorDeadline: Date
        var pendingEventIDs: [String]?
    }
    var snoozeLink: SnoozeLink?
    var previousSnoozeLink: SnoozeLink?

    // Optional for existing schedules. A retry after an outcome reversal must
    // still belong to this administration, even if its timestamp is reused.
    struct UndoBinding: Codable, Equatable {
        let sessionID: String
        let dose1ID: String
        var needsCleanup: Bool
        // Until the ledger proves this exact reversal, there is no live target.
        var pendingEventIDs: [String]?
        // An edit can retain snoozes without a reversible prior deadline.
        // Bind that depth to actual events, never to a count alone.
        var snoozeIDs: [String]?
    }
    var undoBinding: UndoBinding?

    var hasPendingUndo: Bool {
        snoozeLink?.pendingEventIDs != nil || undoBinding?.pendingEventIDs != nil
    }
}

/// Alarm service for scheduling and managing wake alarms
/// Handles snooze functionality with proper notification rescheduling
@MainActor
public class AlarmService: NSObject, ObservableObject {

    static let shared = AlarmService()
    private static let fallbackAlarmSystemSoundID: SystemSoundID = 1005

    // MARK: - Notification IDs
    enum NotificationID {
        static let dose2Alarm = "dosetap_dose2_alarm"
        static let dose2PreAlarm = "dosetap_dose2_pre_alarm"
        static let followUp = "dosetap_followup"
        static let secondDose = "dosetap_second_dose"         // Window open reminder
        static let windowWarning15 = "dosetap_window_15min"   // 15 min warning
        static let windowWarning5 = "dosetap_window_5min"     // 5 min warning
    }

    private enum NotificationCategory {
        static let alarm = "dosetap_alarm"
    }

    private enum NotificationAction {
        static let snooze = "dosetap_alarm_snooze"
        static let stop = "dosetap_alarm_stop"
    }

    static let wakeNotificationIdentifiers = [
        NotificationID.dose2Alarm,
        NotificationID.dose2PreAlarm,
        "\(NotificationID.followUp)_1",
        "\(NotificationID.followUp)_2",
        "\(NotificationID.followUp)_3",
    ]

    static let reminderNotificationIdentifiers = [
        NotificationID.secondDose,
        NotificationID.windowWarning15,
        NotificationID.windowWarning5,
    ]
    
    // MARK: - Published Properties
    @Published public var targetWakeTime: Date?
    @Published public var alarmScheduled: Bool = false
    @Published public var snoozeCount: Int = 0
    @Published public var reminderScheduled: Bool = false
    @Published public var isAlarmRinging: Bool = false
    @Published public private(set) var lastSchedulingError: String?
    @Published private(set) var lastSystemAlarmCancellationError: String?
    @Published public private(set) var reconciledTimeZoneIdentifier: String?
    
    private let notificationClient: any AlarmNotificationCenterClient
    private let systemWakeAlarm: (any SystemDoseAlarmScheduling)?
    private let defaults: UserDefaults
    private let alarmPreferences: DiaryPreferences
    private let nowProvider: () -> Date
    private let timeZoneProvider: () -> TimeZone
    private let configurationProvider: () -> AlarmConfiguration
    private let activeSessionIDProvider: () -> String?
    private let repositoryProvider: () -> SessionRepository?
    private var audioPlayer: AVAudioPlayer?
    private var vibrationTimer: Timer?
    private var usesSystemSoundFallback: Bool = false
    private var alarmAcknowledged: Bool = false
    private var reminderDecision = UUID()
    private let criticalAlertsCapabilityFlag = "CriticalAlertsCapabilityEnabled"
    private var notificationSnoozeHandler: (@MainActor () async -> Bool)?
    private var persistedSchedule: PersistedAlarmSchedule?
    private var reconciliationID: UUID?
    private var scheduleGenerations: [NotificationGroup: UInt64] = [:]
    private var failuresByGroup: [NotificationGroup: AlarmSchedulingFailure] = [:]
    private var wakeScheduleInFlight = false
    private var reminderScheduleInFlight = false

    private static let persistedScheduleKey = "alarmService_schedule_v1"
    private static let legacyTargetWakeTimeKey = "alarmService_targetWakeTime"

    enum NotificationGroup: String, Hashable, Sendable {
        case wake
        case reminders
    }

    public struct AlarmScheduleReceipt: Equatable, Sendable {
        public let group: String
        public let scheduledIdentifiers: [String]
        public let absoluteDeadline: Date?
        public let timeZoneIdentifier: String
    }

    public struct AlarmSchedulingFailure: Error, Equatable, Sendable {
        public enum Code: String, Equatable, Sendable {
            case notificationsDisabled
            case authorizationDenied
            case authorizationRequired
            case invalidDeadline
            case addFailed
            case verificationFailed
            case cancelled
            case missingReconstructionMetadata
            case restoreReview
            case systemAlarm
        }

        public let code: Code
        public let failedIdentifier: String?
        public let detail: String
        public let previousScheduleRestored: Bool

        public var userMessage: String {
            switch code {
            case .systemAlarm, .restoreReview:
                return detail
            case .notificationsDisabled:
                return "Notifications are disabled. Enable them to schedule Dose 2 alarms."
            case .authorizationDenied:
                return "Notification permission is denied. Allow notifications in iOS Settings, then retry."
            case .authorizationRequired:
                return "Allow notifications in iOS Settings to receive dose reminders."
            case .invalidDeadline:
                return "The Dose 2 alarm deadline is no longer in the future. Review the session before retrying."
            case .addFailed:
                return "DoseTap could not schedule every required notification. Retry the alarm."
            case .verificationFailed:
                return "DoseTap could not verify every required notification. Retry the alarm."
            case .cancelled:
                return "Alarm scheduling was cancelled before it could be verified."
            case .missingReconstructionMetadata:
                return "DoseTap needs the active Dose 1 time before it can repair this alarm."
            }
        }
    }

    public enum AlarmScheduleResult: Equatable, Sendable {
        case scheduled(AlarmScheduleReceipt)
        case notNeeded(reason: String)
        case failed(AlarmSchedulingFailure)

        public var failure: AlarmSchedulingFailure? {
            if case .failed(let failure) = self { return failure }
            return nil
        }
    }

    public enum ReconciliationReason: String, Sendable {
        case appActive = "app_active"
        case significantTimeChange = "significant_time_change"
        case timeZoneChange = "timezone_change"
        case manualRetry = "manual_retry"
        case test = "test"
    }

    public struct AlarmReconciliationReport: Equatable, Sendable {
        public let reason: ReconciliationReason
        public let detectedMissingIdentifiers: [String]
        public let repairedIdentifiers: [String]
        public let wakeResult: AlarmScheduleResult
        public let reminderResult: AlarmScheduleResult
    }
    
    private var canUseCriticalAlerts: Bool {
        let capabilityEnabled = (Bundle.main.object(forInfoDictionaryKey: criticalAlertsCapabilityFlag) as? Bool) == true
        return configurationProvider().criticalAlertsEnabled && capabilityEnabled
    }
    
    // MARK: - Initialization
    
    public override init() {
        notificationClient = SystemAlarmNotificationCenterClient()
        systemWakeAlarm = SystemDoseAlarmFactory.make()
        defaults = .standard
        alarmPreferences = .store()
        nowProvider = { Date() }
        timeZoneProvider = { .current }
        configurationProvider = { AlarmConfiguration.current }
        activeSessionIDProvider = { SessionRepository.shared.activeSessionId }
        repositoryProvider = { SessionRepository.shared }
        super.init()
        finishInitialization()
    }

    init(
        notificationClient: any AlarmNotificationCenterClient,
        defaults: UserDefaults,
        nowProvider: @escaping () -> Date,
        timeZoneProvider: @escaping () -> TimeZone,
        configurationProvider: @escaping () -> AlarmConfiguration,
        systemWakeAlarm: (any SystemDoseAlarmScheduling)? = nil,
        alarmPreferences: DiaryPreferences? = nil,
        activeSessionIDProvider: @escaping () -> String? = { nil },
        repositoryProvider: @escaping () -> SessionRepository? = { nil }
    ) {
        self.notificationClient = notificationClient
        self.systemWakeAlarm = systemWakeAlarm
        self.defaults = defaults
        self.alarmPreferences = alarmPreferences ?? .store(defaults)
        self.nowProvider = nowProvider
        self.timeZoneProvider = timeZoneProvider
        self.configurationProvider = configurationProvider
        self.activeSessionIDProvider = activeSessionIDProvider
        self.repositoryProvider = repositoryProvider
        super.init()
        finishInitialization()
    }

    private func finishInitialization() {
        notificationClient.setDelegate(self)
        registerNotificationCategories()
        restorePending = defaults.bool(forKey: Self.restoreKey)
        if !restorePending { loadTargetWakeTime() }
        if systemWakeAlarm == nil { configureAudioSession() }
    }

    private func registerNotificationCategories() {
        let snoozeMinutes = configuredSnoozeDurationMinutes
        let snooze = UNNotificationAction(
            identifier: NotificationAction.snooze,
            title: "Snooze \(snoozeMinutes) min",
            options: []
        )
        let stop = UNNotificationAction(
            identifier: NotificationAction.stop,
            title: "Open DoseTap to Log Dose 2",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: NotificationCategory.alarm,
            actions: [snooze, stop],
            intentIdentifiers: [],
            options: []
        )
        notificationClient.setNotificationCategories([category, DaytimePromptService.category])
    }

    public var maxSnoozesAllowed: Int {
        configuredMaxSnoozes
    }

    public var snoozeDurationMinutes: Int {
        configuredSnoozeDurationMinutes
    }

    func configureNotificationSnoozeHandler(_ handler: @escaping @MainActor () async -> Bool) {
        notificationSnoozeHandler = handler
    }

    func resetNotificationSnoozeHandlerForTests() {
        notificationSnoozeHandler = nil
    }

    @discardableResult
    func handleNotificationSnoozeAction() async -> Bool {
        guard let notificationSnoozeHandler else {
            alarmLog.error("Blocked notification snooze because dose command handler is unavailable")
            return false
        }
        let didSnooze = await notificationSnoozeHandler()
        if didSnooze {
            stopRinging(acknowledge: false)
        }
        return didSnooze
    }
    
    // MARK: - Audio Session
    
    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.duckOthers])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            alarmLog.error("Failed to configure audio session: \(error.localizedDescription, privacy: .private)")
        }
    }
    
    // MARK: - Permission
    
    public func requestPermission() async -> Bool {
        do {
            let options: UNAuthorizationOptions = canUseCriticalAlerts
                ? [.alert, .sound, .badge, .criticalAlert]
                : [.alert, .sound, .badge]
            let granted = try await notificationClient.requestAuthorization(options: options)
            alarmLog.info("Notification permission \(granted ? "granted" : "denied", privacy: .public)")
            return granted
        } catch {
            alarmLog.error("Permission request failed: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }
    
    // MARK: - Schedule Dose 2 Reminders
    
    /// Schedule Dose 2 window reminders after Dose 1 is taken
    /// - Parameter dose1Time: Time Dose 1 was taken
    @discardableResult
    public func scheduleDose2Reminders(dose1Time: Date) async -> AlarmScheduleResult {
        reconciliationID = nil
        return await scheduleWindowGroup(dose1Time: dose1Time)
    }

    private func scheduleWindowGroup(dose1Time: Date, createWakeMetadata: Bool = true,
                                     sessionID: String? = nil) async -> AlarmScheduleResult {
        guard !restorePending, repositoryProvider()?.finalWakeForDose1 == nil else { return .failed(cancelledFailure()) }
        if let stop = reminderChoiceBarrier(for: sessionID ?? activeSessionIDProvider()) { return stop }
        // Stable identifiers require serialized ownership through cancellation cleanup.
        guard !reminderScheduleInFlight else { return .failed(cancelledFailure()) }
        reminderScheduleInFlight = true
        defer { reminderScheduleInFlight = false }
        let generation = beginScheduling(for: .reminders)
        let now = nowProvider()
        let timeZone = timeZoneProvider()
        let requests = makeReminderRequests(
            dose1Time: dose1Time,
            now: now,
            timeZone: timeZone
        )
        let prior = persistedSchedule
        if createWakeMetadata { ensureReconstructionMetadata(dose1Time: dose1Time, now: now, timeZone: timeZone) }

        let result = await performScheduleTransaction(
            group: .reminders,
            generation: generation,
            requests: requests,
            absoluteDeadline: nil
        )
        guard isCurrent(generation, for: .reminders) else { return .failed(cancelledFailure()) }

        switch result {
        case .scheduled(let receipt):
            reminderScheduled = true
            persistedSchedule?.remindersVerified = true
            persistedSchedule?.expectedReminderRequestIDs = receipt.scheduledIdentifiers
            persistedSchedule?.lastReconciledTimeZoneIdentifier = timeZone.identifier
            reconciledTimeZoneIdentifier = timeZone.identifier
            savePersistedSchedule()
        case .notNeeded:
            reminderScheduled = false
            // An empty desired set is verified only while scheduling is
            // enabled. Disabled notifications retain unverified intent so an
            // explicit retry can rebuild the group later.
            persistedSchedule?.remindersVerified = configurationProvider().notificationsEnabled
            persistedSchedule?.expectedReminderRequestIDs = []
            savePersistedSchedule()
        case .failed(let failure):
            if failure.previousScheduleRestored, let prior {
                persistedSchedule = prior
                reminderScheduled = prior.remindersVerified
            } else {
                reminderScheduled = false
                persistedSchedule?.remindersVerified = false
                persistedSchedule?.expectedReminderRequestIDs = []
                savePersistedSchedule()
            }
        }

        record(result: result, for: .reminders)
        return result
    }
    
    /// Cancel Dose 2 reminders and retain the actual cancellation cause in the
    /// privacy-safe diagnostic trail.
    public func cancelDose2Reminders(sessionId: String, reason: String = "dose2_completed_or_skipped") {
        invalidateScheduling(for: .reminders)
        let ids = Self.reminderNotificationIdentifiers
        notificationClient.removePendingRequests(withIdentifiers: ids)
        notificationClient.removeDeliveredNotifications(withIdentifiers: ids)
        reminderScheduled = false
        persistedSchedule?.remindersVerified = false
        persistedSchedule?.expectedReminderRequestIDs = []
        savePersistedSchedule()
        alarmLog.info("Dose 2 reminders cancelled")
        
        // Diagnostic logging: alarms cancelled
        for id in ids {
            Task {
                await DiagnosticLogger.shared.logAlarm(
                    .alarmCancelled,
                    sessionId: sessionId,
                    alarmId: id,
                    reason: reason
                )
            }
        }
    }
    
    // MARK: - Schedule Wake Alarm
    
    /// Schedule wake alarm for Dose 2
    /// - Parameters:
    ///   - time: Target wake time
    ///   - dose1Time: Time of Dose 1 (for window calculations)
    @discardableResult
    public func scheduleDose2Alarm(at time: Date, dose1Time: Date) async -> AlarmScheduleResult {
        reminderDecision = UUID()
        reconciliationID = nil
        return await scheduleWakeGroup(at: time, dose1Time: dose1Time)
    }

    private func scheduleWakeGroup(at time: Date, dose1Time: Date, sessionID: String? = nil) async -> AlarmScheduleResult {
        guard !restorePending, repositoryProvider()?.finalWakeForDose1 == nil else { return .failed(cancelledFailure()) }
        restoreCancellationVerified = false
        if let stop = reminderChoiceBarrier(for: sessionID ?? activeSessionIDProvider()) { return stop }
        // AlarmKit uses one stable app-owned identifier. Do not allow two
        // reentrant scheduling transactions to race across suspension points:
        // stale cleanup from the older transaction could otherwise remove the
        // newer verified alarm. A concurrent caller fails closed and may retry.
        guard !wakeScheduleInFlight else {
            let result = AlarmScheduleResult.failed(AlarmSchedulingFailure(
                code: .cancelled,
                failedIdentifier: NotificationID.dose2Alarm,
                detail: "Another Dose 2 alarm update is still in progress",
                previousScheduleRestored: false
            ))
            record(result: result, for: .wake)
            return result
        }
        wakeScheduleInFlight = true
        defer { wakeScheduleInFlight = false }
        let generation = beginScheduling(for: .wake)

        // Keep action titles in sync with current user snooze settings.
        registerNotificationCategories()
        let now = nowProvider()
        let timeZone = timeZoneProvider()

        // Validate wake time is in the future
        guard time > now else {
            alarmLog.warning("Cannot schedule alarm in the past")
            let failure = AlarmSchedulingFailure(
                code: .invalidDeadline,
                failedIdentifier: NotificationID.dose2Alarm,
                detail: "Wake deadline is not in the future",
                previousScheduleRestored: false
            )
            let result = AlarmScheduleResult.failed(failure)
            record(result: result, for: .wake)
            return result
        }

        let prior = persistedSchedule
        let candidate = makeScheduleMetadata(
            dose1Time: dose1Time,
            targetWakeTime: time,
            prior: prior,
            now: now,
            timeZone: timeZone
        )

        // Persist an unverified candidate for first-time scheduling so a failed
        // add can be retried without asking the user to log Dose 1 again. During
        // snooze/reschedule, retain a previously verified schedule until replacement succeeds.
        if prior?.wakeVerified != true {
            persistedSchedule = candidate
            targetWakeTime = time
            alarmScheduled = false
            savePersistedSchedule()
        }

        let requests = makeWakeRequests(
            targetWakeTime: time,
            dose1Time: dose1Time,
            now: now,
            timeZone: timeZone
        )
        let result = await performScheduleTransaction(
            group: .wake,
            generation: generation,
            requests: requests,
            absoluteDeadline: time
        )
        guard isCurrent(generation, for: .wake) else { return .failed(cancelledFailure()) }

        switch result {
        case .scheduled(let receipt):
            var committed = candidate
            committed.wakeVerified = true
            committed.expectedWakeRequestIDs = receipt.scheduledIdentifiers
            committed.lastReconciledTimeZoneIdentifier = timeZone.identifier
            persistedSchedule = committed
            targetWakeTime = time
            alarmScheduled = true
            alarmAcknowledged = false
            reconciledTimeZoneIdentifier = timeZone.identifier
            savePersistedSchedule()
            alarmLog.info("Dose 2 alarm scheduled for \(self.formatTime(time), privacy: .private)")
        case .notNeeded:
            persistedSchedule = candidate
            persistedSchedule?.wakeVerified = false
            persistedSchedule?.expectedWakeRequestIDs = []
            targetWakeTime = time
            alarmScheduled = false
            savePersistedSchedule()
        case .failed(let failure):
            if failure.previousScheduleRestored, let prior {
                persistedSchedule = prior
                targetWakeTime = prior.absoluteWakeDeadline
                alarmScheduled = prior.wakeVerified
                snoozeCount = prior.snoozeCount
            } else {
                persistedSchedule = candidate
                persistedSchedule?.wakeVerified = false
                persistedSchedule?.expectedWakeRequestIDs = []
                targetWakeTime = time
                alarmScheduled = false
                savePersistedSchedule()
            }
        }

        record(result: result, for: .wake)
        return result
    }
    
    // MARK: - System Wake Delivery

    var supportsSystemWakeAlarm: Bool { systemWakeAlarm != nil }
    // The notification switch also goes off on OS denial. Only the legacy
    // wake backend depends on it. AlarmKit checks its own authorization.
    private var wakeDeliveryEnabled: Bool { supportsSystemWakeAlarm || configurationProvider().notificationsEnabled }
    var lockScreenAlarmStatus: String {
        lastSystemAlarmCancellationError ?? systemWakeAlarm?.authorizationDescription ?? "This iOS version uses notification alarms, subject to Silent and Focus settings."
    }

    func authorizeSystemWakeAlarm() async {
        do {
            try await systemWakeAlarm?.requestAuthorization()
            _ = await reconcileSession(.shared, reason: .manualRetry, forceReschedule: true)
        } catch { lastSchedulingError = error.localizedDescription }
        objectWillChange.send()
    }

    private func systemWakeReceipt(at date: Date) -> AlarmScheduleResult {
        .scheduled(AlarmScheduleReceipt(group: NotificationGroup.wake.rawValue,
            scheduledIdentifiers: [SystemDoseAlarmFactory.requestIdentifier], absoluteDeadline: date,
            timeZoneIdentifier: timeZoneProvider().identifier))
    }

    private func systemWakeFailure(_ error: Error, restored: Bool = false) -> AlarmSchedulingFailure {
        AlarmSchedulingFailure(code: .systemAlarm, failedIdentifier: SystemDoseAlarmFactory.requestIdentifier,
            detail: error.localizedDescription, previousScheduleRestored: restored)
    }

    @discardableResult private func cancelSystemWakeAlarm() -> AlarmSchedulingFailure? {
        do {
            try systemWakeAlarm?.cancel()
            lastSystemAlarmCancellationError = nil
            return nil
        } catch {
            let message = "Could not cancel the system alarm: \(error.localizedDescription)"
            lastSystemAlarmCancellationError = message
            lastSchedulingError = message
            return systemWakeFailure(NSError(domain: "DoseTapAlarm", code: 2, userInfo: [NSLocalizedDescriptionKey: message]))
        }
    }

    private func performSystemWakeTransaction(client: any SystemDoseAlarmScheduling, at date: Date, generation: UInt64) async -> AlarmScheduleResult {
        var prior: Date?
        do {
            try await client.requestAuthorization()
            guard isCurrent(generation, for: .wake) else { return .failed(cancelledFailure()) }
            // Never roll back to a stale alarm that happens to share the ID.
            if let schedule = persistedSchedule, schedule.wakeVerified,
               SystemAlarmDeadline.matches(try client.deadline(), schedule.absoluteWakeDeadline) {
                prior = schedule.absoluteWakeDeadline
            }
            try await client.schedule(at: date)
            guard isCurrent(generation, for: .wake) else {
                try client.cancel()
                return .failed(cancelledFailure())
            }
            guard SystemAlarmDeadline.matches(try client.deadline(), date) else { throw SystemDoseAlarmError.verification }
            // Migration from the notification wake backend is role-specific.
            notificationClient.removePendingRequests(withIdentifiers: Self.wakeNotificationIdentifiers)
            notificationClient.removeDeliveredNotifications(withIdentifiers: Self.wakeNotificationIdentifiers)
            lastSystemAlarmCancellationError = nil
            return systemWakeReceipt(at: date)
        } catch {
            guard isCurrent(generation, for: .wake) else {
                cancelSystemWakeAlarm()
                return .failed(cancelledFailure())
            }
            let originalError = error
            var restored = false
            do {
                try client.cancel()
                if let prior, prior > nowProvider() {
                    try await client.schedule(at: prior)
                    guard isCurrent(generation, for: .wake) else {
                        try client.cancel()
                        return .failed(cancelledFailure())
                    }
                    try client.verifyScheduled(at: prior)
                    restored = true
                }
            } catch {
                return .failed(systemWakeFailure(NSError(domain: "DoseTapAlarm", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "\(originalError.localizedDescription) Previous alarm could not be restored: \(error.localizedDescription)"])))
            }
            return .failed(systemWakeFailure(originalError, restored: restored))
        }
    }

    // MARK: - Snooze
    
    /// Extend a future target, or use the action time when a follow-up is already ringing.
    /// - Parameter dose1Time: Original Dose 1 time for window recalculation
    /// - Returns: New target time, or nil if snooze not allowed
    public func snoozeAlarm(dose1Time: Date?, receipt: MedicationMutationReceipt? = nil, dose1EventID: String? = nil) async -> Date? {
        guard !restorePending, persistedSchedule?.hasPendingUndo != true else { return nil }
        let maxSnoozes = configuredMaxSnoozes
        guard maxSnoozes > 0 else {
            alarmLog.warning("Snooze disabled; max snoozes is 0")
            return nil
        }
        guard snoozeCount < maxSnoozes else {
            alarmLog.warning("Max snoozes reached: \(maxSnoozes, privacy: .public)")
            return nil
        }
        guard let currentTarget = targetWakeTime, let d1 = dose1Time else {
            alarmLog.warning("No alarm to snooze")
            return nil
        }
        guard wakeDeliveryEnabled else {
            alarmLog.warning("Snooze unavailable while wake delivery is disabled")
            return nil
        }

        let decisionTime = nowProvider()
        let context = DoseWindowCalculator(now: { decisionTime }).context(
            dose1At: d1,
            dose2TakenAt: nil,
            dose2Skipped: false,
            snoozeCount: snoozeCount
        )
        let policyInput = DoseRegistrationInput(
            dose1Time: d1,
            dose2Time: nil,
            dose2Skipped: false,
            snoozeCount: snoozeCount,
            windowPhase: context.phase,
            surface: .notificationAction
        )
        guard case .allowed = DoseRegistrationPolicy.evaluateSnooze(
            input: policyInput,
            at: decisionTime,
            config: DoseCore.DoseWindowConfig(maxSnoozes: maxSnoozes)
        ) else {
            alarmLog.warning("Snooze blocked by canonical dose-window policy")
            return nil
        }
        
        // Check if snooze is allowed (not within 15 min of window close)
        let snoozeMinutes = configuredSnoozeDurationMinutes
        let windowClose = d1.addingTimeInterval(240 * 60)
        let newTarget = max(currentTarget, decisionTime).addingTimeInterval(TimeInterval(snoozeMinutes * 60))
        let nearCloseThreshold = windowClose.addingTimeInterval(-15 * 60)
        
        if newTarget > nearCloseThreshold {
            alarmLog.warning("Snooze would exceed near-close threshold")
            return nil
        }
        
        // The next Undo may return to an alarm that was itself snoozed.
        let previous = persistedSchedule
        let result = await scheduleDose2Alarm(at: newTarget, dose1Time: d1)
        guard case .scheduled = result,
              targetWakeTime == newTarget,
              alarmScheduled else {
            alarmLog.error("Snooze reschedule failed")
            return nil
        }
        snoozeCount += 1
        if let receipt, let eventID = receipt.eventID {
            persistedSchedule?.previousSnoozeLink = previous?.snoozeLink
            let priorIDs = previous?.undoBinding?.snoozeIDs ?? (previous?.snoozeCount == 0 ? [] : nil)
            persistedSchedule?.undoBinding = dose1EventID.map {
                .init(sessionID: receipt.sessionId, dose1ID: $0, needsCleanup: false,
                      snoozeIDs: priorIDs.map { ($0 + [eventID]).sorted() })
            } ?? previous?.undoBinding
            persistedSchedule?.snoozeLink = .init(sessionID: receipt.sessionId, eventID: eventID, priorDeadline: currentTarget)
        }
        persistedSchedule?.snoozeCount = snoozeCount
        savePersistedSchedule()
        pruneExpiredReminderRequests(dose1Time: d1, now: decisionTime)
        
        alarmLog.info("Alarm snoozed +\(snoozeMinutes, privacy: .private)m to \(self.formatTime(newTarget), privacy: .private) (snooze \(self.snoozeCount, privacy: .private)/\(maxSnoozes, privacy: .private))")
        
        return newTarget
    }

    func canStartSnooze(in repo: SessionRepository) -> Bool {
        guard repo.finalWakeForDose1 == nil, !repo.checkInCompleted,
              !wakeScheduleInFlight, reconciliationID == nil, let schedule = persistedSchedule, schedule.undoBinding?.needsCleanup != true,
              !schedule.hasPendingUndo, schedule.snoozeCount == repo.snoozeCount, snoozeCount == repo.snoozeCount else { return false }
        return matchesUndoBinding(schedule, in: repo)
    }

    var canOfferSnoozeUndo: Bool {
        guard let schedule = persistedSchedule, !schedule.hasPendingUndo, let link = schedule.snoozeLink else { return false }
        return link.priorDeadline > nowProvider()
    }

    /// This stage is synchronous and changes no OS request. A restart can tell
    /// which side of the SQLite transaction won by comparing the original event set.
    func stageSnoozeUndo(_ target: MedicationUndo, in repository: SessionRepository) -> Bool {
        guard !wakeScheduleInFlight, !restorePending, canOfferSnoozeUndo,
              repository.canUndoSnooze(target), let schedule = persistedSchedule, matchesUndoBinding(schedule, in: repository),
              schedule.snoozeCount == repository.snoozeCount, schedule.snoozeCount > 0,
              let first = repository.dose1TimeForReminders,
              abs(schedule.dose1Time.timeIntervalSince(first)) < 0.001,
              let link = schedule.snoozeLink, link.eventID == target.eventID,
              link.sessionID == target.sessionId, link.priorDeadline < schedule.absoluteWakeDeadline else { return false }
        let ids = repository.fetchDoseEventsForActiveSession().map(\.id).sorted()
        guard ids.contains(link.eventID) else { return false }
        persistedSchedule?.snoozeLink?.pendingEventIDs = ids
        guard savePersistedSchedule() else { persistedSchedule = schedule; return false }
        reconciliationID = nil
        return true
    }

    /// Never repeat the diary write during recovery. Resolve the exact event
    /// revision first, then reuse the standard alarm verification and Retry path.
    private func resolveSnoozeUndo(in repository: SessionRepository) -> Bool {
        guard var schedule = persistedSchedule, let link = schedule.snoozeLink,
              let before = link.pendingEventIDs else { return true }
        guard link.sessionID == repository.activeSessionId,
              let first = repository.dose1TimeForReminders,
              abs(schedule.dose1Time.timeIntervalSince(first)) < 0.001 else { return false }
        let current = repository.fetchDoseEventsForActiveSession().map(\.id).sorted()
        if current == before, repository.snoozeCount == schedule.snoozeCount {
            schedule.snoozeLink?.pendingEventIDs = nil
        } else if current == before.filter({ $0 != link.eventID }),
                  before.contains(link.eventID), repository.snoozeCount == schedule.snoozeCount - 1 {
            schedule.snoozeLink = schedule.previousSnoozeLink
            schedule.previousSnoozeLink = nil
            schedule.snoozeCount = repository.snoozeCount
            schedule.undoBinding?.snoozeIDs = snoozeIDs(in: repository.checkedActiveDoseEvents)
            schedule.absoluteWakeDeadline = link.priorDeadline
            schedule.wakeVerified = false
            schedule.expectedWakeRequestIDs = []
            guard matchesUndoBinding(schedule, in: repository) else { return false }
            alarmScheduled = false
            targetWakeTime = link.priorDeadline
            snoozeCount = schedule.snoozeCount
        } else {
            return false
        }
        persistedSchedule = schedule
        return savePersistedSchedule()
    }

    enum SnoozeUndoResult { case unchanged, restored, needsAlarmReview }

    func undoSnooze(_ target: MedicationUndo, in repository: SessionRepository) async -> SnoozeUndoResult {
        guard stageSnoozeUndo(target, in: repository) else { return .unchanged }
        let generation = repository.dataResetGeneration
        guard repository.undoMedication(target).isCommitted else {
            // Nothing has reached either alarm scheduler. The verified snooze stays armed.
            persistedSchedule?.snoozeLink?.pendingEventIDs = nil
            savePersistedSchedule()
            return .unchanged
        }
        guard repository.verifyMedicationForAction(), resolveSnoozeUndo(in: repository),
              let desired = persistedSchedule, desired.snoozeCount == repository.snoozeCount else {
            if persistedSchedule?.hasPendingUndo == true {
                targetWakeTime = nil
                alarmScheduled = false
            }
            lastSchedulingError = "Snooze undone. Reload Tonight to verify the wake alarm."
            return .needsAlarmReview
        }
        let result = await scheduleDose2Alarm(at: desired.absoluteWakeDeadline, dose1Time: desired.dose1Time)
        guard generation == repository.dataResetGeneration, repository.activeSessionId == target.sessionId,
              repository.verifyMedicationForAction(), repository.dose2Time == nil, !repository.dose2Skipped,
              repository.snoozeCount == desired.snoozeCount, case .scheduled = result,
              targetWakeTime == desired.absoluteWakeDeadline, alarmScheduled else { return .needsAlarmReview }
        return .restored
    }

    // MARK: - Dose 2 outcome Undo

    struct OutcomeReminder {
        fileprivate let decision: UUID
        fileprivate let generation: UInt
        fileprivate let sessionID: String
        fileprivate let events: [DoseCore.StoredDoseEvent]
        fileprivate let disabled: Bool
        fileprivate let wake: PersistedAlarmSchedule?
        var needsCleanup = false
    }

    /// Skip can clear the production scheduler synchronously inside its commit.
    /// Capture before either write, without suspending the confirmation.
    func captureOutcomeReminder(in repo: SessionRepository) -> OutcomeReminder? {
        guard let id = repo.activeSessionId, let first = repo.dose1TimeForReminders else { return nil }
        let disabled = dose2RemindersDisabled(sessionId: id) || !wakeDeliveryEnabled
        let wake = persistedSchedule.flatMap { prior -> PersistedAlarmSchedule? in
            guard !disabled, !restorePending, !alarmAcknowledged, !wakeScheduleInFlight,
                  alarmScheduled, prior.wakeVerified, prior.absoluteWakeDeadline == targetWakeTime,
                  abs(prior.dose1Time.timeIntervalSince(first)) < 0.001,
                  prior.snoozeCount == snoozeCount, prior.snoozeCount == repo.snoozeCount,
                  !prior.hasPendingUndo, matchesUndoBinding(prior, in: repo) else { return nil }
            if let systemWakeAlarm, !SystemAlarmDeadline.matches(try? systemWakeAlarm.deadline(), prior.absoluteWakeDeadline) { return nil }
            return prior
        }
        return OutcomeReminder(decision: reminderDecision, generation: repo.dataResetGeneration,
                               sessionID: id, events: repo.checkedActiveDoseEvents, disabled: disabled, wake: wake)
    }

    private func snoozeIDs(in events: [DoseCore.StoredDoseEvent]) -> [String] {
        events.filter { CanonicalDoseEventType(canonicalizing: $0.eventType) == .snooze }.map(\.id).sorted()
    }

    private func matchesUndoBinding(_ schedule: PersistedAlarmSchedule, in repo: SessionRepository) -> Bool {
        guard let binding = schedule.undoBinding else { return true }
        let events = repo.checkedActiveDoseEvents
        let ids = snoozeIDs(in: events)
        guard let first = repo.dose1TimeForReminders, abs(first.timeIntervalSince(schedule.dose1Time)) < 0.001,
              binding.sessionID == repo.activeSessionId, schedule.snoozeCount == repo.snoozeCount,
              ids.count == schedule.snoozeCount, binding.snoozeIDs == nil || binding.snoozeIDs == ids,
              events.contains(where: { $0.id == binding.dose1ID && CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 })
        else { return false }
        if let link = schedule.snoozeLink {
            return link.sessionID == binding.sessionID && ids.contains(link.eventID)
        }
        return ids.isEmpty || binding.snoozeIDs == ids
    }

    /// A restart on either side of SQLite COMMIT must consult the ledger, not
    /// repeat a write or trust an earlier unsnoozed deadline. Store only IDs
    /// and prior alarm intent, never medication notes or questionnaire data.
    func commitOutcomeUndo(_ target: MedicationUndo, prior: OutcomeReminder?, in repo: SessionRepository) -> Bool {
        guard target.kind == .dose2 || target.kind == .dose2Skipped,
              repo.medicationUndo == target else { return false }
        guard let prior, let schedule = outcomeSchedule(prior, for: target, in: repo),
              schedule.absoluteWakeDeadline > nowProvider() else {
            return repo.undoMedication(target).isCommitted
        }
        // Leave the in-memory target empty throughout the transaction. Nothing
        // can ring on the strength of a pending recovery alone.
        guard alarmPreferences.data(forKey: Self.persistedScheduleKey) == nil,
              writeSchedule(schedule) else { return false }
        let staged = alarmPreferences.data(forKey: Self.persistedScheduleKey)
        guard repo.undoMedication(target).isCommitted else {
            if alarmPreferences.data(forKey: Self.persistedScheduleKey) == staged {
                alarmPreferences.removeObject(forKey: Self.persistedScheduleKey)
            }
            return false
        }
        // Reload Tonight can recover in this process even if the first
        // post-commit read failed. Only the checked resolver may arm it.
        if persistedSchedule == nil, targetWakeTime == nil, reminderDecision == prior.decision,
           repo.dataResetGeneration == prior.generation, alarmPreferences.data(forKey: Self.persistedScheduleKey) == staged {
            persistedSchedule = schedule
        }
        return true
    }

    private func outcomeSchedule(_ prior: OutcomeReminder, for target: MedicationUndo,
                                 in repo: SessionRepository) -> PersistedAlarmSchedule? {
        guard prior.sessionID == target.sessionId, prior.generation == repo.dataResetGeneration,
              repo.activeSessionId == target.sessionId, repo.activeSessionDate == target.sessionDate,
              !restorePending, !prior.disabled, !dose2RemindersDisabled(sessionId: target.sessionId),
              wakeDeliveryEnabled, reminderDecision == prior.decision,
              targetWakeTime == nil, var schedule = prior.wake,
              schedule.snoozeCount == repo.snoozeCount,
              schedule.snoozeLink?.eventID == target.events.last(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) == .snooze })?.id,
              schedule.snoozeLink == nil || schedule.snoozeLink?.sessionID == target.sessionId,
              let first = target.events.first(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 }),
              prior.events.map(\.id).sorted() == target.events.filter({ $0.id != target.eventID }).map(\.id).sorted()
        else { return nil }
        schedule.wakeVerified = false
        schedule.remindersVerified = false
        schedule.expectedWakeRequestIDs = []
        schedule.expectedReminderRequestIDs = []
        schedule.undoBinding = .init(sessionID: target.sessionId, dose1ID: first.id,
                                     needsCleanup: prior.needsCleanup, pendingEventIDs: prior.events.map(\.id).sorted(),
                                     snoozeIDs: snoozeIDs(in: prior.events))
        guard persistedSchedule == nil || persistedSchedule == schedule else { return nil }
        return schedule
    }

    /// The repository has just checked the full outcome revision and committed
    /// its reversal. Only its unchanged predecessor can own the restored wake.
    func restoreOutcomeReminder(_ prior: OutcomeReminder, for target: MedicationUndo,
                                in repo: SessionRepository) async -> String? {
        let warning = "The previous Dose 2 alarm could not be verified. Check Tonight."
        guard prior.sessionID == target.sessionId, prior.generation == repo.dataResetGeneration,
              target.kind == .dose2 || target.kind == .dose2Skipped,
              repo.activeSessionId == target.sessionId, repo.activeSessionDate == target.sessionDate,
              repo.verifyMedicationForAction(), repo.checkedActiveDoseEvents == prior.events,
              repo.dose2Time == nil, !repo.dose2Skipped, !repo.checkInCompleted, repo.finalWakeForDose1 == nil,
              repo.dose1TimeForReminders != nil, !restorePending else { return warning }
        if prior.disabled || dose2RemindersDisabled(sessionId: target.sessionId) || !wakeDeliveryEnabled {
            return prior.needsCleanup ? Dose2ReminderCompletion.unverified.warning : nil
        }
        guard var schedule = outcomeSchedule(prior, for: target, in: repo) else { return warning }
        guard schedule.absoluteWakeDeadline > nowProvider() else {
            // Remaining safety reminders cannot create a replacement wake on restart.
            if !prior.needsCleanup { _ = await scheduleWindowGroup(dose1Time: schedule.dose1Time, createWakeMetadata: false) }
            return "The previous Dose 2 alarm time is already past. Check Tonight."
        }

        schedule.undoBinding?.pendingEventIDs = nil
        persistedSchedule = schedule
        targetWakeTime = schedule.absoluteWakeDeadline
        snoozeCount = schedule.snoozeCount
        guard savePersistedSchedule() else { lastSchedulingError = warning; return warning }

        let report = await reconcileSession(repo, reason: .manualRetry, forceReschedule: true)
        guard reminderDecision == prior.decision, prior.generation == repo.dataResetGeneration,
              repo.verifyMedicationForAction(), repo.checkedActiveDoseEvents == prior.events,
              case .scheduled = report.wakeResult, alarmScheduled, targetWakeTime == schedule.absoluteWakeDeadline,
              snoozeCount == repo.snoozeCount, report.reminderResult.failure == nil,
              savePersistedSchedule() else { return lastSchedulingError ?? warning }
        return nil
    }

    // MARK: - Ringing Control

    public func checkForDueAlarm(now: Date = Date(), repository supplied: SessionRepository? = nil) {
        // Activation calls this before reconciliation. A staged reversal can
        // legitimately disagree with the ledger on either side of COMMIT.
        guard !restorePending, persistedSchedule?.hasPendingUndo != true, let target = targetWakeTime else { return }
        let repository = supplied ?? SessionRepository.shared
        guard repository.verifyMedicationForAction() else { return }
        // Foreground reconciliation below the due check owns verified cleanup.
        guard repository.finalWakeForDose1 == nil else { return }
        if repository.dose1TimeForReminders == nil || repository.activeSessionEnd != nil ||
            noAlarmApplies(to: repository.activeSessionId) ||
            (!wakeScheduleInFlight && persistedSchedule.map { !matchesUndoBinding($0, in: repository) } == true) ||
            repository.checkInCompleted || repository.dose2Time != nil || repository.dose2Skipped {
            clearDose2AlarmState()
            cancelAllAlarms()
            return
        }
        guard alarmScheduled else { return }
        guard !alarmAcknowledged else {
            // Defensive cleanup in case a stale target survives an acknowledged alarm.
            clearDose2AlarmState()
            return
        }
        if target <= now {
            startRinging()
        }
    }

    public func startRinging() {
        guard !isAlarmRinging else { return }
        isAlarmRinging = true
        if systemWakeAlarm == nil { playAlarmSound(); startVibrationLoop() }
    }

    public func stopRinging(acknowledge: Bool = true) {
        if acknowledge { reminderDecision = UUID() }
        silenceAlarm(acknowledge: acknowledge)
    }

    private func silenceAlarm(acknowledge: Bool) {
        isAlarmRinging = false
        alarmAcknowledged = acknowledge
        stopAlarmSound()
        stopVibrationLoop()
        usesSystemSoundFallback = false
        if acknowledge {
            invalidateScheduling(for: .wake)
            invalidateScheduling(for: .reminders)
            targetWakeTime = nil
            clearSavedTargetWakeTime()
        }
    }

    public func acknowledgeAlarm() {
        reminderDecision = UUID()
        clearDose2AlarmState()
        cancelAllAlarms()
    }
    
    // MARK: - Cancel

    /// The Settings switch controls notification delivery only. Keep the chosen
    /// deadline, snooze history and independent AlarmKit transaction intact.
    func disableDoseNotifications() async -> Dose2ReminderCompletion {
        guard !configurationProvider().notificationsEnabled else { return .notApplicable }
        let generation = beginScheduling(for: .reminders)
        let disabled = AlarmScheduleResult.notNeeded(reason: "Notifications disabled")
        if !supportsSystemWakeAlarm {
            invalidateScheduling(for: .wake)
            silenceAlarm(acknowledge: false)
            alarmScheduled = false
            persistedSchedule?.wakeVerified = false
            persistedSchedule?.expectedWakeRequestIDs = []
            record(result: disabled, for: .wake)
        }
        let ids = Self.wakeNotificationIdentifiers + Self.reminderNotificationIdentifiers
        notificationClient.removePendingRequests(withIdentifiers: ids)
        notificationClient.removeDeliveredNotifications(withIdentifiers: ids)
        reminderScheduled = false
        persistedSchedule?.remindersVerified = false
        persistedSchedule?.expectedReminderRequestIDs = []
        if persistedSchedule != nil { savePersistedSchedule() }
        let verified = await verifyNotificationCancellation(additionalIDs: [])
        guard isCurrent(generation, for: .reminders), !configurationProvider().notificationsEnabled else {
            return .notApplicable
        }
        guard verified else {
            lastSchedulingError = "Dose notifications are off, but a reminder may still sound. Retry turning them off."
            return .unverified
        }
        record(result: disabled, for: .reminders)
        return .cancelled
    }

    private static let noAlarmSessionKey = "alarmService_no_alarm_session_v1"
    private var unsavedOptOut: String?

    private func savedIdentifier(_ key: String) throws -> String? {
        guard let data = try alarmPreferences.readData(forKey: key) else { return nil }
        guard let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw EventStorage.AlarmHandoffError.unreadableChoice
        }
        return value
    }

    private func saveOptOut(_ sessionID: String) -> Bool {
        let saved = alarmPreferences.set(sessionID, forKey: Self.noAlarmSessionKey)
        unsavedOptOut = saved ? nil : sessionID
        return saved
    }

    // A failed protected read is neither consent to schedule nor proof that an
    // existing alarm should be cancelled. Leave it alone and surface a retry.
    private func reminderChoiceBarrier(for sessionID: String?) -> AlarmScheduleResult? {
        do {
            let optedOut = try unsavedOptOut ?? savedIdentifier(Self.noAlarmSessionKey)
            guard let optedOut, sessionID == nil || sessionID == optedOut else { return nil }
            return .notNeeded(reason: "No alarm selected")
        } catch {
            let message = "Could not read this night's alarm choice. Unlock your iPhone and retry the alarm check."
            lastSchedulingError = message
            return .failed(AlarmSchedulingFailure(code: .missingReconstructionMetadata,
                failedIdentifier: nil, detail: message, previousScheduleRestored: false))
        }
    }

    // An unknown identity cannot override a saved opt-out. A verified
    // different night must never inherit the previous night's choice.
    private func noAlarmApplies(to sessionID: String?) -> Bool {
        reminderChoiceBarrier(for: sessionID) != nil
    }

    func dose2RemindersDisabled(sessionId: String) -> Bool {
        (unsavedOptOut ?? alarmPreferences.string(forKey: Self.noAlarmSessionKey)) == sessionId
    }

    @discardableResult
    func allowDose2Reminders() -> Bool {
        reminderDecision = UUID()
        alarmPreferences.removeObject(forKey: Self.noAlarmSessionKey)
        do {
            guard try savedIdentifier(Self.noAlarmSessionKey) == nil else { return false }
            unsavedOptOut = nil
            return true
        } catch { return false }
    }

    /// Explicit reminder preference; this never changes a medication outcome.
    func disableDose2Reminders(sessionId: String, activeSessionId: () -> String?) async -> Dose2ReminderCompletion {
        guard sessionId == activeSessionId() else { return .notApplicable }
        reminderDecision = UUID()
        let saved = saveOptOut(sessionId)
        let result = await cancelAndVerifyDose2Reminders(sessionId: sessionId, activeSessionId: activeSessionId)
        if !saved, sessionId == activeSessionId(), unsavedOptOut == sessionId {
            lastSchedulingError = "No alarm could not be saved. Verify the alarm status and retry before closing DoseTap."
            return .unverified
        }
        if result == .unverified, sessionId == activeSessionId(), dose2RemindersDisabled(sessionId: sessionId) {
            lastSchedulingError = "No alarm selected, but reminder cancellation could not be verified."
        }
        return result
    }

    /// Called only after a taken/explicit-skip transaction commits. Stable alarm
    /// IDs belong to the active session; historical writes must not touch them.
    func completeDose2Reminders(sessionId: String, activeSessionId: () -> String?) async -> Dose2ReminderCompletion {
        let pendingReviewID = restoreReview?.id
        let result = await cancelAndVerifyDose2Reminders(sessionId: sessionId, activeSessionId: activeSessionId)
        if let pendingReviewID, restoreReview?.id == pendingReviewID, activeSessionId() == sessionId {
            restoreReview = nil
            if result == .cancelled {
                restoreCancellationVerified = true
                finishRestore()
            } else {
                lastSchedulingError = result.warning
            }
        }
        return result
    }

    /// The saved wake is the durable reason to reconcile on launch. Neither a
    /// previous process's success nor a generic scheduling error proves its status.
    struct FinalWakeContext: Equatable {
        fileprivate let sessionID: String
        fileprivate let date: String
        fileprivate let revision: UInt
        fileprivate let dose1ID: String
        fileprivate let first: Date
        fileprivate let wakeStamp: String

        @MainActor fileprivate init?(_ repo: SessionRepository) {
            guard let session = repo.activeSessionId, let date = repo.activeSessionDate,
                  repo.activeSessionEnd == nil, let wake = repo.finalWakeForDose1,
                  let dose = repo.checkedActiveDoseEvents.first(where: {
                      CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1
                  }) else { return nil }
            sessionID = session
            self.date = date
            revision = repo.dataResetGeneration
            dose1ID = dose.id
            first = dose.timestamp
            // Match the diary's precision across a reload of the same wake.
            wakeStamp = AppFormatters.iso8601Fractional.string(from: wake)
        }
    }

    @Published private var finalWakeResult: (context: FinalWakeContext, verified: Bool)?
    private var finalWakeChanges: AnyCancellable?
    @Published private var finalWakeCheck: (context: FinalWakeContext, generations: [NotificationGroup: UInt64],
                                            readback: Task<Bool, Never>)?

    static let finalWakeWarning = "Wake saved. The Dose 2 alarm or reminders may still sound. Retry alarm cancellation in Tonight."

    var finalWakeCancellationNotice: FinalWakeContext? {
        guard let finalWakeResult, !finalWakeResult.verified else { return nil }
        return finalWakeResult.context
    }

    func finalWakeCancellationVerified(in repo: SessionRepository) -> Bool {
        guard let finalWakeResult else { return false }
        return finalWakeResult.verified && finalWakeResult.context == FinalWakeContext(repo)
            && finalWakeCheck?.context != finalWakeResult.context
    }

    /// A cold launch or interrupted check also lacks proof. Keep a failed
    /// check actionable until its replacement has actually verified removal.
    func finalWakeCancellationForRetry(in repo: SessionRepository) -> FinalWakeContext? {
        guard let current = FinalWakeContext(repo) else { return nil }
        if current == finalWakeCancellationNotice { return current }
        guard finalWakeCheck?.context != current, finalWakeResult?.context != current else { return nil }
        return current
    }

    private func clearFinalWakeWarning(in repo: SessionRepository) {
        if repo.sleepEventSaveError == Self.finalWakeWarning { repo.sleepEventSaveError = nil }
        if lastSchedulingError == Self.finalWakeWarning { lastSchedulingError = nil }
    }

    private func publishFinalWakeResult(_ context: FinalWakeContext, in repo: SessionRepository,
                                        verified: Bool, fromWakeLog: Bool) -> Dose2ReminderCompletion {
        guard context == FinalWakeContext(repo) else { return .notApplicable }
        finalWakeChanges = repo.sessionDidChange.sink { [weak self, weak repo] in
            guard let self, let repo, context != FinalWakeContext(repo) else { return }
            self.finalWakeChanges = nil
            self.finalWakeResult = nil
            self.clearFinalWakeWarning(in: repo)
        }
        finalWakeResult = (context, verified)
        if verified {
            clearFinalWakeWarning(in: repo)
            return .cancelled
        }
        lastSchedulingError = Self.finalWakeWarning
        if fromWakeLog, repo.sleepEventSaveError == nil { repo.sleepEventSaveError = Self.finalWakeWarning }
        return .unverified
    }

    /// A stale button must never fall through to scheduling the current night.
    @discardableResult
    func retryFinalWakeCancellation(_ notice: FinalWakeContext, in repo: SessionRepository) async -> Dose2ReminderCompletion {
        guard notice == finalWakeCancellationForRetry(in: repo) else { return .notApplicable }
        return await completeFinalWake(in: repo, sessionId: notice.sessionID, wakeTime: repo.finalWakeForDose1)
    }

    /// A committed final wake ends alarm delivery, without resolving medication
    /// or changing the user's reminder choice. Recheck before touching stable IDs.
    @discardableResult
    func completeFinalWake(in repo: SessionRepository, sessionId: String?, wakeTime: Date?,
                           fromWakeLog: Bool = false) async -> Dose2ReminderCompletion {
        guard let context = FinalWakeContext(repo), context.sessionID == sessionId, let wakeTime,
              context.wakeStamp == AppFormatters.iso8601Fractional.string(from: wakeTime) else { return .notApplicable }
        guard repo.verifyMedicationForAction(),
              let saved = try? repo.sessionPresentation(sessionID: context.sessionID, date: context.date).0,
              abs(saved.timeIntervalSince(wakeTime)) <= 0.001 else {
            return publishFinalWakeResult(context, in: repo, verified: false, fromWakeLog: fromWakeLog)
        }
        if finalWakeCheck?.context != context || finalWakeCheck?.generations != scheduleGenerations {
            // Superseding this readback must not revive an earlier success.
            if finalWakeResult?.verified == true { finalWakeResult = nil }
            cancelAllAlarms()
            clearDose2AlarmState()
            restoreReview = nil
            let generations = scheduleGenerations
            finalWakeCheck = (context, generations, Task {
                guard generations == scheduleGenerations, context == FinalWakeContext(repo) else { return false }
                return await verifyAlarmCancellation(additionalIDs: [])
            })
        }
        guard let check = finalWakeCheck else { return .notApplicable }
        let verified = await check.readback.value
        if finalWakeCheck?.generations == check.generations { finalWakeCheck = nil }
        guard check.generations == scheduleGenerations, context == FinalWakeContext(repo) else { return .notApplicable }
        guard verified, !wakeScheduleInFlight, !reminderScheduleInFlight else {
            return publishFinalWakeResult(context, in: repo, verified: false, fromWakeLog: fromWakeLog)
        }
        if restorePending {
            restoreCancellationVerified = true
            finishRestore()
        }
        return publishFinalWakeResult(context, in: repo, verified: true, fromWakeLog: fromWakeLog)
    }

    private func cancelAndVerifyDose2Reminders(sessionId: String, activeSessionId: () -> String?) async -> Dose2ReminderCompletion {
        // Read identity in this actor turn, rather than accepting a snapshot captured before await.
        guard sessionId == activeSessionId() else { return .notApplicable }
        cancelAllAlarms()
        clearDose2AlarmState()
        return await verifyAlarmCancellation(additionalIDs: []) ? .cancelled : .unverified
    }

    /// Post-commit reset cleanup; no medication or database write is performed.
    func prepareAlarmsForDataReset() {
        finishRestore()
        cancelAllAlarms()
        clearDose2AlarmState()
        notificationClient.removePendingRequests(withIdentifiers: SupplyReminderService.allRequestIDs)
        notificationClient.removeDeliveredNotifications(withIdentifiers: SupplyReminderService.allRequestIDs)
    }

    func verifyDataResetAlarmCancellation() async -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--uitesting-reset-cleanup-warning") { return false }
        #endif
        return await verifyAlarmCancellation(additionalIDs: SupplyReminderService.allRequestIDs)
    }

    /// Cancellation is issued in the same actor turn as the Dose 1 removal.
    /// This readback may suspend, but must never cancel a replacement session.
    func verifyDose1UndoCancellation() async -> Bool {
        await verifyAlarmCancellation(additionalIDs: [])
    }

    private func verifyAlarmCancellation(additionalIDs: [String]) async -> Bool {
        let systemFailed: Bool
        do {
            let remainingAlarm = try systemWakeAlarm?.containsAlarm() == true
            systemFailed = lastSystemAlarmCancellationError != nil || remainingAlarm
            if remainingAlarm, lastSystemAlarmCancellationError == nil {
                lastSystemAlarmCancellationError = "Could not verify cancellation of the Dose 2 system alarm."
                lastSchedulingError = lastSystemAlarmCancellationError
            }
        }
        catch { return false }
        let notificationsCleared = await verifyNotificationCancellation(additionalIDs: additionalIDs)
        return !systemFailed && notificationsCleared
    }

    private func verifyNotificationCancellation(additionalIDs: [String]) async -> Bool {
        let owned = Set(Self.wakeNotificationIdentifiers + Self.reminderNotificationIdentifiers + additionalIDs)
        let pending = await notificationClient.pendingRequests()
        let delivered = await notificationClient.deliveredIdentifiers()
        // Readback may race a new session. Never perform further cancellation
        // after suspension, and never remove identifiers outside the owned set.
        guard let delivered,
              !pending.contains(where: { owned.contains($0.identifier) }),
              owned.isDisjoint(with: delivered) else { return false }
        return true
    }
    
    /// Cancel all scheduled alarms
    public func cancelAllAlarms() {
        invalidateScheduling(for: .wake)
        cancelSystemWakeAlarm()
        invalidateScheduling(for: .reminders)
        let ids = Self.wakeNotificationIdentifiers + Self.reminderNotificationIdentifiers
        notificationClient.removePendingRequests(withIdentifiers: ids)
        notificationClient.removeDeliveredNotifications(withIdentifiers: ids)
        
        alarmScheduled = false
        reminderScheduled = false
        persistedSchedule?.wakeVerified = false
        persistedSchedule?.remindersVerified = false
        persistedSchedule?.expectedWakeRequestIDs = []
        persistedSchedule?.expectedReminderRequestIDs = []
        savePersistedSchedule()
        alarmLog.info("All alarms cancelled")
    }

    /// Cancel only wake-alarm roles. Dose-window safety reminders are deliberately
    /// excluded so snooze and wake-target edits cannot erase them.
    public func cancelWakeAlarms() {
        reminderDecision = UUID()
        invalidateScheduling(for: .wake)
        cancelSystemWakeAlarm()
        notificationClient.removePendingRequests(withIdentifiers: Self.wakeNotificationIdentifiers)
        notificationClient.removeDeliveredNotifications(withIdentifiers: Self.wakeNotificationIdentifiers)
        alarmScheduled = false
        persistedSchedule?.wakeVerified = false
        persistedSchedule?.expectedWakeRequestIDs = []
        savePersistedSchedule()
    }

    /// Clear in-memory and persisted wake-alarm target state.
    public func clearDose2AlarmState() {
        silenceAlarm(acknowledge: true)
        targetWakeTime = nil
        clearSavedTargetWakeTime()
        snoozeCount = 0
        alarmScheduled = false
        reminderScheduled = false
        failuresByGroup.removeAll()
        lastSchedulingError = lastSystemAlarmCancellationError
        reconciledTimeZoneIdentifier = nil
    }
    
    /// Reset for new session
    public func resetForNewSession(closingSessionId: String) {
        if dose2RemindersDisabled(sessionId: closingSessionId) { allowDose2Reminders() }
        cancelAllAlarms()
        cancelDose2Reminders(sessionId: closingSessionId, reason: "new_session_reset")
        clearDose2AlarmState()
        reminderScheduled = false
    }
    
    // MARK: - Private Helpers
    
    static func absoluteDateComponents(
        for date: Date,
        in timeZone: TimeZone
    ) -> DateComponents {
        // A named civil timezone is ambiguous during the repeated hour at the
        // end of daylight-saving time. Freeze the zone's offset *at this
        // absolute instant* so UNCalendarNotificationTrigger cannot choose the
        // other occurrence of the same wall-clock components. The named zone
        // remains in notification userInfo and persisted reconciliation data.
        let triggerTimeZone = TimeZone(
            secondsFromGMT: timeZone.secondsFromGMT(for: date)
        ) ?? TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = triggerTimeZone
        var components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        components.calendar = calendar
        components.timeZone = triggerTimeZone
        return components
    }

    private func makeNotificationRequest(
        id: String,
        title: String,
        body: String,
        at date: Date,
        timeZone: TimeZone,
        group: NotificationGroup,
        sound: UNNotificationSound?,
        isCritical: Bool = false,
        category: String? = nil
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound
        content.interruptionLevel = isCritical ? .critical : .timeSensitive
        content.userInfo = [
            "dosetap_absolute_deadline": date.timeIntervalSince1970,
            "dosetap_schedule_timezone": timeZone.identifier,
            "dosetap_notification_group": group.rawValue,
        ]
        if let category {
            content.categoryIdentifier = category
        }

        let components = Self.absoluteDateComponents(for: date, in: timeZone)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }

    private func makeWakeRequests(
        targetWakeTime: Date,
        dose1Time: Date,
        now: Date,
        timeZone: TimeZone
    ) -> [UNNotificationRequest] {
        let windowClose = dose1Time.addingTimeInterval(240 * 60)
        let minutesRemaining = Int(windowClose.timeIntervalSince(targetWakeTime) / 60)
        var requests: [UNNotificationRequest] = []

        requests.append(makeNotificationRequest(
            id: NotificationID.dose2Alarm,
            title: "Dose 2 Reminder",
            body: "Your planned Dose 2 window is open. \(TimeIntervalMath.formatMinutes(minutesRemaining)) remaining before the window closes.",
            at: targetWakeTime,
            timeZone: timeZone,
            group: .wake,
            sound: alarmNotificationSound(),
            isCritical: canUseCriticalAlerts,
            category: NotificationCategory.alarm
        ))

        let preAlarmTime = targetWakeTime.addingTimeInterval(-5 * 60)
        if preAlarmTime > now {
            requests.append(makeNotificationRequest(
                id: NotificationID.dose2PreAlarm,
                title: "Dose 2 Reminder in 5 Minutes",
                body: "Your scheduled Dose 2 reminder is coming up.",
                at: preAlarmTime,
                timeZone: timeZone,
                group: .wake,
                sound: .default,
                category: NotificationCategory.alarm
            ))
        }

        for index in 1...3 {
            let followUpTime = targetWakeTime.addingTimeInterval(TimeInterval(index * 2 * 60))
            if followUpTime > now, followUpTime < windowClose {
                requests.append(makeNotificationRequest(
                    id: "\(NotificationID.followUp)_\(index)",
                    title: "Dose 2 Reminder \(index)",
                    body: "\(TimeIntervalMath.formatMinutes(max(0, minutesRemaining - (index * 2)))) remaining in your planned Dose 2 window.",
                    at: followUpTime,
                    timeZone: timeZone,
                    group: .wake,
                    sound: alarmNotificationSound(),
                    isCritical: canUseCriticalAlerts,
                    category: NotificationCategory.alarm
                ))
            }
        }

        return requests
    }

    private func makeReminderRequests(
        dose1Time: Date,
        now: Date,
        timeZone: TimeZone
    ) -> [UNNotificationRequest] {
        let configuration = configurationProvider()
        guard configuration.notificationsEnabled else { return [] }
        let windowOpen = dose1Time.addingTimeInterval(150 * 60)
        let windowClose = dose1Time.addingTimeInterval(240 * 60)
        let warning15 = windowClose.addingTimeInterval(-15 * 60)
        let warning5 = windowClose.addingTimeInterval(-5 * 60)
        var requests: [UNNotificationRequest] = []

        if configuration.windowOpenAlert, windowOpen > now {
            requests.append(makeNotificationRequest(
                id: NotificationID.secondDose,
                title: "Dose 2 Window Open",
                body: "150 minutes have elapsed since Dose 1. Open DoseTap to record Dose 2 if taken.",
                at: windowOpen,
                timeZone: timeZone,
                group: .reminders,
                sound: .default
            ))
        }
        if configuration.fifteenMinWarning, warning15 > now {
            requests.append(makeNotificationRequest(
                id: NotificationID.windowWarning15,
                title: "15 Minutes Left in Window",
                body: "\(TimeIntervalMath.formatMinutes(15)) remaining in your planned Dose 2 window.",
                at: warning15,
                timeZone: timeZone,
                group: .reminders,
                sound: .default
            ))
        }
        if configuration.fiveMinWarning, warning5 > now {
            requests.append(makeNotificationRequest(
                id: NotificationID.windowWarning5,
                title: "5 Minutes Left in Window",
                body: "5 minutes remain in your planned Dose 2 window. Open DoseTap to record what happened.",
                at: warning5,
                timeZone: timeZone,
                group: .reminders,
                sound: notificationSound(isCritical: true),
                isCritical: canUseCriticalAlerts
            ))
        }

        return requests
    }

    private func performScheduleTransaction(
        group: NotificationGroup,
        generation: UInt64,
        requests: [UNNotificationRequest],
        absoluteDeadline: Date?
    ) async -> AlarmScheduleResult {
        let allGroupIdentifiers = identifiers(for: group)
        if group == .wake, let systemWakeAlarm, let absoluteDeadline {
            return await performSystemWakeTransaction(client: systemWakeAlarm, at: absoluteDeadline, generation: generation)
        }

        guard configurationProvider().notificationsEnabled else {
            notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
            return .notNeeded(reason: "Notifications disabled")
        }

        let authorization = await notificationClient.authorizationStatus()
        guard isCurrent(generation, for: group) else { return .failed(cancelledFailure()) }
        switch authorization {
        case .authorized, .provisional, .ephemeral:
            break
        case .denied:
            notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
            return .failed(AlarmSchedulingFailure(
                code: .authorizationDenied,
                failedIdentifier: nil,
                detail: "Notification authorization is denied",
                previousScheduleRestored: false
            ))
        case .notDetermined:
            notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
            return .failed(AlarmSchedulingFailure(
                code: .authorizationRequired,
                failedIdentifier: nil,
                detail: "Notification authorization is not determined",
                previousScheduleRestored: false
            ))
        @unknown default:
            notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
            return .failed(AlarmSchedulingFailure(
                code: .authorizationDenied,
                failedIdentifier: nil,
                detail: "Notification authorization status is unsupported",
                previousScheduleRestored: false
            ))
        }

        let priorRequests = await notificationClient.pendingRequests()
            .filter { allGroupIdentifiers.contains($0.identifier) }
        guard isCurrent(generation, for: group) else {
            notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
            return .failed(cancelledFailure())
        }

        guard !requests.isEmpty else {
            notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
            return .notNeeded(reason: "No enabled future notifications")
        }

        let desiredIdentifiers = Set(requests.map(\.identifier))
        for request in requests {
            do {
                try await notificationClient.add(request)
            } catch {
                guard isCurrent(generation, for: group) else {
                    notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
                    return .failed(cancelledFailure())
                }
                let restored = await rollback(group: group, generation: generation, to: priorRequests)
                await logSchedulingError(
                    identifier: request.identifier,
                    detail: error.localizedDescription
                )
                return .failed(AlarmSchedulingFailure(
                    code: .addFailed,
                    failedIdentifier: request.identifier,
                    detail: error.localizedDescription,
                    previousScheduleRestored: restored && !priorRequests.isEmpty
                ))
            }

            guard isCurrent(generation, for: group) else {
                notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
                return .failed(cancelledFailure())
            }
        }

        let staleIdentifiers = allGroupIdentifiers.filter { !desiredIdentifiers.contains($0) }
        if !staleIdentifiers.isEmpty {
            notificationClient.removePendingRequests(withIdentifiers: staleIdentifiers)
        }

        let pending = await notificationClient.pendingRequests()
        guard isCurrent(generation, for: group) else {
            notificationClient.removePendingRequests(withIdentifiers: allGroupIdentifiers)
            return .failed(cancelledFailure())
        }

        let actualByIdentifier = Dictionary(
            uniqueKeysWithValues: pending
                .filter { allGroupIdentifiers.contains($0.identifier) }
                .map { ($0.identifier, $0) }
        )
        let missing = desiredIdentifiers.filter { actualByIdentifier[$0] == nil }.sorted()
        let unexpected = Set(actualByIdentifier.keys).subtracting(desiredIdentifiers).sorted()
        let mismatched = requests.compactMap { desired -> String? in
            guard let actual = actualByIdentifier[desired.identifier] else { return nil }
            return requestsMatch(actual, desired) ? nil : desired.identifier
        }.sorted()

        guard missing.isEmpty, unexpected.isEmpty, mismatched.isEmpty else {
            let restored = await rollback(group: group, generation: generation, to: priorRequests)
            let detail = "missing=\(missing.joined(separator: ",")); unexpected=\(unexpected.joined(separator: ",")); mismatched=\(mismatched.joined(separator: ","))"
            await logSchedulingError(identifier: nil, detail: detail)
            return .failed(AlarmSchedulingFailure(
                code: .verificationFailed,
                failedIdentifier: missing.first ?? mismatched.first ?? unexpected.first,
                detail: detail,
                previousScheduleRestored: restored && !priorRequests.isEmpty
            ))
        }

        let receipt = AlarmScheduleReceipt(
            group: group.rawValue,
            scheduledIdentifiers: desiredIdentifiers.sorted(),
            absoluteDeadline: absoluteDeadline,
            timeZoneIdentifier: timeZoneProvider().identifier
        )
        await logVerifiedSchedule(requests)
        return .scheduled(receipt)
    }

    private func rollback(
        group: NotificationGroup,
        generation: UInt64,
        to priorRequests: [UNNotificationRequest]
    ) async -> Bool {
        let allIdentifiers = identifiers(for: group)
        notificationClient.removePendingRequests(withIdentifiers: allIdentifiers)
        do {
            for request in priorRequests {
                try await notificationClient.add(request)
                guard isCurrent(generation, for: group) else {
                    notificationClient.removePendingRequests(withIdentifiers: allIdentifiers)
                    return false
                }
            }
        } catch {
            alarmLog.error("Notification rollback failed: \(error.localizedDescription, privacy: .private)")
            notificationClient.removePendingRequests(withIdentifiers: allIdentifiers)
            return false
        }
        let restored = await notificationClient.pendingRequests()
            .filter { allIdentifiers.contains($0.identifier) }
        guard isCurrent(generation, for: group) else {
            notificationClient.removePendingRequests(withIdentifiers: allIdentifiers)
            return false
        }
        let restoredByIdentifier = Dictionary(
            uniqueKeysWithValues: restored.map { ($0.identifier, $0) }
        )
        let didRestore = Set(restoredByIdentifier.keys)
            == Set(priorRequests.map(\.identifier))
            && priorRequests.allSatisfy { prior in
                guard let actual = restoredByIdentifier[prior.identifier] else {
                    return false
                }
                return requestsMatch(actual, prior)
            }
        if !didRestore {
            notificationClient.removePendingRequests(withIdentifiers: allIdentifiers)
        }
        return didRestore
    }

    private func requestsMatch(
        _ actual: UNNotificationRequest,
        _ desired: UNNotificationRequest
    ) -> Bool {
        guard
            let actualTrigger = actual.trigger as? UNCalendarNotificationTrigger,
            let desiredTrigger = desired.trigger as? UNCalendarNotificationTrigger,
            let actualDate = actualTrigger.nextTriggerDate(),
            let desiredDate = desiredTrigger.nextTriggerDate()
        else {
            return false
        }
        return abs(actualDate.timeIntervalSince(desiredDate)) < 1
            && actualTrigger.dateComponents.timeZone?.identifier
                == desiredTrigger.dateComponents.timeZone?.identifier
            && (actual.content.userInfo["dosetap_schedule_timezone"] as? String)
                == (desired.content.userInfo["dosetap_schedule_timezone"] as? String)
    }

    private func identifiers(for group: NotificationGroup) -> [String] {
        switch group {
        case .wake: return Self.wakeNotificationIdentifiers
        case .reminders: return Self.reminderNotificationIdentifiers
        }
    }

    private func beginScheduling(for group: NotificationGroup) -> UInt64 {
        let next = (scheduleGenerations[group] ?? 0) &+ 1
        scheduleGenerations[group] = next
        return next
    }

    private func invalidateScheduling(for group: NotificationGroup) {
        reconciliationID = nil
        _ = beginScheduling(for: group)
    }

    private func isCurrent(_ generation: UInt64, for group: NotificationGroup) -> Bool {
        scheduleGenerations[group] == generation
    }

    private func cancelledFailure() -> AlarmSchedulingFailure {
        AlarmSchedulingFailure(
            code: .cancelled,
            failedIdentifier: nil,
            detail: "Scheduling generation was invalidated",
            previousScheduleRestored: false
        )
    }

    private func record(result: AlarmScheduleResult, for group: NotificationGroup) {
        switch result {
        case .scheduled, .notNeeded:
            failuresByGroup.removeValue(forKey: group)
        case .failed(let failure):
            failuresByGroup[group] = failure
        }
        let groupMessages = failuresByGroup
            .sorted { $0.key.rawValue < $1.key.rawValue }
            .map { $0.value.userMessage }
        lastSchedulingError = (groupMessages + [lastSystemAlarmCancellationError].compactMap { $0 }).joined(separator: " ").nilIfEmpty
    }

    private func logVerifiedSchedule(_ requests: [UNNotificationRequest]) async {
        let sessionId = SessionRepository.shared.currentSessionIdString()
        for request in requests {
            let date = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
            alarmLog.info("Verified notification \(request.identifier, privacy: .private)")
            await DiagnosticLogger.shared.logAlarm(
                .alarmScheduled,
                sessionId: sessionId,
                alarmId: request.identifier,
                scheduledFor: date
            )
        }
    }

    private func logSchedulingError(identifier: String?, detail: String) async {
        alarmLog.error("Failed to schedule notification \(identifier ?? "unknown", privacy: .private): \(detail, privacy: .private)")
        let sessionId = SessionRepository.shared.currentSessionIdString()
        await DiagnosticLogger.shared.logError(
            .errorNotification,
            sessionId: sessionId,
            reason: "Failed to schedule \(identifier ?? "unknown"): \(detail)"
        )
    }

    // MARK: - Encrypted restore

    struct RestoreReview: Equatable {
        let id = UUID()
        let sessionID: String
        let eventID: String
        let first: Date
        let snoozes: Int
    }

    private struct OriginalChoice: Decodable {
        let dose2_reminder_enabled: Bool?
        let time_precision: String?
    }

    // A boolean crash guard only. Startup must know to stop scheduling even
    // before protected data becomes available. Store no session information here.
    private static let restoreKey = "alarmService_restoreNeedsVerification_v1"
    @Published private(set) var restorePending = false
    @Published private(set) var restoreReview: RestoreReview?
    @Published private(set) var restoreCancellationVerified = false
    private var priorSessionID: String?
    private var restoreInFlight = false

    /// Arm the restart guard before entering synchronous database replacement.
    /// A failed import leaves every existing alarm and review untouched.
    func protectingRestore<T>(_ replace: () throws -> T) rethrows -> T {
        defaults.set(true, forKey: Self.restoreKey)
        do { return try replace() }
        catch {
            if error as? EncryptedBackupError == .recoveryRequired {
                // The chosen diary still needs verification at startup. Prevent
                // old callbacks and schedules from being applied meanwhile.
                restorePending = true
                restoreReview = nil
                invalidateScheduling(for: .wake)
                invalidateScheduling(for: .reminders)
            } else {
                defaults.set(restorePending, forKey: Self.restoreKey)
            }
            throw error
        }
    }

    /// Called on the same actor turn as the successful replacement. Do not
    /// cancel any pending requests until the restored ledger is readable.
    func prepareAfterRestore(_ repository: SessionRepository) {
        priorSessionID = repository.activeSessionId
        restoreCancellationVerified = false
        lastSchedulingError = nil
        invalidateScheduling(for: .wake)
        invalidateScheduling(for: .reminders)
        stopRinging(acknowledge: false)
        alarmScheduled = false
        reminderScheduled = false
        restoreReview = nil
        restorePending = true
        defaults.set(true, forKey: Self.restoreKey)
        repository.reloadAfterRestore()
    }

    private func finishRestore() {
        restoreReview = nil
        priorSessionID = nil
        restorePending = false
        defaults.removeObject(forKey: Self.restoreKey)
    }

    private func restoreReport(_ reason: ReconciliationReason, _ result: AlarmScheduleResult) -> AlarmReconciliationReport {
        AlarmReconciliationReport(reason: reason, detectedMissingIdentifiers: [], repairedIdentifiers: [],
                                  wakeResult: result, reminderResult: result)
    }

    /// The initial choice can prove an opt-out, but never proves that an alarm
    /// was not subsequently stopped. Preserve a future local deadline only if
    /// the exact dose, count and OS wake still agree.
    private func verifiedLocalWake(_ dose: StoredEventExportRecord, in repository: SessionRepository) async throws -> Bool {
        guard let priorSessionID, priorSessionID == repository.activeSessionId,
              try savedIdentifier(Self.adoptedHandoffKey) == dose.id,
              !noAlarmApplies(to: priorSessionID), wakeDeliveryEnabled,
              let prior = persistedSchedule, !prior.hasPendingUndo, prior.wakeVerified, prior.snoozeCount == repository.snoozeCount,
              matchesUndoBinding(prior, in: repository),
              abs(prior.dose1Time.timeIntervalSince(dose.timestampUTC)) < 0.001 else { return false }
        let target = prior.absoluteWakeDeadline, now = nowProvider()
        let config = DoseCore.DoseWindowConfig()
        guard target > now,
              target >= dose.timestampUTC.addingTimeInterval(Double(config.minIntervalMin * 60)),
              target <= dose.timestampUTC.addingTimeInterval(Double(config.maxIntervalMin * 60)) else { return false }
        if let systemWakeAlarm { return SystemAlarmDeadline.matches(try systemWakeAlarm.deadline(), target) }
        let pending = await notificationClient.pendingRequests()
        let expected = makeWakeRequests(targetWakeTime: target, dose1Time: dose.timestampUTC, now: now, timeZone: timeZoneProvider())
        return reconciliationIssues(desired: expected, pending: pending, group: .wake).isEmpty
    }

    private func reconcileRestoredSession(_ repository: SessionRepository,
                                          reason: ReconciliationReason) async -> AlarmReconciliationReport {
        let superseded = restoreReport(reason, .failed(cancelledFailure()))
        guard !restoreInFlight else { return superseded }
        restoreInFlight = true
        defer { restoreInFlight = false }
        func warning(_ detail: String) -> AlarmReconciliationReport {
            lastSchedulingError = detail
            return restoreReport(reason, .failed(AlarmSchedulingFailure(code: .restoreReview, failedIdentifier: nil,
                detail: detail, previousScheduleRestored: false)))
        }
        do {
            let dose = try repository.restoredAlarmDose()
            let id = repository.activeSessionId
            let generation = scheduleGenerations
            var review: RestoreReview?
            var optOut = false
            if let dose, let id {
                let choice = try dose.details.map { try JSONDecoder().decode(OriginalChoice.self, from: Data($0.utf8)) }
                let first = dose.timestampUTC
                let now = nowProvider()
                if let precision = choice?.time_precision, !["exact", "approximate", "unknown"].contains(precision) {
                    throw ExportReadError.unreadable
                }
                let eligible = choice?.time_precision != "unknown" && first <= now &&
                    now < first.addingTimeInterval(Double(DoseCore.DoseWindowConfig().maxIntervalMin * 60))
                if eligible, try await verifiedLocalWake(dose, in: repository) {
                    guard scheduleGenerations == generation, id == repository.activeSessionId,
                          try repository.restoredAlarmDose()?.id == dose.id,
                          let target = persistedSchedule?.absoluteWakeDeadline, target > nowProvider() else { return superseded }
                    try repository.storage.retireAlarmHandoff(eventID: dose.id)
                    guard allowDose2Reminders() else { throw EventStorage.AlarmHandoffError.unreadableChoice }
                    finishRestore()
                    return await reconcileSession(repository, reason: reason, forceReschedule: true)
                }
                guard scheduleGenerations == generation, id == repository.activeSessionId,
                      try repository.restoredAlarmDose()?.id == dose.id else { return superseded }
                let priorOptOut = try unsavedOptOut ?? savedIdentifier(Self.noAlarmSessionKey)
                optOut = priorOptOut == id || choice?.dose2_reminder_enabled == false
                if eligible && !optOut {
                    review = RestoreReview(sessionID: id, eventID: dose.id, first: first, snoozes: repository.snoozeCount)
                }
                // A restored pending initial write must not bypass this decision on restart.
                try repository.storage.retireAlarmHandoff(eventID: dose.id)
                guard alarmPreferences.set(dose.id, forKey: Self.adoptedHandoffKey) else {
                    throw EventStorage.AlarmHandoffError.unreadableChoice
                }
            }
            restoreReview = nil
            cancelAllAlarms()
            clearDose2AlarmState()
            if optOut, let id {
                guard saveOptOut(id) else { throw EventStorage.AlarmHandoffError.unreadableChoice }
            } else if !allowDose2Reminders() { throw EventStorage.AlarmHandoffError.unreadableChoice }
            let expected = scheduleGenerations
            let cleared = await verifyAlarmCancellation(additionalIDs: [])
            guard expected == scheduleGenerations, repository.activeSessionId == id, restorePending else { return superseded }
            guard cleared, !wakeScheduleInFlight, !reminderScheduleInFlight else {
                return warning("Could not verify that the previous alarm and reminders were removed. Retry the alarm check.")
            }
            if let review {
                restoreReview = review
                return warning("The previous alarm may have been stopped or changed. Choose a new time or keep reminders off.")
            }
            restoreCancellationVerified = true
            finishRestore()
            return restoreReport(reason, .notNeeded(reason: optOut ? "No alarm selected" : "No active alarm needed"))
        } catch {
            restoreReview = nil
            return warning("Could not verify the restored night or alarm. Check the record and alarm permissions, then retry.")
        }
    }

    func availableRestoreIntervals(_ review: RestoreReview) -> [Int] {
        guard wakeDeliveryEnabled, !dose2RemindersDisabled(sessionId: review.sessionID) else { return [] }
        let now = nowProvider()
        return UserSettingsManager.shared.validTargetOptions.filter {
            review.first.addingTimeInterval(Double($0 * 60)) > now
        }
    }

    /// A manual choice authorizes only this alarm, never a medication write.
    func resolveRestoredAlarm(_ review: RestoreReview, minutes: Int?, in repository: SessionRepository) async {
        guard !restoreInFlight, restorePending, restoreReview == review,
              repository.activeSessionId == review.sessionID, repository.snoozeCount == review.snoozes,
              let dose = try? repository.restoredAlarmDose(), dose.id == review.eventID,
              dose.timestampUTC == review.first, repository.dose1TimeForReminders == review.first,
              minutes.map({ availableRestoreIntervals(review).contains($0) }) ?? true else {
            lastSchedulingError = "The night or alarm time changed. Check the restored night again."
            return
        }
        if let minutes {
            guard allowDose2Reminders() else {
                lastSchedulingError = "Could not save the new alarm choice. Retry the alarm check."
                return
            }
            snoozeCount = review.snoozes
            let target = review.first.addingTimeInterval(Double(minutes * 60))
            persistedSchedule = makeScheduleMetadata(dose1Time: review.first, targetWakeTime: target,
                prior: nil, now: nowProvider(), timeZone: timeZoneProvider())
            targetWakeTime = target
            guard savePersistedSchedule() else {
                lastSchedulingError = "Could not save the new alarm time. Retry the alarm check."
                return
            }
        } else if !saveOptOut(review.sessionID) {
            lastSchedulingError = "Could not save the No alarm choice. Retry the alarm check."
            return
        }
        finishRestore()
        let report = await reconcileSession(repository, reason: .manualRetry, forceReschedule: true)
        if minutes == nil, dose2RemindersDisabled(sessionId: review.sessionID),
           report.wakeResult.failure == nil, report.reminderResult.failure == nil {
            restoreCancellationVerified = true
        }
    }

    // MARK: Reconciliation and Retry

    private static let adoptedHandoffKey = "alarmService_adoptedDose1Event"

    /// Both reviewed editors replace the administration UUID. Carry an existing
    /// wake across that exact replacement only when the occurrence and snoozes
    /// are unchanged. A time edit starts a new plan even if its alarm is past.
    func stageEditedDose1Alarm(_ review: HistoryRecordSnapshot, in repo: SessionRepository) -> Date? {
        guard !restorePending, repo.finalWakeForDose1 == nil,
              repo.activeSessionId == review.sessionId, repo.activeSessionDate == review.sessionDate,
              !noAlarmApplies(to: review.sessionId), let first = repo.dose1TimeForReminders,
              repo.dose2Time == nil, !repo.dose2Skipped, !repo.checkInCompleted,
              let dose = repo.checkedActiveDoseEvents.first(where: { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 })
        else { return nil }
        let ids = snoozeIDs(in: repo.checkedActiveDoseEvents)
        guard ids.count == repo.snoozeCount, ids == snoozeIDs(in: review.events) else { return nil }
        let previous = review.events.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 }
        var schedule: PersistedAlarmSchedule
        if let previous, !previous.hasUnknownOccurrenceTime, previous.timestamp == first,
           let prior = persistedSchedule, let binding = prior.undoBinding {
            guard !prior.hasPendingUndo, binding.sessionID == review.sessionId, binding.dose1ID == previous.id,
                  binding.snoozeIDs == nil || binding.snoozeIDs == ids,
                  prior.snoozeCount == repo.snoozeCount, abs(prior.dose1Time.timeIntervalSince(first)) < 0.001,
                  prior.absoluteWakeDeadline == targetWakeTime else { return nil }
            schedule = prior
        } else {
            let target = first.addingTimeInterval(Double(repo.activeDoseTargetMinutes) * 60)
            schedule = makeScheduleMetadata(dose1Time: first, targetWakeTime: target, prior: nil,
                                            now: nowProvider(), timeZone: timeZoneProvider())
            schedule.snoozeCount = repo.snoozeCount
            cancelAllAlarms()
        }
        schedule.undoBinding = .init(sessionID: review.sessionId, dose1ID: dose.id,
                                     needsCleanup: schedule.undoBinding?.needsCleanup ?? false, snoozeIDs: ids)
        guard matchesUndoBinding(schedule, in: repo) else { return nil }
        invalidateScheduling(for: .wake)
        invalidateScheduling(for: .reminders)
        guard allowDose2Reminders() else { return nil }
        persistedSchedule = schedule
        targetWakeTime = schedule.absoluteWakeDeadline
        snoozeCount = schedule.snoozeCount
        return savePersistedSchedule() ? schedule.absoluteWakeDeadline : nil
    }

    /// Stage a committed initial choice before suspension. Retrying the same event must
    /// preserve a subsequent snooze, acknowledgement or explicit reminder change.
    @discardableResult
    func adoptReviewedAlarmChoice(from repository: SessionRepository) throws -> String? {
        guard repository.finalWakeForDose1 == nil, let sessionID = repository.activeSessionId, let dose1 = repository.dose1Time,
              let handoff = try repository.storage.pendingAlarmHandoff(sessionID: sessionID) else { return nil }
        guard abs(dose1.timeIntervalSince(handoff.dose1)) < 0.001 else { throw EventStorage.AlarmHandoffError.unreadableChoice }
        guard try savedIdentifier(Self.adoptedHandoffKey) != handoff.eventID else { return handoff.eventID }
        // A newly committed Dose 1 supersedes any review of the previous session.
        if restorePending { finishRestore() }
        invalidateScheduling(for: .wake)
        invalidateScheduling(for: .reminders)
        if let minutes = handoff.intervalMinutes {
            snoozeCount = 0
            alarmAcknowledged = false
            alarmScheduled = false
            reminderScheduled = false
            guard allowDose2Reminders() else { throw EventStorage.AlarmHandoffError.unreadableChoice }
            let target = dose1.addingTimeInterval(TimeInterval(minutes * 60))
            persistedSchedule = makeScheduleMetadata(dose1Time: dose1, targetWakeTime: target,
                prior: nil, now: nowProvider(), timeZone: timeZoneProvider())
            targetWakeTime = target
            guard savePersistedSchedule() else { throw EventStorage.AlarmHandoffError.unreadableChoice }
        } else {
            guard saveOptOut(sessionID) else {
                cancelAllAlarms()
                clearDose2AlarmState()
                throw EventStorage.AlarmHandoffError.unreadableChoice
            }
        }
        guard alarmPreferences.set(handoff.eventID, forKey: Self.adoptedHandoffKey) else {
            throw EventStorage.AlarmHandoffError.unreadableChoice
        }
        return handoff.eventID
    }

    /// Lifecycle and retry entry point. The active medication projection determines
    /// eligibility; reconstructing notifications never changes that projection.
    @discardableResult
    func reconcileSession(_ repository: SessionRepository, reason: ReconciliationReason,
                          forceReschedule: Bool = false) async -> AlarmReconciliationReport {
        if restorePending && repository.lastStorageReadFailed { repository.reload() }
        func report(_ result: AlarmScheduleResult) -> AlarmReconciliationReport {
            record(result: result, for: .wake)
            record(result: result, for: .reminders)
            return AlarmReconciliationReport(reason: reason, detectedMissingIdentifiers: [], repairedIdentifiers: [],
                                             wakeResult: result, reminderResult: result)
        }
        do {
            // An unreadable or stale projection cannot authorize cancellation, adoption or replay.
            guard repository.verifyMedicationForAction() else {
                return report(.failed(AlarmSchedulingFailure(code: .missingReconstructionMetadata, failedIdentifier: nil,
                    detail: "Medication records could not be verified. Reload Tonight before retrying alarms.",
                    previousScheduleRestored: false)))
            }
            if let wake = repository.finalWakeForDose1 {
                let cleanup = await completeFinalWake(in: repository, sessionId: repository.activeSessionId, wakeTime: wake)
                switch cleanup {
                case .cancelled: return restoreReport(reason, .notNeeded(reason: "Final wake logged"))
                case .notApplicable: return restoreReport(reason, .failed(cancelledFailure()))
                case .unverified:
                    return restoreReport(reason, .failed(AlarmSchedulingFailure(code: .verificationFailed,
                        failedIdentifier: nil, detail: "Final wake reminder cancellation needs verification",
                        previousScheduleRestored: false)))
                }
            }
            let reminderTime = repository.dose1TimeForReminders
            let missingTime = repository.dose1Time != nil && reminderTime == nil
            if restorePending { return await reconcileRestoredSession(repository, reason: reason) }
            guard let dose1 = reminderTime, repository.dose2Time == nil, !repository.dose2Skipped,
                  repository.activeSessionEnd == nil, !repository.checkInCompleted else {
                if missingTime || targetWakeTime != nil || persistedSchedule != nil || repository.dose2Time != nil || repository.dose2Skipped {
                    cancelAllAlarms()
                    clearDose2AlarmState()
                    let generations = scheduleGenerations
                    let verified = await verifyAlarmCancellation(additionalIDs: [])
                    guard generations == scheduleGenerations else {
                        let stale = AlarmScheduleResult.failed(cancelledFailure())
                        return AlarmReconciliationReport(reason: reason, detectedMissingIdentifiers: [], repairedIdentifiers: [],
                                                         wakeResult: stale, reminderResult: stale)
                    }
                    if !verified {
                        return report(.failed(AlarmSchedulingFailure(code: .verificationFailed, failedIdentifier: nil,
                            detail: "Dose 2 reminder cancellation needs verification", previousScheduleRestored: false)))
                    }
                }
                return report(.notNeeded(reason: "No unresolved active Dose 1"))
            }
            let handoff = try adoptReviewedAlarmChoice(from: repository)
            if handoff == nil, let prior = persistedSchedule,
               abs(prior.dose1Time.timeIntervalSince(dose1)) >= 0.001 {
                cancelAllAlarms()
                clearDose2AlarmState()
                throw EventStorage.AlarmHandoffError.unreadableChoice
            }
            guard resolveSnoozeUndo(in: repository) else {
                // The projection was checked above. Neither side of the staged
                // transaction owns this revision. A failed save after resolution
                // is different and keeps its corrected in-memory intent for Retry.
                if persistedSchedule?.snoozeLink?.pendingEventIDs != nil {
                    cancelAllAlarms()
                    clearDose2AlarmState()
                }
                return report(.failed(AlarmSchedulingFailure(code: .missingReconstructionMetadata, failedIdentifier: nil,
                    detail: "Check the current snooze and session before retrying the alarm.", previousScheduleRestored: false)))
            }
            if let schedule = persistedSchedule, let binding = schedule.undoBinding {
                guard matchesUndoBinding(schedule, in: repository) else {
                    cancelAllAlarms()
                    clearDose2AlarmState()
                    throw EventStorage.AlarmHandoffError.unreadableChoice
                }
                if let expected = binding.pendingEventIDs {
                    guard repository.checkedActiveDoseEvents.map(\.id).sorted() == expected,
                          schedule.absoluteWakeDeadline > nowProvider(),
                          !dose2RemindersDisabled(sessionId: binding.sessionID),
                          wakeDeliveryEnabled else {
                        cancelAllAlarms()
                        clearDose2AlarmState()
                        return report(.failed(AlarmSchedulingFailure(code: .missingReconstructionMetadata,
                            failedIdentifier: nil, detail: "The previous wake is no longer available. Check Tonight.",
                            previousScheduleRestored: false)))
                    }
                    persistedSchedule?.undoBinding?.pendingEventIDs = nil
                    targetWakeTime = schedule.absoluteWakeDeadline
                    snoozeCount = schedule.snoozeCount
                }
                // A same-session correction may reuse the exact Dose 1 instant.
                // Invalidate suspended writes only while this schedule still owns them.
                let changes = repository.sessionDidChange.sink { [weak self, weak repository] in
                    guard let self, let repository, let current = self.persistedSchedule, !current.hasPendingUndo,
                          current.undoBinding?.dose1ID == binding.dose1ID, repository.medicationProjectionIsCurrent(),
                          !self.matchesUndoBinding(current, in: repository) || repository.dose1TimeForReminders == nil ||
                          repository.dose2Time != nil || repository.dose2Skipped else { return }
                    self.cancelAllAlarms()
                    self.clearDose2AlarmState()
                }
                defer { changes.cancel() }
                if binding.needsCleanup {
                    cancelAllAlarms()
                    let generations = scheduleGenerations
                    let cleared = await verifyAlarmCancellation(additionalIDs: [])
                    guard generations == scheduleGenerations, repository.verifyMedicationForAction(),
                          matchesUndoBinding(schedule, in: repository) else { return restoreReport(reason, .failed(cancelledFailure())) }
                    guard cleared else {
                        return report(.failed(AlarmSchedulingFailure(code: .verificationFailed, failedIdentifier: nil,
                            detail: "Reminder cancellation needs verification", previousScheduleRestored: false)))
                    }
                    persistedSchedule?.undoBinding?.needsCleanup = false
                }
                return await reconcileVerifiedRequests(reason: reason, dose1Time: dose1, forceReschedule: forceReschedule,
                                                       activeSessionID: { repository.activeSessionId })
            }
            let result = await reconcileVerifiedRequests(reason: reason, dose1Time: dose1, forceReschedule: forceReschedule,
                                                         activeSessionID: { repository.activeSessionId })
            if let handoff, result.wakeResult.failure == nil, result.reminderResult.failure == nil {
                try repository.storage.retireAlarmHandoff(eventID: handoff)
            }
            return result
        } catch {
            return report(.failed(AlarmSchedulingFailure(code: .missingReconstructionMetadata, failedIdentifier: nil,
                detail: "The saved Dose 1 reminder choice needs verification. Retry from Tonight.",
                previousScheduleRestored: false)))
        }
    }

    /// Reconcile persisted intent with pending notification requests. Medication
    /// deadlines are absolute `Date` values; timezone changes only alter the
    /// calendar representation used by `UNCalendarNotificationTrigger`.
    @discardableResult
    public func reconcilePendingRequests(
        reason: ReconciliationReason,
        dose1Time fallbackDose1Time: Date? = nil,
        forceReschedule: Bool = false
    ) async -> AlarmReconciliationReport {
        let repository = repositoryProvider()
        if repository?.finalWakeForDose1 != nil || persistedSchedule?.undoBinding != nil || persistedSchedule?.hasPendingUndo == true {
            return await reconcileSession(repository ?? .shared, reason: reason, forceReschedule: forceReschedule)
        }
        return await reconcileVerifiedRequests(reason: reason, dose1Time: fallbackDose1Time, forceReschedule: forceReschedule,
                                               activeSessionID: activeSessionIDProvider)
    }

    private func reconcileVerifiedRequests(reason: ReconciliationReason, dose1Time fallbackDose1Time: Date?,
                                           forceReschedule: Bool, activeSessionID: () -> String?) async -> AlarmReconciliationReport {
        guard !restorePending else { return restoreReport(reason, .failed(cancelledFailure())) }
        let sessionID = activeSessionID()
        if let barrier = reminderChoiceBarrier(for: sessionID) {
            if barrier.failure != nil { return restoreReport(reason, barrier) }
            guard let session = sessionID else { return restoreReport(reason, .failed(cancelledFailure())) }
            let saved = unsavedOptOut == nil || saveOptOut(session)
            let cancellation = await cancelAndVerifyDose2Reminders(sessionId: session, activeSessionId: activeSessionID)
            let result: AlarmScheduleResult
            if !saved {
                result = .failed(AlarmSchedulingFailure(code: .verificationFailed, failedIdentifier: nil,
                    detail: "Could not save the No alarm choice. Verify the alarm status and retry.", previousScheduleRestored: false))
            } else if cancellation == .cancelled {
                result = .notNeeded(reason: "No alarm selected")
            } else {
                result = .failed(AlarmSchedulingFailure(code: .verificationFailed, failedIdentifier: nil,
                    detail: "No alarm selected, but reminder cancellation could not be verified", previousScheduleRestored: false))
            }
            if activeSessionID() == session, dose2RemindersDisabled(sessionId: session) {
                record(result: result, for: .wake)
                record(result: result, for: .reminders)
            }
            return AlarmReconciliationReport(reason: reason, detectedMissingIdentifiers: [], repairedIdentifiers: [],
                wakeResult: result, reminderResult: result)
        }

        let superseded = AlarmScheduleResult.failed(cancelledFailure())
        func cancelledReport() -> AlarmReconciliationReport {
            AlarmReconciliationReport(reason: reason, detectedMissingIdentifiers: [], repairedIdentifiers: [],
                                      wakeResult: superseded, reminderResult: superseded)
        }
        guard !wakeScheduleInFlight, !reminderScheduleInFlight else { return cancelledReport() }
        let id = UUID()
        reconciliationID = id
        defer { if reconciliationID == id { reconciliationID = nil } }

        let now = nowProvider()
        let timeZone = timeZoneProvider()

        if persistedSchedule == nil,
           let fallbackDose1Time,
           let targetWakeTime {
            persistedSchedule = makeScheduleMetadata(
                dose1Time: fallbackDose1Time,
                targetWakeTime: targetWakeTime,
                prior: nil,
                now: now,
                timeZone: timeZone
            )
            savePersistedSchedule()
        }

        guard let metadata = persistedSchedule else {
            if targetWakeTime == nil {
                let result = AlarmScheduleResult.notNeeded(
                    reason: "No persisted alarm schedule"
                )
                record(result: result, for: .wake)
                record(result: result, for: .reminders)
                return AlarmReconciliationReport(
                    reason: reason,
                    detectedMissingIdentifiers: [],
                    repairedIdentifiers: [],
                    wakeResult: result,
                    reminderResult: result
                )
            }
            let failure = AlarmSchedulingFailure(
                code: .missingReconstructionMetadata,
                failedIdentifier: nil,
                detail: "No persisted Dose 1 and absolute wake deadline",
                previousScheduleRestored: false
            )
            let result = AlarmScheduleResult.failed(failure)
            record(result: result, for: .wake)
            record(result: result, for: .reminders)
            return AlarmReconciliationReport(
                reason: reason,
                detectedMissingIdentifiers: [],
                repairedIdentifiers: [],
                wakeResult: result,
                reminderResult: result
            )
        }

        targetWakeTime = metadata.absoluteWakeDeadline
        snoozeCount = metadata.snoozeCount

        let wakeRequests = metadata.absoluteWakeDeadline > now
            ? makeWakeRequests(
                targetWakeTime: metadata.absoluteWakeDeadline,
                dose1Time: metadata.dose1Time,
                now: now,
                timeZone: timeZone
            )
            : []
        let reminderRequests = makeReminderRequests(
            dose1Time: metadata.dose1Time,
            now: now,
            timeZone: timeZone
        )
        let pending = await notificationClient.pendingRequests()
        guard reconciliationID == id, activeSessionID() == sessionID else { return cancelledReport() }
        // Matching requests can survive a permission change. Recheck before
        // reusing either notification group, independently of AlarmKit.
        var canReuseNotifications = configurationProvider().notificationsEnabled
        if canReuseNotifications, !pending.isEmpty {
            let status = await notificationClient.authorizationStatus()
            guard reconciliationID == id, activeSessionID() == sessionID else { return cancelledReport() }
            canReuseNotifications = [.authorized, .provisional, .ephemeral].contains(status)
        }
        let wakeIssues = reconciliationIssues(
            desired: wakeRequests,
            pending: pending,
            group: .wake
        )
        let reminderIssues = reconciliationIssues(
            desired: reminderRequests,
            pending: pending,
            group: .reminders
        )
        let detected = (wakeIssues + reminderIssues).sorted()
        let force = forceReschedule
            || reason == .timeZoneChange
            || reason == .significantTimeChange

        let wakeResult: AlarmScheduleResult
        let wakeNeedsRepair = systemWakeAlarm != nil || !canReuseNotifications || force || !wakeIssues.isEmpty || !metadata.wakeVerified
        if let systemWakeAlarm, metadata.absoluteWakeDeadline <= now {
            // A system alarm may still be sounding. Foregrounding must not silence it.
            do {
                if SystemAlarmDeadline.matches(try systemWakeAlarm.deadline(includingAlerting: true), metadata.absoluteWakeDeadline) {
                    wakeResult = systemWakeReceipt(at: metadata.absoluteWakeDeadline)
                    alarmScheduled = true
                } else {
                    wakeResult = .notNeeded(reason: "System alarm stopped or expired; medication remains unresolved")
                    alarmScheduled = false
                }
            } catch {
                wakeResult = .failed(systemWakeFailure(error))
                alarmScheduled = false
            }
            record(result: wakeResult, for: .wake)
        } else if wakeRequests.isEmpty {
            _ = beginScheduling(for: .wake)
            notificationClient.removePendingRequests(withIdentifiers: Self.wakeNotificationIdentifiers)
            alarmScheduled = false
            persistedSchedule?.wakeVerified = false
            persistedSchedule?.expectedWakeRequestIDs = []
            wakeResult = .notNeeded(reason: "Absolute wake deadline has passed")
            record(result: wakeResult, for: .wake)
        } else if wakeNeedsRepair {
            wakeResult = await scheduleWakeGroup(
                at: metadata.absoluteWakeDeadline,
                dose1Time: metadata.dose1Time,
                sessionID: sessionID
            )
        } else {
            let identifiers = wakeRequests.map(\.identifier).sorted()
            wakeResult = .scheduled(AlarmScheduleReceipt(
                group: NotificationGroup.wake.rawValue,
                scheduledIdentifiers: identifiers,
                absoluteDeadline: metadata.absoluteWakeDeadline,
                timeZoneIdentifier: timeZone.identifier
            ))
            alarmScheduled = true
            record(result: wakeResult, for: .wake)
        }

        guard reconciliationID == id, activeSessionID() == sessionID else { return cancelledReport() }
        let reminderResult: AlarmScheduleResult
        let reminderNeedsRepair = force
            || !canReuseNotifications
            || !configurationProvider().notificationsEnabled
            || !reminderIssues.isEmpty
            || !metadata.remindersVerified
        if reminderNeedsRepair {
            reminderResult = await scheduleWindowGroup(dose1Time: metadata.dose1Time, sessionID: sessionID)
        } else if reminderRequests.isEmpty {
            reminderResult = .notNeeded(reason: "No enabled future reminders")
            reminderScheduled = false
            record(result: reminderResult, for: .reminders)
        } else {
            let identifiers = reminderRequests.map(\.identifier).sorted()
            reminderResult = .scheduled(AlarmScheduleReceipt(
                group: NotificationGroup.reminders.rawValue,
                scheduledIdentifiers: identifiers,
                absoluteDeadline: nil,
                timeZoneIdentifier: timeZone.identifier
            ))
            reminderScheduled = true
            record(result: reminderResult, for: .reminders)
        }

        guard reconciliationID == id, activeSessionID() == sessionID else { return cancelledReport() }
        persistedSchedule?.lastReconciledTimeZoneIdentifier = timeZone.identifier
        reconciledTimeZoneIdentifier = timeZone.identifier
        savePersistedSchedule()

        let repaired = [wakeResult, reminderResult].flatMap { result -> [String] in
            guard case .scheduled(let receipt) = result else { return [] }
            if receipt.group == NotificationGroup.wake.rawValue, wakeNeedsRepair {
                return receipt.scheduledIdentifiers
            }
            if receipt.group == NotificationGroup.reminders.rawValue, reminderNeedsRepair {
                return receipt.scheduledIdentifiers
            }
            return []
        }.sorted()

        alarmLog.info("Alarm reconciliation \(reason.rawValue, privacy: .public): detected=\(detected.count, privacy: .public), repaired=\(repaired.count, privacy: .public)")
        return AlarmReconciliationReport(
            reason: reason,
            detectedMissingIdentifiers: detected,
            repairedIdentifiers: repaired,
            wakeResult: wakeResult,
            reminderResult: reminderResult
        )
    }

    @discardableResult
    public func retryLastSchedule(
        dose1Time: Date? = nil
    ) async -> AlarmReconciliationReport {
        await reconcilePendingRequests(
            reason: .manualRetry,
            dose1Time: dose1Time,
            forceReschedule: true
        )
    }

    private func reconciliationIssues(
        desired: [UNNotificationRequest],
        pending: [UNNotificationRequest],
        group: NotificationGroup
    ) -> [String] {
        let groupIdentifiers = Set(identifiers(for: group))
        let desiredByIdentifier = Dictionary(
            uniqueKeysWithValues: desired.map { ($0.identifier, $0) }
        )
        let pendingByIdentifier = Dictionary(
            uniqueKeysWithValues: pending
                .filter { groupIdentifiers.contains($0.identifier) }
                .map { ($0.identifier, $0) }
        )
        var issues = Set<String>()

        for (identifier, desiredRequest) in desiredByIdentifier {
            guard let actual = pendingByIdentifier[identifier] else {
                issues.insert(identifier)
                continue
            }
            if !requestsMatch(actual, desiredRequest) {
                issues.insert(identifier)
            }
        }
        for identifier in pendingByIdentifier.keys where desiredByIdentifier[identifier] == nil {
            issues.insert(identifier)
        }
        return issues.sorted()
    }

    private func pruneExpiredReminderRequests(dose1Time: Date, now: Date) {
        let desired = Set(makeReminderRequests(
            dose1Time: dose1Time,
            now: now,
            timeZone: timeZoneProvider()
        ).map(\.identifier))
        let stale = Self.reminderNotificationIdentifiers.filter { !desired.contains($0) }
        guard !stale.isEmpty else { return }
        notificationClient.removePendingRequests(withIdentifiers: stale)
        notificationClient.removeDeliveredNotifications(withIdentifiers: stale)
        persistedSchedule?.expectedReminderRequestIDs.removeAll { !desired.contains($0) }
        if !configurationProvider().notificationsEnabled {
            reminderScheduled = false
            persistedSchedule?.remindersVerified = false
        }
        savePersistedSchedule()
    }

    // MARK: Persisted reconstruction metadata

    private func makeScheduleMetadata(
        dose1Time: Date,
        targetWakeTime: Date,
        prior: PersistedAlarmSchedule?,
        now: Date,
        timeZone: TimeZone
    ) -> PersistedAlarmSchedule {
        let retainingWake = prior?.dose1Time == dose1Time && prior?.absoluteWakeDeadline == targetWakeTime
        return PersistedAlarmSchedule(
            schemaVersion: PersistedAlarmSchedule.currentSchemaVersion,
            dose1Time: dose1Time,
            absoluteWakeDeadline: targetWakeTime,
            createdAt: prior?.createdAt ?? now,
            originTimeZoneIdentifier: prior?.originTimeZoneIdentifier ?? timeZone.identifier,
            lastReconciledTimeZoneIdentifier: timeZone.identifier,
            snoozeCount: prior?.snoozeCount ?? snoozeCount,
            wakeVerified: false,
            remindersVerified: prior?.remindersVerified ?? false,
            expectedWakeRequestIDs: [],
            expectedReminderRequestIDs: prior?.expectedReminderRequestIDs ?? [],
            snoozeLink: retainingWake ? prior?.snoozeLink : nil,
            previousSnoozeLink: retainingWake ? prior?.previousSnoozeLink : nil,
            undoBinding: retainingWake ? prior?.undoBinding : nil
        )
    }

    private func ensureReconstructionMetadata(
        dose1Time: Date,
        now: Date,
        timeZone: TimeZone
    ) {
        guard persistedSchedule == nil else { return }
        let defaultTarget = targetWakeTime
            ?? dose1Time.addingTimeInterval(
                TimeInterval(DoseCore.DoseWindowConfig().defaultTargetMin * 60)
            )
        persistedSchedule = makeScheduleMetadata(
            dose1Time: dose1Time,
            targetWakeTime: defaultTarget,
            prior: nil,
            now: now,
            timeZone: timeZone
        )
        targetWakeTime = defaultTarget
        savePersistedSchedule()
    }

    @discardableResult
    private func savePersistedSchedule() -> Bool {
        guard let persistedSchedule else {
            alarmPreferences.removeObject(forKey: Self.persistedScheduleKey)
            alarmPreferences.removeObject(forKey: Self.legacyTargetWakeTimeKey)
            return true
        }
        return writeSchedule(persistedSchedule)
    }

    private func writeSchedule(_ persistedSchedule: PersistedAlarmSchedule) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        do {
            let data = try encoder.encode(persistedSchedule)
            guard alarmPreferences.set(data, forKey: Self.persistedScheduleKey) else { return false }
            alarmPreferences.removeObject(forKey: Self.legacyTargetWakeTimeKey)
            return alarmPreferences.data(forKey: Self.persistedScheduleKey) == data
        } catch {
            alarmLog.error("Failed to persist alarm reconstruction metadata: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    private func clearSavedTargetWakeTime() {
        persistedSchedule = nil
        alarmPreferences.removeObject(forKey: Self.persistedScheduleKey)
        alarmPreferences.removeObject(forKey: Self.legacyTargetWakeTimeKey)
    }

    private func loadTargetWakeTime() {
        if let data = alarmPreferences.data(forKey: Self.persistedScheduleKey) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            if let metadata = try? decoder.decode(PersistedAlarmSchedule.self, from: data),
               metadata.schemaVersion == PersistedAlarmSchedule.currentSchemaVersion {
                persistedSchedule = metadata
                if !metadata.hasPendingUndo {
                    targetWakeTime = metadata.absoluteWakeDeadline
                    snoozeCount = metadata.snoozeCount
                }
                // Persisted flags are intent/provenance only. Pending requests are
                // re-verified asynchronously before the UI claims success.
                alarmScheduled = false
                reminderScheduled = false
                reconciledTimeZoneIdentifier = metadata.lastReconciledTimeZoneIdentifier
                lastSchedulingError = "Alarm status needs verification after restart."
                return
            }
        }

        if let timestamp = alarmPreferences.legacyWakeTime(forKey: Self.legacyTargetWakeTimeKey) {
            let savedTime = Date(timeIntervalSince1970: timestamp)
            if savedTime > nowProvider() {
                targetWakeTime = savedTime
                alarmScheduled = false
                lastSchedulingError = AlarmSchedulingFailure(
                    code: .missingReconstructionMetadata,
                    failedIdentifier: nil,
                    detail: "Legacy target requires Dose 1 reconstruction",
                    previousScheduleRestored: false
                ).userMessage
            }
        }
    }

    private func formatTime(_ date: Date) -> String {
        AppFormatters.detailedTime.string(from: date)
    }

    private func notificationSound(isCritical: Bool) -> UNNotificationSound? {
        guard configurationProvider().soundEnabled else { return nil }
        if isCritical && canUseCriticalAlerts {
            return .defaultCritical
        }
        return .default
    }

    private func alarmNotificationSound() -> UNNotificationSound? {
        return notificationSound(isCritical: true)
    }

    private func playAlarmSound() {
        guard UserSettingsManager.shared.soundEnabled else { return }
        usesSystemSoundFallback = true
        AudioServicesPlaySystemSound(Self.fallbackAlarmSystemSoundID)
    }

    private func stopAlarmSound() {
        audioPlayer?.stop()
        audioPlayer = nil
    }

    private func startVibrationLoop() {
        let settings = UserSettingsManager.shared
        vibrationTimer?.invalidate()
        let shouldVibrate = settings.hapticsEnabled
        let shouldPlayFallbackTone = settings.soundEnabled && usesSystemSoundFallback
        guard shouldVibrate || shouldPlayFallbackTone else { return }
        let fallbackSoundID = Self.fallbackAlarmSystemSoundID
        vibrationTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { _ in
            if shouldVibrate {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
            if shouldPlayFallbackTone {
                AudioServicesPlaySystemSound(fallbackSoundID)
            }
        }
        if let timer = vibrationTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func stopVibrationLoop() {
        vibrationTimer?.invalidate()
        vibrationTimer = nil
    }

    private var configuredSnoozeDurationMinutes: Int {
        max(1, min(30, configurationProvider().snoozeDurationMinutes))
    }

    private var configuredMaxSnoozes: Int {
        max(0, min(10, configurationProvider().maxSnoozes))
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - UNUserNotificationCenterDelegate

extension AlarmService: UNUserNotificationCenterDelegate {
    private func permitsPresentation(of identifier: String) -> Bool {
        !SessionRepository.sessionNotificationIdentifiers.contains(identifier) ||
            (configurationProvider().notificationsEnabled && repositoryProvider()?.finalWakeForDose1 == nil)
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if DaytimePromptService.owns(notification.request.identifier) {
            Task { @MainActor in
                completionHandler(DaytimePromptService.shared.permitsForegroundPresentation ? [.banner] : [])
            }
            return
        }
        // Diagnostic logging: notification delivered (shown while app in foreground)
        let notificationId = notification.request.identifier
        Task { @MainActor in
            let sessionId = SessionRepository.shared.currentSessionIdString()
            guard self.permitsPresentation(of: notificationId) else {
                completionHandler([])
                return
            }
            var options: UNNotificationPresentationOptions = [.banner, .badge]
            if SupplyReminderService.owns(notificationId) || UserSettingsManager.shared.soundEnabled {
                options.insert(.sound)
            }
            completionHandler(options)
            if notificationId == NotificationID.dose2Alarm || notificationId.hasPrefix(NotificationID.followUp) {
                self.startRinging()
            }
            await DiagnosticLogger.shared.logNotificationDelivered(
                sessionId: sessionId,
                notificationId: notificationId,
                category: notification.request.content.categoryIdentifier
            )
        }
    }
    
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if DaytimePromptService.owns(response.notification.request.identifier) {
            Task { @MainActor in
                if let raw = response.notification.request.content.userInfo["prompt_id"] as? String, let id = UUID(uuidString: raw) {
                    await DaytimePromptService.shared.handle(promptID: id, action: response.actionIdentifier)
                }
                completionHandler()
            }
            return
        }
        let request = response.notification.request
        let identifier = request.identifier
        let category = request.content.categoryIdentifier
        let action = response.actionIdentifier
        Task { @MainActor in
            await self.respondToAlarmNotification(notificationId: identifier, category: category,
                                                  actionId: action, completion: completionHandler)
        }
    }

    /// Keep the notification response alive through the scheduler's final readback.
    func respondToAlarmNotification(notificationId: String, category: String, actionId: String,
                                    completion: () -> Void) async {
        defer { completion() }
        let sessionId = SessionRepository.shared.currentSessionIdString()

        if actionId == UNNotificationDismissActionIdentifier {
            await DiagnosticLogger.shared.logNotificationDismissed(
                sessionId: sessionId,
                notificationId: notificationId,
                category: category,
                actionId: actionId
            )
        } else {
            await DiagnosticLogger.shared.logNotificationTapped(
                sessionId: sessionId,
                notificationId: notificationId,
                category: category,
                actionId: actionId
            )
        }

        guard permitsPresentation(of: notificationId) else { return }
        if actionId == NotificationAction.snooze {
            await self.handleNotificationSnoozeAction()
        } else if actionId == NotificationAction.stop {
            // Opening the app is not a medication record. Keep the alarm
            // active until the user explicitly logs Dose 2 or a skip.
            self.startRinging()
        } else if actionId == UNNotificationDefaultActionIdentifier {
            if SupplyReminderService.owns(notificationId) {
                URLRouter.shared.showingSupplyReminder = true
            }
            if notificationId == NotificationID.dose2Alarm || notificationId.hasPrefix(NotificationID.followUp) {
                self.startRinging()
            }
        }
    }
}
