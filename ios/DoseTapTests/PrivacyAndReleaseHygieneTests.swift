import Foundation
import XCTest
import DoseCore
@testable import DoseTap

@MainActor
final class PrivacyAndReleaseHygieneTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_798_500_000)

    func testSetupAppliesDeclinedNotificationChoiceBeforePublishingCompletion() throws {
        let domain = "setup-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let wizard = SetupWizardService()
        wizard.userConfig.notifications.notificationsAuthorized = false
        wizard.userConfig.notifications.acknowledgedNotificationRisk = true
        var notifications = true
        wizard.finishSetup(defaults: defaults) {
            XCTAssertFalse(wizard.userConfig.setupCompleted)
            XCTAssertFalse(defaults.bool(forKey: SetupWizardService.setupCompletedKey))
            notifications = wizard.userConfig.notifications.notificationsAuthorized
        }
        XCTAssertFalse(notifications)
        XCTAssertTrue(defaults.bool(forKey: SetupWizardService.setupCompletedKey))
        XCTAssertTrue(wizard.userConfig.setupCompleted)
        wizard.finishSetup(defaults: defaults) { XCTFail("Repeated completion reapplied settings") }
    }

    func testSetupUsesWallClockMinutesAtOvernightDurationBoundaries() throws {
        let calendar = Calendar(identifier: .gregorian)
        let wizard = SetupWizardService()
        wizard.userConfig.sleepSchedule.usualBedtime = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 23, minute: 55)))
        for (hour, minute, valid, warning) in [(3, 54, false, false), (3, 55, true, false),
                                                (11, 55, true, false), (11, 56, true, true)] {
            wizard.userConfig.sleepSchedule.usualWakeTime = try XCTUnwrap(
                calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: hour, minute: minute)))
            XCTAssertEqual(wizard.canProceed, valid)
            XCTAssertEqual(!wizard.validationWarnings.isEmpty, warning)
        }
    }

    func testSetupMigrationPreservesExplicitIncompleteState() throws {
        let domain = "recovery-notice-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        DiaryRecoveryNotice.migrateSetupIfNeeded(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: SetupWizardService.setupCompletedKey))
        defaults.set(false, forKey: "notifications_enabled")
        defaults.set(false, forKey: SetupWizardService.setupCompletedKey)
        DiaryRecoveryNotice.migrateSetupIfNeeded(defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: SetupWizardService.setupCompletedKey))
        defaults.removeObject(forKey: SetupWizardService.setupCompletedKey)
        DiaryRecoveryNotice.migrateSetupIfNeeded(defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: SetupWizardService.setupCompletedKey))
    }

    func testMigrationResumesAfterProtectedWriteAndLeavesUnreadableRecordsUntouched() throws {
        let suite = "diary-interruption-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = URL.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let key = "alarmService_no_alarm_session_v1"
        let store = DiaryPreferences(defaults: defaults, directory: directory)
        defaults.set("previous", forKey: key)
        defaults.set(["day1"], forKey: "dismissedIncompleteSessions")
        XCTAssertEqual(store.string(forKey: key), "previous")
        XCTAssertEqual(store.dismissedSessions, ["day1"])
        XCTAssertNil(defaults.object(forKey: "dismissedIncompleteSessions"))
        store.saveDismissedSessions(["day2"])
        XCTAssertEqual(store.dismissedSessions, ["day2"])
        XCTAssertTrue(store.set("active", forKey: key))
        defaults.set("obsolete", forKey: key)
        store.protectLegacyData()
        XCTAssertEqual(store.string(forKey: key), "active")
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(try directory.appendingPathComponent(key)
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let blocked = "alarmService_adoptedDose1Event"
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(blocked),
                                                withIntermediateDirectories: false)
        defaults.set("preserve", forKey: blocked)
        XCTAssertThrowsError(try store.readData(forKey: blocked))
        store.protectLegacyData()
        XCTAssertEqual(defaults.string(forKey: blocked), "preserve")
    }

    func testRestoredSettingsWithoutDiaryRequireAnExplicitRecoveryDecision() throws {
        let domain = "recovery-notice-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        for (setup, existed, opened) in [(false, false, true), (true, true, true), (true, false, false)] {
            DiaryRecoveryNotice.recordOpening(defaults: defaults, completedSetup: setup, existed: existed, opened: opened)
            XCTAssertFalse(defaults.bool(forKey: DiaryRecoveryNotice.key))
        }
        DiaryRecoveryNotice.recordOpening(defaults: defaults, completedSetup: true, existed: false, opened: true)
        XCTAssertTrue(defaults.bool(forKey: DiaryRecoveryNotice.key))
        DiaryRecoveryNotice.recordOpening(defaults: defaults, completedSetup: true, existed: true, opened: true)
        XCTAssertTrue(defaults.bool(forKey: DiaryRecoveryNotice.key))
        defaults.set(false, forKey: DiaryRecoveryNotice.key)
        DiaryRecoveryNotice.recordOpening(defaults: defaults, completedSetup: true, existed: true, opened: true)
        XCTAssertFalse(defaults.bool(forKey: DiaryRecoveryNotice.key))
    }

    func testPrivatePreferenceMigrationRequiresVerifiedExcludedCopyAndClearsOnReset() throws {
        let suite = "diary-preference-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let key = "user_medications_json"
        let store = DiaryPreferences(defaults: defaults, directory: directory)
        XCTAssertEqual(UserSettingsManager.medicationIDs(in: store), [])
        defaults.set("invalid", forKey: key)
        XCTAssertEqual(UserSettingsManager.medicationIDs(in: .store(defaults)), [])
        defaults.set(#"["example"]"#, forKey: key)
        let previous = Data("fictional".utf8)
        defaults.set(previous, forKey: "saved_pain_patterns_v1")
        defaults.set(true, forKey: "keep_nonclinical_preference")
        XCTAssertEqual(UserSettingsManager.medicationIDs(in: store), ["example"])
        XCTAssertEqual(store.data(forKey: "saved_pain_patterns_v1"), previous)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertNil(defaults.object(forKey: "saved_pain_patterns_v1"))
        let file = directory.appendingPathComponent(key)
        for name in ["example", "second"] {
            XCTAssertTrue(try store.set(JSONEncoder().encode([name]), forKey: key))
            XCTAssertEqual(UserSettingsManager.medicationIDs(in: store), [name])
            for item in [directory, file] {
                let flags = try item.resourceValues(forKeys: [.isExcludedFromBackupKey])
                XCTAssertEqual(flags.isExcludedFromBackup, true)
            }
        }
        XCTAssertFalse(store.set(previous, forKey: "../other"))
        try store.clearPrivateFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(UserSettingsManager.medicationIDs(in: store), [])
        XCTAssertTrue(defaults.bool(forKey: "keep_nonclinical_preference"))
        try store.clearPrivateFiles()
    }

    func testFailedPrivateMigrationPreservesOriginalPreferenceAndDeveloperRepresentation() throws {
        let suite = "diary-preference-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try Data().write(to: file)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: file)
        }
        let legacy = DiaryPreferences(defaults: defaults, directory: nil)
        let key = "user_medications_json"
        let json = #"["sample"]"#
        XCTAssertTrue(legacy.set(Data(json.utf8), forKey: key))
        XCTAssertEqual(defaults.string(forKey: key), json)
        let unavailable = DiaryPreferences(defaults: defaults, directory: file)
        XCTAssertEqual(UserSettingsManager.medicationIDs(in: unavailable), ["sample"])
        XCTAssertEqual(defaults.string(forKey: key), json)
        XCTAssertFalse(unavailable.set(Data("[]".utf8), forKey: key))
        XCTAssertEqual(defaults.string(forKey: key), json)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try unavailable.readData(forKey: key), Data(json.utf8))
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(try file.appendingPathComponent(key).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    private func makeModel() -> DashboardAnalyticsModel {
        let queries = DashboardProviderQueries(
            healthEnabled: { false },
            whoopEnabled: { false },
            whoopConnected: { false },
            prepareHealth: { .unavailable },
            healthHistory: { _ in [] },
            whoopHistory: { _, _ in
                .init(summaries: [], sleepRecordCount: 0, recoveryRecordCount: 0, recoveryStatus: .completed)
            }
        )
        return DashboardAnalyticsModel(
            now: { self.fixedNow },
            sessionRepo: SessionRepository(storage: .inMemory(), clock: { self.fixedNow }, timeZoneProvider: { .gmt }),
            timeZone: { .gmt },
            providerAccess: DashboardProviderAccess(),
            providerQueries: queries
        )
    }

    func testTimelineAndSpokenStatusDescribeRecordsWithoutInstructingAdministration() {
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        for status in [DoseStatus.noDose1, .beforeWindow, .active, .nearClose, .closed, .dose1TimeUnknown] {
            for preDose in [false, true] {
                let copy = LiveNextActionCard.copy(status: status, isFinalizing: false,
                    isPreDoseLogging: preDose, wakeLoggedAt: nil, eventCount: 1,
                    awaitingRolloverMessage: nil, measurableDose1Time: status == .noDose1 ? nil : first)
                let spoken = CompactStatusCard.accessibilityLabel(for: status, isSkipped: false, hasDose2: false)
                let hint = CompactStatusCard.accessibilityHint(for: status)
                for text in [copy.headline, copy.detail, spoken, hint] {
                    XCTAssertFalse(text.localizedCaseInsensitiveContains("take dose"), text)
                    XCTAssertFalse(text.localizedCaseInsensitiveContains("take your"), text)
                    XCTAssertFalse(text.localizedCaseInsensitiveContains("double tap"), text)
                    XCTAssertFalse(text.localizedCaseInsensitiveContains("sleep window"), text)
                }
            }
        }
        XCTAssertFalse(Card2BodySubstances.plannedAmountHelp.localizedCaseInsensitiveContains("prefill"))
        XCTAssertTrue(Card2BodySubstances.plannedAmountHelp.contains("Morning Check-In"))
    }

    func testReleaseModeOmitsUnsupportedWHOOPPromptsWhilePreservingDebugScope() {
        XCTAssertFalse(LiveSleepTimelineView.sourcePrompt(whoopAvailable: false).contains("WHOOP"))
        XCTAssertTrue(LiveSleepTimelineView.sourcePrompt(whoopAvailable: false).contains("Apple Health"))
        XCTAssertTrue(LiveSleepTimelineView.sourcePrompt(whoopAvailable: true).contains("WHOOP"))
        let model = makeModel()

        let releaseStates = model.buildIntegrationStates(healthMatches: 0, whoopMatches: 0, whoopAvailable: false)
        XCTAssertEqual(releaseStates.map(\.id), ["healthkit", "cloud"])
        XCTAssertFalse(releaseStates.contains { $0.detail.localizedCaseInsensitiveContains("WHOOP") })

        let debugStates = model.buildIntegrationStates(healthMatches: 0, whoopMatches: 0, whoopAvailable: true)
        XCTAssertEqual(debugStates.map(\.id), ["healthkit", "whoop", "cloud"])

        XCTAssertFalse(DashboardWHOOPReadyCard.showsDisconnectedPrompt(hasWhoopNights: false, whoopAvailable: false))
        XCTAssertTrue(DashboardWHOOPReadyCard.showsDisconnectedPrompt(hasWhoopNights: false, whoopAvailable: true))
        XCTAssertFalse(DashboardWHOOPReadyCard.showsDisconnectedPrompt(hasWhoopNights: true, whoopAvailable: true))

        let releaseUnavailable = DashboardTabView.whoopUnavailableDetail(isConnected: false, whoopAvailable: false)
        XCTAssertFalse(releaseUnavailable.localizedCaseInsensitiveContains("Settings"))
        XCTAssertFalse(releaseUnavailable.localizedCaseInsensitiveContains("connect WHOOP"))
        XCTAssertTrue(DashboardTabView.whoopUnavailableDetail(isConnected: false, whoopAvailable: true).hasPrefix("WHOOP is not connected"))

        let releaseMeasures = DashboardAdditionalMeasure.availableCases(whoopAvailable: false, hasWhoopData: false)
        XCTAssertFalse(releaseMeasures.contains(.whoop))
        XCTAssertTrue(DashboardAdditionalMeasure.availableCases(whoopAvailable: true, hasWhoopData: false).contains(.whoop))
        XCTAssertTrue(DashboardAdditionalMeasure.availableCases(whoopAvailable: false, hasWhoopData: true).contains(.whoop))

        let releaseTrends = DashboardTrendChartsCard.availableTrendModes(whoopAvailable: false, hasWhoopData: false)
        XCTAssertEqual(releaseTrends, [.intervalVsSleep, .weekday])
        XCTAssertEqual(
            DashboardTrendChartsCard.availableTrendModes(whoopAvailable: true, hasWhoopData: false),
            [.intervalVsSleep, .recoveryTrend, .weekday]
        )
        let releaseRecoveryEmpty = DashboardTrendChartsCard.emptyRecoveryTrendMessage(whoopAvailable: false)
        XCTAssertFalse(releaseRecoveryEmpty.localizedCaseInsensitiveContains("Settings"))

        let releaseCoverage = model.physicianCoverageDescription(whoopAvailable: false)
        XCTAssertFalse(releaseCoverage.localizedCaseInsensitiveContains("WHOOP"))
        XCTAssertTrue(releaseCoverage.contains("Apple Health"))
        XCTAssertTrue(model.physicianCoverageDescription(whoopAvailable: true).contains("WHOOP"))

        let releaseCatalog = model.metricsCatalog(whoopAvailable: false)
        XCTAssertFalse(releaseCatalog.contains { $0.id == "whoop" })
        XCTAssertTrue(model.metricsCatalog(whoopAvailable: true).contains { $0.id == "whoop" })

        XCTAssertFalse(DashboardPalette(isNight: false).legend(whoopAvailable: false).contains("WHOOP"))
        XCTAssertTrue(DashboardPalette(isNight: false).legend(whoopAvailable: true).contains("WHOOP"))

        XCTAssertFalse(HealthDataCard.showsWhoopSection(whoopAvailable: false, hasWhoopSummary: false))
        XCTAssertTrue(HealthDataCard.showsWhoopSection(whoopAvailable: true, hasWhoopSummary: false))
        XCTAssertFalse(HealthDataCard.footerText(whoopAvailable: false, hasWhoopSummary: false).contains("WHOOP"))
        XCTAssertTrue(HealthDataCard.footerText(whoopAvailable: true, hasWhoopSummary: false).contains("WHOOP"))
        XCTAssertEqual(HealthDataSnapshotLoader.whoopUnavailableStatus(whoopAvailable: false), "Unavailable in this release")
        XCTAssertEqual(HealthDataSnapshotLoader.whoopUnavailableStatus(whoopAvailable: true), "Disabled in Settings")

        #if !DOSETAP_IPHONE_ONLY
        XCTAssertFalse(DashboardTransferView.transferDisclosureText(whoopAvailable: false).contains("WHOOP"))
        XCTAssertTrue(DashboardTransferView.transferDisclosureText(whoopAvailable: true).contains("WHOOP"))
        #endif
    }

    func testUsageDiagnosticsExcludeExistingFileAndEachReplacementFromBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("analytics_events.json")
        try Data("[]".utf8).write(to: file)
        let provider = LocalFileAnalyticsProvider(directory: dir)
        for count in 0...2 {
            if count > 0 { provider.send(events: [.init(name: .appForegrounded)]) }
            let values = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
            XCTAssertEqual(values.isExcludedFromBackup, true)
            let data = try XCTUnwrap(provider.exportEvents())
            XCTAssertEqual((try JSONSerialization.jsonObject(with: data) as? [Any])?.count, count)
        }
    }

    func testInAppPrivacySummaryCoversAllHealthTypesPairedTransfersAndDiagnostics() {
        let releaseSections = AppPrivacySummaryCopy.sections(whoopAvailable: false)
        let releaseText = (AppPrivacySummaryCopy.privacyHighlights + releaseSections.flatMap { [$0.title] + $0.items })
            .joined(separator: "\n")

        XCTAssertFalse(releaseText.localizedCaseInsensitiveContains("WHOOP"))
        XCTAssertFalse(releaseText.contains("\u{2014}"))
        XCTAssertFalse(releaseText.contains("\u{2013}"))

        for expected in [
            "sleep analysis",
            "heart rate",
            "respiratory rate",
            "heart rate variability",
            "resting heart rate",
            "blood oxygen",
            "sleeping wrist temperature",
            "breathing disturbances",
            "never writes to Apple Health",
            "HealthKit background delivery",
            "off by default",
            "analytics_events.json",
            "Documents/diagnostics/sessions/",
            "14 days",
            "Clear All Data",
            "support@dosetap.app",
        ] {
            XCTAssertTrue(
                releaseText.localizedCaseInsensitiveContains(expected),
                "Release in-app privacy summary is missing: \(expected)"
            )
        }

        #if DOSETAP_IPHONE_ONLY
        XCTAssertFalse(releaseText.contains("Nearby iPad"))
        XCTAssertFalse(releaseText.contains("DoseTapWatch"))
        XCTAssertTrue(releaseText.contains("exclude the diary"))
        XCTAssertTrue(releaseText.contains("passphrase"))
        #else
        for expected in [
            "DoseTapWatch",
            "WatchConnectivity",
            "Apple Watch app",
            "Nearby iPad Dashboard",
            "six-digit code",
            "30-day Apple Health sleep evidence",
        ] {
            XCTAssertTrue(releaseText.localizedCaseInsensitiveContains(expected), expected)
        }
        #endif

        let debugSections = AppPrivacySummaryCopy.sections(whoopAvailable: true)
        let debugText = debugSections.flatMap { [$0.title] + $0.items }.joined(separator: "\n")
        XCTAssertTrue(debugText.contains("WHOOP"))
    }

    func testAnalyticsAndDiagnosticsConsentCopyCoversCouplingWithdrawalAndResetRetention() {
        let setupConsent = PrivacyStepView.diagnosticsConsentDescription
        for expected in [
            "off by default",
            "On-Device Usage Diagnostics",
            "Diagnostic Logging",
            "Tier 1",
            "Tier 2",
            "timestamps",
            "no automatic upload",
            "Settings > Privacy & Diagnostics",
        ] {
            XCTAssertTrue(
                setupConsent.localizedCaseInsensitiveContains(expected),
                "Setup consent copy is missing: \(expected)"
            )
        }
        XCTAssertFalse(setupConsent.contains("\u{2014}"))
        XCTAssertFalse(setupConsent.contains("\u{2013}"))

        let releaseNotice = PrivacyStepView.storageNotice(cloudSyncAvailable: false, whoopAvailable: false)
        XCTAssertFalse(releaseNotice.localizedCaseInsensitiveContains("WHOOP"))
        XCTAssertTrue(releaseNotice.contains("Apple Health"))
        #if DOSETAP_IPHONE_ONLY
        XCTAssertFalse(releaseNotice.contains("Apple Watch"))
        XCTAssertFalse(releaseNotice.contains("Nearby iPad"))
        XCTAssertTrue(releaseNotice.contains("encrypted backup"))
        #else
        XCTAssertTrue(releaseNotice.contains("Apple Watch"))
        XCTAssertTrue(releaseNotice.contains("Nearby iPad"))
        #endif
        XCTAssertTrue(releaseNotice.contains("exports"))
        XCTAssertFalse(releaseNotice.localizedCaseInsensitiveContains("stays on your device"))
        XCTAssertEqual(AppPrivacySummaryCopy.publicPolicyURL?.absoluteString, "https://dosetap.app/privacy/")

        let debugNotice = PrivacyStepView.storageNotice(cloudSyncAvailable: false, whoopAvailable: true)
        XCTAssertTrue(debugNotice.contains("WHOOP"))

        let settingsFooter = SettingsPrivacyCopy.privacyAndDiagnosticsFooter()
        #if DOSETAP_IPHONE_ONLY
        XCTAssertFalse(settingsFooter.contains("Apple Watch"))
        XCTAssertFalse(settingsFooter.contains("Nearby iPad"))
        #else
        XCTAssertTrue(settingsFooter.contains("Apple Watch"))
        XCTAssertTrue(settingsFooter.contains("Nearby iPad"))
        #endif
        for expected in [
            "analytics_events.json",
            "Diagnostic Logging",
            "Clear All Data",
        ] {
            XCTAssertTrue(
                settingsFooter.localizedCaseInsensitiveContains(expected),
                "Settings Privacy & Diagnostics footer is missing: \(expected)"
            )
        }

        let releaseReset = SettingsPrivacyCopy.clearAllDataMessage(whoopAvailable: false)
        XCTAssertFalse(releaseReset.localizedCaseInsensitiveContains("WHOOP"))
        XCTAssertTrue(releaseReset.contains("local usage diagnostic files"))
        XCTAssertTrue(releaseReset.contains("Apple Health records"))

        let debugReset = SettingsPrivacyCopy.clearAllDataMessage(whoopAvailable: true)
        XCTAssertTrue(debugReset.contains("WHOOP"))

        XCTAssertFalse(DiagnosticLoggingSettingsView.showsTier3Control(debugBuild: false))
        XCTAssertTrue(DiagnosticLoggingSettingsView.showsTier3Control(debugBuild: true))

        let bullets = DiagnosticLoggingSettingsView.localStorageBullets.joined(separator: "\n")
        XCTAssertTrue(bullets.contains("Documents/diagnostics/sessions/"))
        XCTAssertTrue(bullets.contains("14 days"))
        XCTAssertTrue(bullets.contains("session IDs"))
        XCTAssertTrue(bullets.contains("Clear All Data"))
        XCTAssertFalse(bullets.localizedCaseInsensitiveContains("No personal identifiers included"))
    }
}
