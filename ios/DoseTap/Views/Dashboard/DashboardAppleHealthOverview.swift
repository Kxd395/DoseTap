import SwiftUI
import Charts
import DoseCore

// MARK: - Hero KPI Summary Grid (Overview Top)

struct DashboardHeroKPIGrid: View {
    @Environment(\.dashboardPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var model: DashboardAnalyticsModel
    @ObservedObject var core: DoseTapCore

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    private var activeAvgSleep: Double? {
        model.sleepSource == .appleHealth ? model.averageAppleHealthSleepMinutes : model.averageWhoopSleepMinutes
    }

    private var activeSleepCount: Int {
        model.sleepSource == .appleHealth ? model.appleHealthNights.count : model.whoopNights.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: tonightIcon)
                    .foregroundStyle(palette.timing)
                Text(tonightStatus)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Text(model.selectedRange.label)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("dashboard-tonight-banner")

            LazyVGrid(columns: columns, spacing: 12) {
                kpiTile(
                    id: "dashboard-hero-sleep",
                    icon: "moon.zzz.fill",
                    title: "Avg Sleep",
                    value: formatDuration(activeAvgSleep),
                    subtitle: sleepSubtitle,
                    accent: palette.sleep
                )

                kpiTile(
                    id: "dashboard-hero-ontime",
                    icon: "checkmark.circle.fill",
                    title: "On-Time Dose 2",
                    value: model.onTimePercentage.map { String(format: "%.0f%%", $0) } ?? "—",
                    subtitle: dosingSubtitle,
                    accent: palette.timing
                )

                kpiTile(
                    id: "dashboard-hero-efficiency",
                    icon: "sparkles",
                    title: model.averageAppleHealthSleepEfficiency != nil ? "Sleep Efficiency" : "Time to First Wake",
                    value: efficiencyOrTTFWValue,
                    subtitle: efficiencyOrTTFWSubtitle,
                    accent: palette.coverage
                )

                kpiTile(
                    id: "dashboard-hero-biometric",
                    icon: "waveform.path.ecg",
                    title: fourthCardTitle,
                    value: fourthCardValue,
                    subtitle: fourthCardSubtitle,
                    accent: fourthCardAccent
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dashboard-hero-grid")
    }

    private var sleepSubtitle: String {
        guard activeSleepCount > 0 else {
            return "No \(model.sleepSource.rawValue) nights"
        }
        let splitSuffix = (model.sleepSource == .appleHealth && model.appleHealthSplitSleepNightCount > 0)
            ? " · \(model.appleHealthSplitSleepNightCount) split"
            : ""
        return "\(model.sleepSource.rawValue) · \(activeSleepCount)n\(splitSuffix)"
    }

    private var dosingSubtitle: String {
        if let avgInterval = model.averageIntervalMinutes, model.recordedPairCount > 0 {
            return "\(model.recordedPairCount) pairs · Avg \(formatDuration(avgInterval))"
        }
        return "\(model.populatedNights.count) recorded nights"
    }

    private var efficiencyOrTTFWValue: String {
        if let eff = model.averageAppleHealthSleepEfficiency {
            return String(format: "%.0f%%", eff)
        }
        if let ttfw = model.averageTTFW {
            return formatDuration(ttfw)
        }
        return "—"
    }

    private var efficiencyOrTTFWSubtitle: String {
        if model.averageAppleHealthSleepEfficiency != nil {
            if let ttfw = model.averageTTFW {
                return "TTFW \(formatDuration(ttfw))"
            }
            if let wakes = model.averageWakeCount {
                return String(format: "Avg %.1f wakes", wakes)
            }
            return "Apple Health"
        }
        if let wakes = model.averageWakeCount {
            return String(format: "Avg %.1f wakes", wakes)
        }
        return "No wake data"
    }

    private var fourthCardTitle: String {
        if model.sleepSource == .whoop, model.averageWhoopRecovery != nil {
            return "WHOOP Recovery"
        }
        return "HRV (SDNN)"
    }

    private var fourthCardValue: String {
        if model.sleepSource == .whoop, let recovery = model.averageWhoopRecovery {
            return String(format: "%.0f%%", recovery)
        }
        if let hrv = model.averageAppleHealthHRVSDNN {
            return String(format: "%.0f ms", hrv)
        }
        return "—"
    }

    private var fourthCardSubtitle: String {
        if model.sleepSource == .whoop, let whoopHRV = model.averageWhoopHRV {
            return String(format: "HRV %.0f ms RMSSD", whoopHRV)
        }
        if let rhr = model.averageAppleHealthRestingHR {
            return String(format: "RHR %.0f bpm", rhr)
        }
        if let hr = model.averageAppleHealthAverageHR {
            return String(format: "Sleep HR %.0f bpm", hr)
        }
        return "Apple Health"
    }

    private var fourthCardAccent: Color {
        if model.sleepSource == .whoop, let recovery = model.averageWhoopRecovery {
            return palette.recovery(recovery)
        }
        return palette.sleep
    }

    private func kpiTile(
        id: String,
        icon: String,
        title: String,
        value: String,
        subtitle: String,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(value == "—" ? Color.secondary : accent)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.title2.bold())
                .monospacedDigit()
                .foregroundStyle(value == "—" ? Color.secondary : Color.primary)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private var tonightIcon: String {
        Self.tonightBanner(for: core.currentStatus).icon
    }

    private var tonightStatus: String {
        Self.tonightBanner(for: core.currentStatus).status
    }

    static func tonightBanner(for status: DoseStatus) -> (icon: String, status: String) {
        switch status {
        case .noDose1: return ("moon", "Tonight: Dose 1 not recorded")
        case .dose1TimeUnknown: return ("clock.badge.exclamationmark", "Tonight: Dose 1 time unconfirmed")
        case .beforeWindow: return ("hourglass", "Tonight: Waiting for Dose 2 window")
        case .active, .nearClose: return ("alarm.fill", "Tonight: Dose 2 window open")
        case .closed: return ("clock.badge.exclamationmark", "Tonight: Dose 2 window closed")
        case .completed, .finalizing: return ("checkmark.seal.fill", "Tonight: Session complete")
        }
    }

    private func formatDuration(_ minutes: Double?) -> String {
        guard let minutes, minutes.isFinite, minutes >= 0 else { return "—" }
        return TimeIntervalMath.formatMinutes(Int(minutes.rounded()))
    }
}

// MARK: - Apple Health Sleep Stages & Biometrics Card

struct DashboardAppleHealthCard: View {
    @Environment(\.dashboardPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var model: DashboardAnalyticsModel
    @ObservedObject private var healthKit = HealthKitService.shared
    @State private var requestingPermissions = false

    private var hasStages: Bool {
        model.averageAppleHealthCoreMinutes != nil
            || model.averageAppleHealthDeepMinutes != nil
            || model.averageAppleHealthREMMinutes != nil
    }

    private var hasAnyBiometrics: Bool {
        model.averageAppleHealthAverageHR != nil
            || model.averageAppleHealthRestingHR != nil
            || model.averageAppleHealthHRVSDNN != nil
            || model.averageAppleHealthRespiratoryRate != nil
            || model.averageAppleHealthSpO2 != nil
            || model.averageAppleHealthWristTempCelsius != nil
            || model.averageAppleHealthBreathingDisturbances != nil
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(palette.chart(.red))
                Text("Apple Health Sleep & Biometrics")
                    .font(.headline)
                Spacer(minLength: 4)
                if !model.appleHealthNights.isEmpty {
                    Text("\(model.appleHealthNights.count) nights")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            if healthKit.hasAdditionalPermissionsToRequest {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(palette.timing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("New overnight Apple Health metrics ready")
                            .font(.caption.weight(.semibold))
                        Text("Allow Blood Oxygen, Sleeping Wrist Temp, and Breathing Disturbances.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Button(requestingPermissions ? "…" : "Allow") {
                        Task {
                            requestingPermissions = true
                            _ = await healthKit.requestAuthorization()
                            requestingPermissions = false
                            model.refresh()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(requestingPermissions)
                }
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }

            if model.appleHealthNights.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No Apple Health sleep nights found in this range.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Apple hides denied read permissions as empty results. Verify switches in Apple Health Settings if your Watch recorded sleep.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        HealthKitSettingsView()
                    } label: {
                        Label("Check Apple Health Settings", systemImage: "heart.text.square")
                            .font(.subheadline.weight(.medium))
                    }
                }
            } else {
                // Sleep Stages Breakdown
                if hasStages {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Avg Sleep Stages")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let eff = model.averageAppleHealthSleepEfficiency {
                                Text(String(format: "%.0f%% efficiency", eff))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(palette.coverage)
                            }
                        }

                        stageBar

                        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                            if let core = model.averageAppleHealthCoreMinutes {
                                stageLegend(label: "Core", value: formatMinutes(core), color: palette.chart(.blue))
                            }
                            if let deep = model.averageAppleHealthDeepMinutes {
                                stageLegend(label: "Deep", value: formatMinutes(deep), color: palette.chart(.indigo, warmth: 0.7))
                            }
                            if let rem = model.averageAppleHealthREMMinutes {
                                stageLegend(label: "REM", value: formatMinutes(rem), color: palette.chart(.cyan, warmth: 0.4))
                            }
                            if let awake = model.averageAppleHealthAwakeMinutes {
                                stageLegend(label: "Awake (WASO)", value: formatMinutes(awake), color: .gray)
                            }
                        }
                        .font(.caption)

                        if model.appleHealthSplitSleepNightCount > 0 {
                            Text("Includes \(model.appleHealthSplitSleepNightCount) split-sleep \(model.appleHealthSplitSleepNightCount == 1 ? "night" : "nights") combining Dose 1 + Dose 2 sleep bouts.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()
                }

                // Overnight Biometrics
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Overnight Biometrics")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.appleHealthBiometricsNightCount > 0 {
                            Text("\(model.appleHealthBiometricsNightCount) nights with Watch vitals")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                        biometricTile(
                            icon: "heart.fill",
                            title: "Avg Sleep HR",
                            value: model.averageAppleHealthAverageHR.map { String(format: "%.0f bpm", $0) } ?? "—",
                            detail: model.averageAppleHealthMinHR.map { String(format: "Min %.0f bpm", $0) },
                            color: palette.chart(.red)
                        )
                        biometricTile(
                            icon: "heart.text.square",
                            title: "Resting HR",
                            value: model.averageAppleHealthRestingHR.map { String(format: "%.0f bpm", $0) } ?? "—",
                            detail: nil,
                            color: palette.chart(.pink)
                        )
                        biometricTile(
                            icon: "waveform.path.ecg",
                            title: "HRV (SDNN)",
                            value: model.averageAppleHealthHRVSDNN.map { String(format: "%.0f ms", $0) } ?? "—",
                            detail: "Apple Watch SDNN",
                            color: palette.sleep
                        )
                        biometricTile(
                            icon: "lungs.fill",
                            title: "Respiratory Rate",
                            value: model.averageAppleHealthRespiratoryRate.map { String(format: "%.1f brpm", $0) } ?? "—",
                            detail: nil,
                            color: palette.coverage
                        )
                        biometricTile(
                            icon: "drop.fill",
                            title: "Blood Oxygen",
                            value: model.averageAppleHealthSpO2.map { String(format: "%.0f%%", $0) } ?? "—",
                            detail: "Overnight SpO2",
                            color: palette.timing
                        )
                        biometricTile(
                            icon: "thermometer.medium",
                            title: "Wrist Temp",
                            value: model.averageAppleHealthWristTempCelsius.map { HealthKitService.formatWristTemperature(celsius: $0) } ?? "—",
                            detail: "Sleeping average",
                            color: palette.chart(.orange)
                        )
                    }

                    if let breathing = model.averageAppleHealthBreathingDisturbances {
                        HStack(spacing: 8) {
                            Image(systemName: "wind")
                                .font(.caption)
                                .foregroundStyle(palette.coverage)
                            Text("Breathing Disturbances")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.1f /hr", breathing))
                                .font(.subheadline.weight(.semibold))
                        }
                        .padding(.top, 2)
                    }

                    if !hasAnyBiometrics {
                        Text("No overnight Apple Watch vitals returned yet. Open Settings → Apple Health to run a 14-day readback check.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityIdentifier("dashboard-apple-health-card")
    }

    @ViewBuilder
    private var stageBar: some View {
        let core = model.averageAppleHealthCoreMinutes ?? 0
        let deep = model.averageAppleHealthDeepMinutes ?? 0
        let rem = model.averageAppleHealthREMMinutes ?? 0
        let total = core + deep + rem
        if total > 0 {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    if core > 0 {
                        Rectangle()
                            .fill(palette.chart(.blue))
                            .frame(width: max(4, geo.size.width * CGFloat(core / total)))
                    }
                    if deep > 0 {
                        Rectangle()
                            .fill(palette.chart(.indigo, warmth: 0.7))
                            .frame(width: max(4, geo.size.width * CGFloat(deep / total)))
                    }
                    if rem > 0 {
                        Rectangle()
                            .fill(palette.chart(.cyan, warmth: 0.4))
                            .frame(width: max(4, geo.size.width * CGFloat(rem / total)))
                    }
                }
            }
            .frame(height: 12)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func stageLegend(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
    }

    private func biometricTile(icon: String, title: String, value: String, detail: String?, color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(value == "—" ? Color.secondary : color)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(value == "—" ? Color.secondary : Color.primary)
                if let detail, value != "—" {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formatMinutes(_ minutes: Double) -> String {
        TimeIntervalMath.formatMinutes(Int(minutes.rounded()))
    }
}

// MARK: - WHOOP-Ready Card (Compact When Disconnected, Side-by-Side When Connected)

struct DashboardWHOOPReadyCard: View {
    @ObservedObject var model: DashboardAnalyticsModel
    var whoopAvailable: Bool = WHOOPService.isAvailableInBuild

    static func showsDisconnectedPrompt(
        hasWhoopNights: Bool,
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild
    ) -> Bool {
        !hasWhoopNights && whoopAvailable
    }

    var body: some View {
        if !model.whoopNights.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                DashboardWHOOPCard(model: model)
                if !model.appleHealthNights.isEmpty {
                    Text("Dual-source active: Apple Health HRV is SDNN; WHOOP HRV is RMSSD. Providers are kept separate and never substituted.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
        } else if Self.showsDisconnectedPrompt(hasWhoopNights: false, whoopAvailable: whoopAvailable) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("WHOOP Integration")
                        .font(.subheadline.weight(.medium))
                    Text(WHOOPService.shared.isConnected
                         ? "Connected · No WHOOP nights in this range."
                         : "Ready when you reconnect WHOOP in Settings → Integrations.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityIdentifier("dashboard-whoop-ready-row")
        }
    }
}

// MARK: - Apple Health Sleep & Biometrics Trend Charts (Trends Tab)

struct DashboardAppleHealthSleepTrendCard: View {
    @Environment(\.dashboardPalette) private var palette
    @ObservedObject var model: DashboardAnalyticsModel

    private struct NightStagePoint: Identifiable {
        let id: String
        let date: Date
        let stage: String
        let hours: Double
    }

    private var chartPoints: [NightStagePoint] {
        let nights = model.appleHealthNights
            .sorted { $0.sessionDate < $1.sessionDate }
            .suffix(21)
        var points: [NightStagePoint] = []
        for night in nights {
            guard let date = AppFormatters.sessionDate.date(from: night.sessionDate),
                  let health = night.healthSummary else { continue }
            if health.hasStageBreakdown {
                if let core = health.coreSleepMinutes, core > 0 {
                    points.append(.init(id: night.id + "-core", date: date, stage: "Core", hours: core / 60))
                }
                if let deep = health.deepSleepMinutes, deep > 0 {
                    points.append(.init(id: night.id + "-deep", date: date, stage: "Deep", hours: deep / 60))
                }
                if let rem = health.remSleepMinutes, rem > 0 {
                    points.append(.init(id: night.id + "-rem", date: date, stage: "REM", hours: rem / 60))
                }
            } else if health.totalSleepMinutes > 0 {
                points.append(.init(id: night.id + "-asleep", date: date, stage: "Asleep", hours: health.totalSleepMinutes / 60))
            }
        }
        return points
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Apple Health Nightly Sleep")
                    .font(.headline)
                Spacer()
                if let avg = model.averageAppleHealthSleepMinutes {
                    Text("Avg \(TimeIntervalMath.formatMinutes(Int(avg.rounded())))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.sleep)
                }
            }

            #if canImport(Charts)
            if chartPoints.isEmpty {
                Text("No Apple Health sleep nights in this range yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 20)
            } else {
                Chart(chartPoints) { point in
                    BarMark(
                        x: .value("Night", point.date, unit: .day),
                        y: .value("Hours", point.hours)
                    )
                    .foregroundStyle(by: .value("Stage", point.stage))
                }
                .chartForegroundStyleScale([
                    "Core": palette.chart(.blue),
                    "Deep": palette.chart(.indigo, warmth: 0.7),
                    "REM": palette.chart(.cyan, warmth: 0.4),
                    "Asleep": palette.sleep
                ])
                .chartYAxisLabel("Hours")
                .frame(height: 210)
            }
            #endif

            Text("Shows up to 21 recent Apple Health nights in this range. Split nights combine Dose 1 + Dose 2 overnight sleep bouts.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityIdentifier("dashboard-health-sleep-trend")
    }
}

struct DashboardAppleHealthBiometricsTrendCard: View {
    enum Metric: String, CaseIterable, Identifiable {
        case hrv = "HRV (SDNN)"
        case restingHR = "Resting HR"
        case avgHR = "Sleep HR"
        case spo2 = "SpO2"
        case respRate = "Resp Rate"
        var id: String { rawValue }
    }

    @Environment(\.dashboardPalette) private var palette
    @ObservedObject var model: DashboardAnalyticsModel
    @State private var selectedMetric: Metric = .hrv

    private struct BiometricPoint: Identifiable {
        let id: String
        let date: Date
        let value: Double
    }

    private var points: [BiometricPoint] {
        model.appleHealthNights
            .sorted { $0.sessionDate < $1.sessionDate }
            .suffix(30)
            .compactMap { night in
                guard let date = AppFormatters.sessionDate.date(from: night.sessionDate),
                      let value = metricValue(for: night) else { return nil }
                return BiometricPoint(id: night.id, date: date, value: value)
            }
    }

    private func metricValue(for night: DashboardNightAggregate) -> Double? {
        switch selectedMetric {
        case .hrv: return night.appleHealthHRVSDNN
        case .restingHR: return night.appleHealthRestingHR
        case .avgHR: return night.appleHealthAverageHR
        case .spo2: return night.appleHealthSpO2
        case .respRate: return night.appleHealthRespiratoryRate
        }
    }

    private var unitLabel: String {
        switch selectedMetric {
        case .hrv: return "ms"
        case .restingHR, .avgHR: return "bpm"
        case .spo2: return "%"
        case .respRate: return "brpm"
        }
    }

    private var seriesColor: Color {
        switch selectedMetric {
        case .hrv: return palette.sleep
        case .restingHR, .avgHR: return palette.chart(.red)
        case .spo2: return palette.timing
        case .respRate: return palette.coverage
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Apple Health Overnight Vitals")
                    .font(.headline)
                Spacer()
                Picker("Vital", selection: $selectedMetric) {
                    ForEach(Metric.allCases) { metric in
                        Text(metric.rawValue).tag(metric)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("dashboard-health-vitals-picker")
            }

            #if canImport(Charts)
            if points.isEmpty {
                Text("No Apple Health \(selectedMetric.rawValue) samples in this range.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 20)
            } else {
                Chart(points) { point in
                    LineMark(
                        x: .value("Night", point.date),
                        y: .value(selectedMetric.rawValue, point.value)
                    )
                    .foregroundStyle(seriesColor)
                    .interpolationMethod(.catmullRom)

                    PointMark(
                        x: .value("Night", point.date),
                        y: .value(selectedMetric.rawValue, point.value)
                    )
                    .foregroundStyle(seriesColor)
                    .symbolSize(28)
                }
                .chartYAxisLabel(unitLabel)
                .frame(height: 190)
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityIdentifier("dashboard-health-biometrics-trend")
    }
}
