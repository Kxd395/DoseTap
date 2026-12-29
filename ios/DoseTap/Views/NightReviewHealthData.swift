import Foundation
import SwiftUI

// MARK: - Health Data Card

struct AppleHealthNightSummaryData {
    let totalSleepMinutes: Double
    let ttfwMinutes: Double?
    let wakeCount: Int
    let sleepOnset: Date?
    let finalWake: Date?
    let coreSleepMinutes: Double?
    let deepSleepMinutes: Double?
    let remSleepMinutes: Double?
    let awakeMinutes: Double?
    let sleepEfficiency: Double?
    let sleepEpisodeCount: Int
    let averageHeartRate: Double?
    let minHeartRate: Double?
    let respiratoryRate: Double?
    let hrvMs: Double?
    let restingHeartRate: Double?
    let oxygenSaturationPercent: Double?
    let sleepingWristTemperatureCelsius: Double?
    let breathingDisturbances: Double?
    let sources: [String]
}

struct HealthDataSnapshotModel {
    let appleSummary: AppleHealthNightSummaryData?
    let appleStatus: String
    let whoopSummary: WHOOPNightSummary?
    let whoopStatus: String
}

@MainActor
enum HealthDataSnapshotLoader {
    static func load(
        sessionKey: String
    ) async -> HealthDataSnapshotModel {
        await load(
            sessionKey: sessionKey,
            healthKit: HealthKitService.shared,
            settings: UserSettingsManager.shared,
            whoop: WHOOPService.shared
        )
    }

    static func whoopUnavailableStatus(whoopAvailable: Bool = WHOOPService.isAvailableInBuild) -> String {
        whoopAvailable ? "Disabled in Settings" : "Unavailable in this release"
    }

    static func load(
        sessionKey: String,
        healthKit: HealthKitService,
        settings: UserSettingsManager,
        whoop: WHOOPService,
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild
    ) async -> HealthDataSnapshotModel {
        let apple = await loadAppleHealthSummary(sessionKey: sessionKey, healthKit: healthKit, settings: settings)
        let whoopSummary = await loadWhoopSummary(
            sessionKey: sessionKey,
            settings: settings,
            whoop: whoop,
            whoopAvailable: whoopAvailable
        )
        return HealthDataSnapshotModel(
            appleSummary: apple.summary,
            appleStatus: apple.status,
            whoopSummary: whoopSummary.summary,
            whoopStatus: whoopSummary.status
        )
    }

    private static func loadAppleHealthSummary(
        sessionKey: String,
        healthKit: HealthKitService,
        settings: UserSettingsManager
    ) async -> (summary: AppleHealthNightSummaryData?, status: String) {
        guard healthKit.isAvailable else {
            return (nil, "Unavailable on this device")
        }

        guard settings.healthKitEnabled else {
            return (nil, "Disabled in Settings")
        }

        await healthKit.syncAuthorizationState()
        guard healthKit.isAuthorized else {
            return (nil, "Apple Health access needs review in Settings")
        }

        guard let queryRange = queryRange(for: sessionKey) else {
            return (nil, "Invalid session date")
        }

        do {
            let segments = try await healthKit.fetchSegmentsForTimeline(from: queryRange.start, to: queryRange.end)
            let biometrics = try await healthKit.fetchNightBiometrics(
                from: queryRange.start,
                to: queryRange.end,
                matching: segments
            )
            guard !segments.isEmpty else {
                if biometrics.hasAnyMetric {
                    return (
                        AppleHealthNightSummaryData(
                            totalSleepMinutes: 0,
                            ttfwMinutes: nil,
                            wakeCount: 0,
                            sleepOnset: nil,
                            finalWake: nil,
                            coreSleepMinutes: nil,
                            deepSleepMinutes: nil,
                            remSleepMinutes: nil,
                            awakeMinutes: nil,
                            sleepEfficiency: nil,
                            sleepEpisodeCount: 0,
                            averageHeartRate: biometrics.averageHeartRate,
                            minHeartRate: biometrics.minHeartRate,
                            respiratoryRate: biometrics.respiratoryRate,
                            hrvMs: biometrics.hrvSDNNMs,
                            restingHeartRate: biometrics.restingHeartRate,
                            oxygenSaturationPercent: biometrics.oxygenSaturationPercent,
                            sleepingWristTemperatureCelsius: biometrics.sleepingWristTemperatureCelsius,
                            breathingDisturbances: biometrics.breathingDisturbances,
                            sources: []
                        ),
                        "Connected"
                    )
                }
                return (nil, "No readable Apple Health data for this night. Apple reports denied read access and an empty night the same way.")
            }

            let nightStart = AppFormatters.sessionDate.date(from: sessionKey) ?? queryRange.start
            guard let sleepSummary = HealthKitService.sleepNightSummary(
                from: segments,
                nightStart: nightStart,
                mode: .overnightSplitAware
            ) else {
                return (nil, "No Apple Health sleep stages for this night")
            }
            let sources = Array(Set(segments.map(\.source))).sorted()

            return (
                AppleHealthNightSummaryData(
                    totalSleepMinutes: sleepSummary.totalSleepMinutes,
                    ttfwMinutes: sleepSummary.ttfwMinutes,
                    wakeCount: sleepSummary.wakeCount,
                    sleepOnset: sleepSummary.sleepOnset,
                    finalWake: sleepSummary.finalWake,
                    coreSleepMinutes: sleepSummary.coreSleepMinutes,
                    deepSleepMinutes: sleepSummary.deepSleepMinutes,
                    remSleepMinutes: sleepSummary.remSleepMinutes,
                    awakeMinutes: sleepSummary.awakeMinutes,
                    sleepEfficiency: sleepSummary.sleepEfficiency,
                    sleepEpisodeCount: sleepSummary.sleepEpisodeCount,
                    averageHeartRate: biometrics.averageHeartRate,
                    minHeartRate: biometrics.minHeartRate,
                    respiratoryRate: biometrics.respiratoryRate,
                    hrvMs: biometrics.hrvSDNNMs,
                    restingHeartRate: biometrics.restingHeartRate,
                    oxygenSaturationPercent: biometrics.oxygenSaturationPercent,
                    sleepingWristTemperatureCelsius: biometrics.sleepingWristTemperatureCelsius,
                    breathingDisturbances: biometrics.breathingDisturbances,
                    sources: sources
                ),
                "Connected"
            )
        } catch {
            return (nil, "Apple Health error: \(error.localizedDescription)")
        }
    }

    private static func loadWhoopSummary(
        sessionKey: String,
        settings: UserSettingsManager,
        whoop: WHOOPService,
        whoopAvailable: Bool
    ) async -> (summary: WHOOPNightSummary?, status: String) {
        guard whoopAvailable else {
            return (nil, whoopUnavailableStatus(whoopAvailable: false))
        }
        guard WHOOPService.isEnabled, settings.whoopEnabled else {
            return (nil, whoopUnavailableStatus(whoopAvailable: true))
        }

        guard whoop.isConnected else {
            return (nil, "Not connected")
        }

        guard let queryRange = queryRange(for: sessionKey) else {
            return (nil, "Invalid session date")
        }

        do {
            let sleeps = try await whoop.fetchSleepData(from: queryRange.start, to: queryRange.end)
            let summaries = try await whoop.fetchNightSummaries(from: queryRange.start, to: queryRange.end)
            let pendingSleepCount = sleeps.filter { sleep in
                if let state = sleep.scoreState?.uppercased() {
                    return state != "SCORED"
                }
                return false
            }.count
            var summariesByKey: [String: WHOOPNightSummary] = [:]
            for summary in summaries {
                let mappedKey = SessionRepository.shared.sessionDateString(for: summary.date)
                if summariesByKey[mappedKey] == nil {
                    summariesByKey[mappedKey] = summary
                }
            }

            if let matched = summariesByKey[sessionKey] {
                return (matched, "Connected")
            }

            if !sleeps.isEmpty, summariesByKey.isEmpty {
                if pendingSleepCount > 0 {
                    return (nil, "WHOOP sleep was found but not scored yet")
                }
                return (nil, "WHOOP returned sleep records, but none had usable stage data")
            }

            if !summariesByKey.isEmpty {
                let matchedKeys = summariesByKey.keys.sorted().joined(separator: ", ")
                return (nil, "WHOOP sleep matched other session dates: \(matchedKeys)")
            }

            return (nil, "No WHOOP sleep data for this night")
        } catch {
            return (nil, "WHOOP error: \(error.localizedDescription)")
        }
    }

    private static func queryRange(for sessionKey: String) -> (start: Date, end: Date)? {
        guard let nightDate = AppFormatters.sessionDate.date(from: sessionKey),
              let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: nightDate) else {
            return nil
        }

        return (
            start: eveningAnchorDate(for: nightDate, hour: 18),
            end: eveningAnchorDate(for: nextDay, hour: 15)
        )
    }
}

struct HealthDataCard: View {
    let sessionKey: String

    static func showsWhoopSection(
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild,
        hasWhoopSummary: Bool = false
    ) -> Bool {
        whoopAvailable || hasWhoopSummary
    }

    static func footerText(
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild,
        hasWhoopSummary: Bool = false
    ) -> String {
        showsWhoopSection(whoopAvailable: whoopAvailable, hasWhoopSummary: hasWhoopSummary)
            ? "Apple Health sleep stages and biometrics are matched beside WHOOP sleep and recovery for this session date."
            : "Apple Health sleep stages and biometrics for this session date."
    }

    @State private var snapshot = HealthDataSnapshotModel(
        appleSummary: nil,
        appleStatus: "Loading Apple Health...",
        whoopSummary: nil,
        whoopStatus: WHOOPService.isAvailableInBuild
            ? "Loading WHOOP..."
            : HealthDataSnapshotLoader.whoopUnavailableStatus(whoopAvailable: false)
    )
    @State private var isLoading = false

    var body: some View {
        HealthDataCardContent(snapshot: snapshot, isLoading: isLoading)
            .task(id: sessionKey) {
                await loadHealthData()
            }
    }

    private func loadHealthData() async {
        isLoading = true
        defer { isLoading = false }
        snapshot = await HealthDataSnapshotLoader.load(sessionKey: sessionKey)
    }
}

struct HealthDataSnapshotCard: View {
    let snapshot: HealthDataSnapshotModel

    var body: some View {
        HealthDataCardContent(snapshot: snapshot, isLoading: false)
    }
}

private struct HealthDataCardContent: View {
    let snapshot: HealthDataSnapshotModel
    let isLoading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("📊 Health Integrations")
                .font(.headline)

            let hasWhoopSummary = snapshot.whoopSummary?.hasValidSleepData == true
            VStack(spacing: 12) {
                appleHealthSection
                if HealthDataCard.showsWhoopSection(hasWhoopSummary: hasWhoopSummary) {
                    Divider()
                    whoopSection
                }
            }

            Text(HealthDataCard.footerText(hasWhoopSummary: hasWhoopSummary))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(radius: 2)
    }

    @ViewBuilder
    private var appleHealthSection: some View {
        if let summary = snapshot.appleSummary {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "heart.fill")
                        .foregroundColor(.red)
                    Text("Apple Health")
                        .font(.subheadline)
                        .fontWeight(.medium)
                }

                HStack(spacing: 16) {
                    if summary.totalSleepMinutes > 0 {
                        healthMetric(value: formatSleepMinutes(summary.totalSleepMinutes), label: summary.sleepEpisodeCount > 1 ? "Split Sleep" : "Sleep")
                    }
                    if let efficiency = summary.sleepEfficiency {
                        healthMetric(value: String(format: "%.0f%%", efficiency), label: "Efficiency")
                    }
                    if let ttfw = summary.ttfwMinutes {
                        healthMetric(value: "\(Int(ttfw.rounded())) min", label: "TTFW")
                    }
                    if summary.wakeCount > 0 || summary.totalSleepMinutes > 0 {
                        healthMetric(value: "\(summary.wakeCount)", label: "Wakes")
                    }
                }

                if summary.deepSleepMinutes != nil || summary.remSleepMinutes != nil || summary.coreSleepMinutes != nil {
                    HStack(spacing: 16) {
                        if let core = summary.coreSleepMinutes {
                            healthMetric(value: formatSleepMinutes(core), label: "Core")
                        }
                        if let deep = summary.deepSleepMinutes {
                            healthMetric(value: formatSleepMinutes(deep), label: "Deep")
                        }
                        if let rem = summary.remSleepMinutes {
                            healthMetric(value: formatSleepMinutes(rem), label: "REM")
                        }
                        if let awake = summary.awakeMinutes, awake > 0 {
                            healthMetric(value: "\(Int(awake.rounded()))m", label: "Awake")
                        }
                    }
                }

                HStack(spacing: 16) {
                    if let onset = summary.sleepOnset {
                        healthMetric(value: AppFormatters.shortTime.string(from: onset), label: "Asleep")
                    }
                    if let finalWake = summary.finalWake {
                        healthMetric(value: AppFormatters.shortTime.string(from: finalWake), label: "Wake")
                    }
                    if let heartRate = summary.averageHeartRate {
                        healthMetric(value: String(format: "%.0f", heartRate), label: "Avg HR")
                    }
                    if let restingHeartRate = summary.restingHeartRate {
                        healthMetric(value: String(format: "%.0f", restingHeartRate), label: "RHR")
                    }
                    if let hrv = summary.hrvMs {
                        healthMetric(value: String(format: "%.0f ms", hrv), label: "HRV (SDNN)")
                    }
                }

                if summary.respiratoryRate != nil || summary.oxygenSaturationPercent != nil || summary.sleepingWristTemperatureCelsius != nil || summary.breathingDisturbances != nil {
                    HStack(spacing: 16) {
                        if let rr = summary.respiratoryRate {
                            healthMetric(value: String(format: "%.1f", rr), label: "RR brpm")
                        }
                        if let spo2 = summary.oxygenSaturationPercent {
                            healthMetric(value: String(format: "%.0f%%", spo2), label: "SpO2")
                        }
                        if let temp = summary.sleepingWristTemperatureCelsius {
                            healthMetric(value: HealthKitService.formatWristTemperature(celsius: temp), label: "Wrist Temp")
                        }
                        if let breathing = summary.breathingDisturbances {
                            healthMetric(value: String(format: "%.1f", breathing), label: "Breathing")
                        }
                    }
                }

                if !summary.sources.isEmpty {
                    Text("Sources: \(summary.sources.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        } else if isLoading {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Loading Apple Health data...")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } else {
            HealthIntegrationRow(
                source: "Apple Health",
                icon: "heart.fill",
                iconColor: .red,
                data: [("Status", snapshot.appleStatus)]
            )
        }
    }

    @ViewBuilder
    private var whoopSection: some View {
        if let summary = snapshot.whoopSummary, summary.hasValidSleepData {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundColor(.green)
                    Text("WHOOP")
                        .font(.subheadline)
                        .fontWeight(.medium)
                }

                HStack(spacing: 16) {
                    healthMetric(value: summary.formattedTotalSleep, label: "Sleep")
                    if let recovery = summary.recoveryScore {
                        healthMetric(value: String(format: "%.0f%%", recovery), label: "Recovery")
                    }
                    if let hrv = summary.hrvMs {
                        healthMetric(value: String(format: "%.0f ms", hrv), label: "HRV (RMSSD)")
                    }
                    if let efficiency = summary.sleepEfficiency {
                        healthMetric(value: String(format: "%.0f%%", efficiency), label: "Efficiency")
                    }
                }

                HStack(spacing: 16) {
                    if let rr = summary.respiratoryRate {
                        healthMetric(value: String(format: "%.1f", rr), label: "RR brpm")
                    }
                    if let restingHeartRate = summary.restingHeartRate {
                        healthMetric(value: String(format: "%.0f", restingHeartRate), label: "RHR")
                    }
                    if summary.disturbanceCount > 0 {
                        healthMetric(value: "\(summary.disturbanceCount)", label: "Disturbances")
                    }
                    healthMetric(value: "\(summary.deepMinutes)m", label: "Deep")
                    healthMetric(value: "\(summary.remMinutes)m", label: "REM")
                }

                if let lastSync = WHOOPService.shared.lastSyncTime {
                    Text("Last sync \(lastSync.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        } else if isLoading {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Loading WHOOP data...")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } else {
            HealthIntegrationRow(
                source: "WHOOP",
                icon: "waveform.path.ecg",
                iconColor: WHOOPService.shared.isConnected ? .green : .gray,
                data: [("Status", snapshot.whoopStatus)]
            )
        }
    }

    private func healthMetric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private func formatSleepMinutes(_ totalMinutes: Double) -> String {
        let rounded = Int(totalMinutes.rounded())
        let hours = rounded / 60
        let minutes = rounded % 60
        return "\(hours)h \(minutes)m"
    }
}

struct HealthIntegrationRow: View {
    let source: String
    let icon: String
    let iconColor: Color
    let data: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .foregroundColor(iconColor)
                Text(source)
                    .font(.subheadline)
                    .fontWeight(.medium)
            }

            HStack(spacing: 16) {
                ForEach(data, id: \.0) { item in
                    VStack(spacing: 2) {
                        Text(item.1)
                            .font(.headline)
                        Text(item.0)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }
}
