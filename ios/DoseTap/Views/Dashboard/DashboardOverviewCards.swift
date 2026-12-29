import SwiftUI
import DoseCore

struct DashboardExecutiveSummaryCard: View {
    @Environment(\.dashboardPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var model: DashboardAnalyticsModel
    @ObservedObject var core: DoseTapCore
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize || verticalSizeClass != .compact {
                Text("Recorded Nights").font(.headline)
            }
            LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible(), alignment: .leading)] : [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 12) {
                kpi("In-window pairs", model.onTimePercentage.map { String(format: "%.0f%%", $0) } ?? "—")
                kpi("Outcomes recorded", model.completionRate.map { String(format: "%.0f%%", $0) } ?? "—")
                kpi("Recorded pairs", "\(model.recordedPairCount)")
                kpi("Pending Dose 2", "\(model.pendingDose2OutcomeCount)")
                kpi("Finished-night streak", "\(model.finishedNightStreak) \(model.finishedNightStreak == 1 ? "night" : "nights")")
                kpi("Nights with data", "\(model.populatedNights.count)")
                kpi("Coverage · 3+ categories", "\(model.threeCategoryNightCount) nights", color: palette.coverage)
                if WHOOPService.isAvailableInBuild || !model.whoopNights.isEmpty {
                    kpi("WHOOP Recovery", model.averageWhoopRecovery.map { String(format: "%.0f%%", $0) } ?? "No data", color: palette.recovery(model.averageWhoopRecovery))
                    kpi("WHOOP HRV", model.averageWhoopHRV.map { String(format: "%.0f ms", $0) } ?? "No data", color: palette.sleep)
                }
            }
            Text("In-window rate uses \(model.recordedPairCount) valid recorded pairs. Outcomes: \(model.recordedDose2OutcomeCount)/\(model.eligibleDose2OutcomeCount), including explicit skips; pending nights are excluded.")
                .font(.caption).foregroundColor(.secondary)
            Text("Streak ends with the previous night, resets at gaps and is limited to this range. Coverage counts records, not confidence.")
                .font(.caption).foregroundColor(.secondary)
            Label(tonightStatus, systemImage: "moon")
                .font(.callout).foregroundColor(palette.timing)
            if let lastRefresh = model.lastRefresh {
                Text("Updated \(lastRefresh.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(RoundedRectangle(cornerRadius: 16).fill(Color(.systemGray6)))
    }

    private func kpi(_ title: String, _ value: String, color: Color? = nil) -> some View {
        let layout = verticalSizeClass == .compact && dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        return layout {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.title2.bold()).foregroundColor(value == "No data" || value == "—" ? .secondary : (color ?? palette.timing))
        }.accessibilityElement(children: .combine).accessibilityIdentifier("dashboard-summary-" + title)
    }

    private var tonightStatus: String {
        Self.tonightStatusText(for: core.currentStatus)
    }

    static func tonightStatusText(for status: DoseStatus) -> String {
        switch status {
        case .noDose1: return "Tonight: Dose 1 not recorded"
        case .dose1TimeUnknown: return "Tonight: Dose 1 time unconfirmed"
        case .beforeWindow: return "Tonight: Waiting for Dose 2 window"
        case .active, .nearClose: return "Tonight: Dose 2 window open"
        case .closed: return "Tonight: Dose 2 window closed"
        case .completed, .finalizing: return "Tonight: Session complete"
        }
    }

}

struct DashboardDosingSnapshotCard: View {
    @Environment(\.dashboardPalette) private var palette
    @ObservedObject var model: DashboardAnalyticsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recorded Dose Timing")
                .font(.headline)
            metricRow(title: "Avg Interval", value: formatInterval(minutes: model.averageIntervalMinutes))
            metricRow(title: "Avg logged snoozes", value: model.averageSnoozeCount.map { String(format: "%.1f", $0) } ?? "No data")
            metricRow(title: "Missing Dose 2 Outcomes", value: "\(model.missingDose2OutcomeCount)")
            metricRow(title: "Duplicate Nights", value: "\(model.duplicateNightCount)")
            metricRow(title: "Intervals needing review", value: "\(model.invalidIntervalCount)")
            metricRow(title: "Record review flags", value: "\(model.duplicateNightCount + model.missingDose2OutcomeCount + model.invalidIntervalCount)")
            Text("Review flags count duplicate-event nights, unrecorded Dose 2 outcomes and invalid intervals; one night may contribute more than one issue. Equal or reversed dose times stay recorded but are excluded from spacing summaries.")
                .font(.caption).foregroundColor(.secondary)
            metricRow(title: "Early pairs", value: "\(model.timingCount(.early))")
            metricRow(title: "In-window pairs", value: "\(model.timingCount(.inWindow))")
            metricRow(title: "Late pairs", value: "\(model.timingCount(.late))")
            metricRow(title: "Explicitly skipped", value: "\(model.skippedDose2Count)")
            metricRow(title: "Extra doses logged", value: "\(model.extraDoseCount)")
            Text("Timing describes recorded timestamps using the app's existing window. It does not assess treatment effectiveness.")
                .font(.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }

    private func metricRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(value == "No data" ? .secondary : (title == "Record review flags" && value != "0" ? palette.review : palette.timing))
        }
    }

    private func formatInterval(minutes: Double?) -> String {
        guard let minutes else { return "No data" }
        return TimeIntervalMath.formatMinutes(Int(minutes.rounded()))
    }
}

struct DashboardSleepSnapshotCard: View {
    @Environment(\.dashboardPalette) private var palette
    @ObservedObject var model: DashboardAnalyticsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sleep Outcomes")
                .font(.headline)
            if WHOOPService.isAvailableInBuild || !model.whoopNights.isEmpty {
                Text("Sleep readings: Apple Health n=\(model.populatedNights.compactMap(\.appleHealthSleepMinutes).count), WHOOP n=\(model.populatedNights.compactMap(\.whoopSleepMinutes).count).")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Text("Sleep readings: Apple Health n=\(model.populatedNights.compactMap(\.appleHealthSleepMinutes).count).")
                    .font(.caption).foregroundColor(.secondary)
            }
            metricRow(title: "Avg Apple Health Sleep", value: formatMinutes(model.averageAppleHealthSleepMinutes))
            if WHOOPService.isAvailableInBuild || !model.whoopNights.isEmpty {
                metricRow(title: "Avg WHOOP Sleep", value: formatMinutes(model.averageWhoopSleepMinutes))
            }
            metricRow(title: "Time to first wake · Health", value: formatMinutes(model.averageTTFW))
            metricRow(title: "Avg wakes · Health", value: model.averageWakeCount.map { String(format: "%.1f", $0) } ?? "No data")
            metricRow(title: "Bathroom logs", value: "\(model.bathroomLogCount)")
            Text("First-wake timing n=\(model.populatedNights.compactMap(\.ttfwMinutes).count); wake counts n=\(model.populatedNights.compactMap(\.wakeCount).count). Bathroom logs do not measure duration.")
                .font(.caption).foregroundColor(.secondary)
            metricRow(title: "Avg Sleep Quality", value: model.averageSleepQuality.map { String(format: "%.1f / 5", $0) } ?? "No data")
            Text("Morning ratings: n=\(model.populatedNights.filter { $0.morningCheckIn != nil }.count).")
                .font(.caption).foregroundColor(.secondary)
            metricRow(title: "Avg Readiness", value: model.averageReadiness.map { String(format: "%.1f / 5", $0) } ?? "No data")
            metricRow(title: "Nap Nights", value: "\(model.napNightCount)")
            metricRow(title: "Avg nap time per nap night", value: formatMinutes(model.averageNapMinutes))


        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }

    private func metricRow(title: String, value: String, color: Color? = nil) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(value == "No data" ? .secondary : (color ?? palette.sleep))
        }
    }

    private func formatMinutes(_ value: Double?) -> String {
        guard let value else { return "No data" }
        return TimeIntervalMath.formatMinutes(Int(value.rounded()))
    }

    private func recoveryColor(_ score: Double) -> Color {
        palette.recovery(score)
    }
}

struct DashboardWHOOPCard: View {
    @Environment(\.dashboardPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var model: DashboardAnalyticsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "w.circle.fill")
                    .font(.headline)
                    .foregroundColor(.green)
                Text("WHOOP Recovery & Biometrics")
                    .font(.headline)
                Spacer()
                Text("\(model.whoopNights.count) nights")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Text("Recovery n=\(model.whoopNights.compactMap(\.whoopRecoveryScore).count) · HRV n=\(model.whoopNights.compactMap(\.whoopHRV).count). Missing readings are excluded from each average.")
                .font(.caption).foregroundColor(.secondary)
            if let recovery = model.averageWhoopRecovery {
                HStack(spacing: 16) {
                    recoveryGauge(score: recovery)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Avg Recovery")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(String(format: "%.0f%%", recovery))
                            .font(.title2.bold())
                            .foregroundColor(whoopRecoveryColor(recovery))
                        Text(recoveryLabel(recovery))
                            .font(.caption2)
                            .foregroundColor(whoopRecoveryColor(recovery))
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }

            Divider()

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                biometricTile(icon: "waveform.path.ecg", title: "HRV (RMSSD)", value: model.averageWhoopHRV.map { String(format: "%.0f ms", $0) } ?? "No data", color: palette.sleep)
                biometricTile(icon: "heart.fill", title: "Resting HR", value: model.averageWhoopRestingHR.map { String(format: "%.0f bpm", $0) } ?? "No data", color: palette.sleep)
                biometricTile(icon: "moon.fill", title: "Sleep Efficiency", value: model.averageWhoopSleepEfficiency.map { String(format: "%.0f%%", $0) } ?? "No data", color: palette.sleep)
                biometricTile(icon: "lungs.fill", title: "Respiratory Rate", value: model.averageWhoopRespiratoryRate.map { String(format: "%.1f brpm", $0) } ?? "No data", color: palette.sleep)
            }
            if model.averageWhoopDeepMinutes == nil && model.averageWhoopREMMinutes == nil {
                Text("Sleep stages: No complete stage readings").font(.callout).foregroundColor(.secondary)
            }
            if model.averageWhoopAwakeMinutes == nil {
                Text("Awake: No data").font(.callout).foregroundColor(.secondary)
            }
            if model.averageWhoopDisturbances == nil {
                Text("Disturbances: No data").font(.callout).foregroundColor(.secondary)
            }
            if model.averageWhoopRecovery == nil {
                Text("WHOOP Recovery: No data").font(.callout).foregroundColor(.secondary)
            }

            if model.averageWhoopDeepMinutes != nil || model.averageWhoopREMMinutes != nil {
                Divider()
                Text("Avg Sleep Stages")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)

                sleepStageBar
                if palette.isNight {
                    Text("Stack order: Light, Deep, REM. Awake is shown separately below.").font(.caption)
                }

                VStack(alignment: .leading, spacing: 8) {
                    if let light = model.averageWhoopLightMinutes {
                        stageLegend(label: "Light", value: formatMin(light), color: palette.chart(.blue))
                    }
                    if let awake = model.averageWhoopAwakeMinutes {
                        stageLegend(label: "Awake (outside sleep total)", value: formatMin(awake), color: .gray)
                    }
                    if let deep = model.averageWhoopDeepMinutes {
                        stageLegend(label: "Deep", value: formatMin(deep), color: palette.chart(.indigo, warmth: 0.7))
                    }
                    if let rem = model.averageWhoopREMMinutes {
                        stageLegend(label: "REM", value: formatMin(rem), color: palette.chart(.cyan, warmth: 0.4))
                    }
                    if let dist = model.averageWhoopDisturbances {
                        stageLegend(label: "Disturbances", value: String(format: "%.1f", dist), color: .orange)
                    }
                }
                .font(.caption2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }

    private func recoveryGauge(score: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color(.systemGray4), lineWidth: 6)
                .frame(width: 56, height: 56)
            Circle()
                .trim(from: 0, to: CGFloat(min(score, 100)) / 100)
                .stroke(whoopRecoveryColor(score), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 56, height: 56)
            Text(String(format: "%.0f", score))
                .font(.caption.bold())
                .foregroundColor(whoopRecoveryColor(score))
        }
    }

    private func biometricTile(icon: String, title: String, value: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(value == "No data" ? .secondary : color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.subheadline.bold())
                    .foregroundColor(value == "No data" ? .secondary : color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var sleepStageBar: some View {
        let deep = model.averageWhoopDeepMinutes ?? 0
        let rem = model.averageWhoopREMMinutes ?? 0
        let light = model.averageWhoopLightMinutes ?? 0
        let total = deep + rem + light
        if total > 0 {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    palette.chart(.blue).frame(width: geo.size.width * CGFloat(light / total))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(palette.chart(.indigo, warmth: 0.7))
                        .frame(width: geo.size.width * CGFloat(deep / total))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(palette.chart(.cyan, warmth: 0.4))
                        .frame(width: geo.size.width * CGFloat(rem / total))
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
    }

    private func stageLegend(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(label): \(value)")
                .foregroundColor(.secondary)
        }
    }

    private func whoopRecoveryColor(_ score: Double) -> Color {
        palette.recovery(score)
    }

    private func recoveryLabel(_ score: Double) -> String {
        if score >= 67 { return "WHOOP green range" }
        if score >= 34 { return "WHOOP yellow range" }
        return "WHOOP red range"
    }

    private func formatMin(_ minutes: Double) -> String {
        let hours = Int(minutes) / 60
        let mins = Int(minutes) % 60
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }
}

struct DashboardDataQualityCard: View {
    @Environment(\.dashboardPalette) private var palette
    @ObservedObject var model: DashboardAnalyticsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Data Coverage")
                .font(.headline)
            Text("Rates use all \(model.populatedNights.count) nights with data in this range. Coverage describes available records, not accuracy or statistical confidence.")
                .font(.caption).foregroundColor(.secondary)
            if WHOOPService.isAvailableInBuild || !model.whoopNights.isEmpty || model.whoopSnapshot != nil {
                Text("Apple Health: \(model.populatedNights.filter { $0.healthSummary != nil }.count) nights • WHOOP: \(model.whoopNights.count) nights")
                    .font(.caption).foregroundColor(.secondary)
            } else {
                Text("Apple Health: \(model.populatedNights.filter { $0.healthSummary != nil }.count) nights")
                    .font(.caption).foregroundColor(.secondary)
            }
            Text("Morning check-in rate: \(model.morningCheckInRate.map { String(format: "%.0f%%", $0) } ?? "No data")")
                .font(.subheadline)
                .foregroundColor(model.morningCheckInRate == nil ? .secondary : palette.coverage)
            Text("Pre-sleep log rate: \(model.preSleepLogRate.map { String(format: "%.0f%%", $0) } ?? "No data")")
                .font(.subheadline)
                .foregroundColor(model.preSleepLogRate == nil ? .secondary : palette.coverage)
            Text("Nights without Apple Health data: \(model.missingHealthSummaryCount)")
                .font(.subheadline)
                .foregroundColor(palette.coverage)
            coverage("\(model.sleepSource.rawValue) sleep readings", available: model.sleepSampleCount)
            coverage("Following-day work/off answer", available: model.explicitDayTypeCount)
            coverage("Timed sleepiness 0–10", available: model.timedSleepinessCount)
            coverage("Reported final wake", available: model.recordedFinalWakeCount)
            Text("Missing counts are among recorded nights only; days with no records are not counted as zero sleep or missed doses. Work/off answers are not inferred from a schedule.")
                .font(.caption).foregroundColor(.secondary)
            Text(WHOOPService.isAvailableInBuild || !model.whoopNights.isEmpty || model.whoopSnapshot != nil
                ? model.healthQueryDescription + " " + model.whoopQueryDescription
                : model.healthQueryDescription)
                .font(.caption).foregroundColor(.secondary)
            Text("Nights with duplicate event clusters: \(model.duplicateNightCount)")
                .font(.subheadline)
                .foregroundColor(palette.coverage)
            Text("Categories: dose outcome, sleep reading, morning check-in, completed pre-sleep log.")
                .font(.caption).foregroundColor(.secondary)
            Text("Nights with at least 3 of 4 data categories: \(model.threeCategoryNightCount)")
                .font(.subheadline)
                .foregroundColor(palette.coverage)
            if let error = model.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }

    private func coverage(_ title: String, available: Int) -> some View {
        Text("\(title): \(available)/\(model.populatedNights.count) available · \(max(0, model.populatedNights.count - available)) missing")
            .font(.subheadline).foregroundColor(palette.coverage)
    }

}

struct DashboardIntegrationsCard: View {
    @Environment(\.dashboardPalette) private var palette
    let states: [DashboardIntegrationState]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Integrations")
                .font(.headline)

            if states.isEmpty {
                Text("No integration states available yet.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(states) { state in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Circle()
                                .fill(palette.chart(state.color))
                                .frame(width: 8, height: 8)
                            Text(state.name)
                                .font(.subheadline.bold())
                            Spacer()
                            Text(state.status)
                                .font(.caption)
                                .foregroundColor(state.color)
                        }
                        Text(state.detail)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }
}

/// The everyday overview stays small; the complete measure inventory remains in Explore.
struct DashboardHomeSummary: View {
    @ObservedObject var model: DashboardAnalyticsModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dashboardPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !typeSize.isAccessibilitySize || verticalSizeClass != .compact {
                Text("Your nights").font(.title2.bold())
            }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            layout {
                metric("Nights with data", value: model.populatedNights.count, id: "dashboard-home-nights")
                metric("Recorded dose pairs", value: model.recordedPairCount, id: "dashboard-home-pairs")
            }
            Text(model.selectedRange.label + " · whole reporting period")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func metric(_ label: String, value: Int, id: String) -> some View {
        let layout = typeSize.isAccessibilitySize && verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        return layout {
            Text(value.formatted()).font(.largeTitle.weight(.semibold)).monospacedDigit()
                .foregroundStyle(palette.timing)
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine).accessibilityIdentifier(id)
    }
}
