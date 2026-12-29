import SwiftUI
import Charts
import DoseCore

enum DashboardTrendMode: String, CaseIterable, Identifiable {
    case intervalVsSleep = "Interval vs Sleep"
    case recoveryTrend = "Recovery Trend"
    case cohorts = "Cohorts"
    case weekday = "Weekday"

    var id: String { rawValue }
}

struct DashboardTrendChartsCard: View {
    @Environment(\.dashboardPalette) private var palette
    @ObservedObject var model: DashboardAnalyticsModel
    @State private var trendMode: DashboardTrendMode = .intervalVsSleep

    static func availableTrendModes(
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild,
        hasWhoopData: Bool = false
    ) -> [DashboardTrendMode] {
        (whoopAvailable || hasWhoopData)
            ? [.intervalVsSleep, .recoveryTrend, .weekday]
            : [.intervalVsSleep, .weekday]
    }

    static func emptyRecoveryTrendMessage(
        whoopAvailable: Bool = WHOOPService.isAvailableInBuild
    ) -> String {
        whoopAvailable
            ? "Need WHOOP recovery data. Connect WHOOP in Settings → Integrations."
            : "WHOOP recovery data is not available in this release."
    }

    private struct RecoveryPoint: Identifiable {
        let id: String
        let date: Date
        let recovery: Double
        let hrv: Double?
    }

    private var recoveryTrendPoints: [RecoveryPoint] {
        model.whoopNights
            .compactMap { night -> RecoveryPoint? in
                guard let recovery = night.whoopRecoveryScore,
                      let date = AppFormatters.sessionDate.date(from: night.sessionDate)
                else { return nil }
                return RecoveryPoint(id: night.id, date: date, recovery: recovery, hrv: night.whoopHRV)
            }
            .sorted { $0.date < $1.date }
    }

    private var trendColorLegend: String {
        switch trendMode {
        case .intervalVsSleep:
            return (model.replayPresentation.timingContextBasis == .reported ? "Morning report: square work; circle off; triangle into block; inverted triangle out; hexagon recovery; diamond unsure/unknown. " : "Reviewed shifts: square work; circle off; diamond unknown. ") + " Single dose: 1 at zero. Blue: within reference; purple: below; orange: above; teal: single dose (warm colors in Night Mode). "
                + "Built-in recorded-spacing reference: 150–240 minutes inclusive, not a historical prescription."
        case .recoveryTrend:
            return palette.isNight ? "WHOOP recovery ranges use labeled symbols: 67–100, 34–66, below 34."
                : "WHOOP recovery: green 67–100, yellow/orange 34–66, red below 34. Symbols also identify ranges."
        case .cohorts:
            return "Saved screen answers need review; questionnaire cohort averages are withheld."
        case .weekday:
            return "Recorded pairs within the built-in 150–240 minute inclusive reference, by weekday; not a historical prescription."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Interactive Trends")
                    .font(.headline)
                Spacer()
                Picker("Trend", selection: $trendMode) {
                    ForEach(Self.availableTrendModes(hasWhoopData: !model.whoopNights.isEmpty)) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("dashboard-trend-picker")
            }

            #if canImport(Charts)
            if trendMode == .intervalVsSleep {
                DashboardTimingContextControls(model: model)
                chartBody
            }
            else { chartBody.frame(height: 220) }
            if trendMode == .intervalVsSleep {
                Text(model.sleepPairingSummary).font(.caption).accessibilityIdentifier("dashboard-sleep-pairing-counts")
                if model.automaticSleepMatchCount > 0 {
                    Text("Automatically matched: \(model.automaticSleepMatchCount) · Not manually reviewed").font(.caption)
                }
                if model.unmatchedSelectedSleepCount > 0 {
                    NavigationLink("Review unmatched sleep (\(model.unmatchedSelectedSleepCount))") { ProviderSessionAssociationView(model: model) }
                        .accessibilityIdentifier("dashboard-review-unmatched-sleep")
                }
            }
            Text(trendColorLegend).font(.caption).foregroundColor(.secondary)
            if trendMode == .weekday {
                Text(model.weekdayTimingValues.map { "\($0.name): n=\($0.count)" }.joined(separator: " · "))
                    .font(.caption).foregroundColor(.secondary)
            }
            #else
            Text("Charts are unavailable on this platform build.")
                .font(.subheadline)
                .foregroundColor(.secondary)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }

    #if canImport(Charts)
    @ViewBuilder
    private var chartBody: some View {
        switch trendMode {
        case .intervalVsSleep:
            DashboardSleepIntervalChart(model: model, rows: model.replayComparisons(
                for: model.replayDisplaySnapshots, outcome: .mainSleep, preset: .dose1ToDose2)
                .filter { $0.matchesTimingContext(model.replayPresentation) })

        case .recoveryTrend:
            let points = recoveryTrendPoints
            if points.isEmpty {
                emptyChartState(Self.emptyRecoveryTrendMessage())
            } else {
                Chart {
                    ForEach(points) { point in
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Recovery %", point.recovery)
                        )
                        .foregroundStyle(palette.chart(.green))
                        .interpolationMethod(.linear)

                        PointMark(
                            x: .value("Date", point.date),
                            y: .value("Recovery %", point.recovery)
                        )
                        .foregroundStyle(palette.recovery(point.recovery))
                        .symbol(by: .value("Recovery range", point.recovery >= 67 ? "67–100" : point.recovery >= 34 ? "34–66" : "Below 34"))
                        .symbolSize(30)
                    }

                    RuleMark(y: .value("Green Zone", 67))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(palette.chart(.green).opacity(palette.isNight ? 0.8 : 0.4))
                }
                .chartSymbolScale(["67–100": BasicChartSymbolShape.circle, "34–66": .square, "Below 34": .triangle])
                .chartYScale(domain: 0...100)
                .chartYAxisLabel("Recovery %")
            }

        case .cohorts:
            emptyChartState("Saved screen answers need review. Questionnaire cohort averages are withheld; review the original answers in Other Recorded Measures or Context & Morning Outcomes.")

        case .weekday:
            if model.weekdayTimingValues.isEmpty {
                emptyChartState("Need completed dose intervals to compute on-time weekdays.")
            } else {
                Chart(model.weekdayTimingValues) { entry in
                    BarMark(
                        x: .value("Weekday", entry.name),
                        y: .value("Recorded On-Time %", entry.value)
                    )
                    .foregroundStyle(palette.timing.gradient)
                    .annotation(position: .top) { Text("\(Int(entry.value.rounded()))%").font(.caption2) }
                }
                .chartYScale(domain: 0...100)
                .chartYAxisLabel("Recorded On-Time %")
            }
        }
    }

    private func emptyChartState(_ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.title3)
                .foregroundColor(.secondary)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #endif


}

struct DashboardRecentNightsCard: View {
    @Environment(\.dashboardPalette) private var palette
    let nights: [DashboardNightAggregate]
    var onResolveDuplicateGroup: (StoredEventDuplicateGroup) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recent Nights · up to 14")
                    .font(.headline)
                Spacer()
                CurrentTimeZoneSummaryView(compact: true)
            }

            if nights.isEmpty {
                Text("No nights with dashboard data yet.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(nights) { night in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(shortDate(night.sessionDate)).font(.subheadline.bold())
                            if night.healthSummary?.isSplitSleepNight == true {
                                Text("Split")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(palette.sleep.opacity(0.15), in: Capsule())
                                    .foregroundStyle(palette.sleep)
                            }
                            Spacer()
                            Text(intervalText(night))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.timing)
                        }
                        Text(sleepText(night))
                            .font(.caption)
                            .foregroundStyle(night.appleHealthSleepMinutes == nil && night.whoopSleepMinutes == nil ? .secondary : palette.sleep)
                        if let stages = appleHealthStagesLine(night) {
                            Text(stages)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let vitals = appleHealthVitalsLine(night) {
                            Text(vitals)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let recovery = night.whoopRecoveryScore {
                            Text("WHOOP recovery: \(Int(recovery))%")
                                .font(.caption)
                                .foregroundStyle(palette.recovery(recovery))
                        }
                        Text("Coverage: \(night.dataCategoryCount)/4 categories")
                            .font(.caption2)
                            .foregroundStyle(palette.coverage)
                        let duplicates = buildStoredEventDuplicateGroups(events: night.events)
                        if let firstGroup = duplicates.first {
                            Button {
                                onResolveDuplicateGroup(firstGroup)
                            } label: {
                                Label("\(duplicates.count)", systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Resolve duplicates for \(night.sessionDate)")
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .contain)
                    Divider()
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

    private func shortDate(_ sessionDate: String) -> String {
        guard let date = AppFormatters.sessionDate.date(from: sessionDate) else { return sessionDate }
        return AppFormatters.shortDate.string(from: date)
    }

    private func intervalText(_ night: DashboardNightAggregate) -> String {
        if night.dose2Skipped && night.dose2Time == nil {
            return "Skipped"
        }
        if let interval = night.intervalMinutes {
            return TimeIntervalMath.formatMinutes(interval)
        }
        if night.dose1Time != nil && night.dose2Time != nil {
            if !night.dose1HasUnknownTime && !night.dose2HasUnknownTime && night.hasNonExactDoseTiming {
                return "Both doses recorded · Approximate time"
            }
            return (night.dose1HasUnknownTime || night.dose2HasUnknownTime)
                ? "Both doses recorded · Time unknown"
                : "Both doses recorded · Interval needs review"
        }
        if night.dose1Time != nil {
            if night.dose1HasUnknownTime { return "Dose 1 time unknown" }
            if night.dose1HasApproximateTime { return "Dose 1 time approximate" }
            return night.isPendingDose2(at: Date()) ? "Dose 2 pending" : "Dose 2 not recorded"
        }
        return "No dose data"
    }

    private func sleepText(_ night: DashboardNightAggregate) -> String {
        var values: [String] = []
        if let minutes = night.appleHealthSleepMinutes { values.append("Apple Health: \(TimeIntervalMath.formatMinutes(Int(minutes.rounded())))") }
        if let minutes = night.whoopSleepMinutes { values.append("WHOOP: \(TimeIntervalMath.formatMinutes(Int(minutes.rounded())))") }
        return values.isEmpty ? "No sleep data" : values.joined(separator: " • ")
    }

    private func appleHealthStagesLine(_ night: DashboardNightAggregate) -> String? {
        var parts: [String] = []
        if let core = night.appleHealthCoreMinutes { parts.append("Core \(TimeIntervalMath.formatMinutes(Int(core.rounded())))") }
        if let deep = night.appleHealthDeepMinutes { parts.append("Deep \(TimeIntervalMath.formatMinutes(Int(deep.rounded())))") }
        if let rem = night.appleHealthREMMinutes { parts.append("REM \(TimeIntervalMath.formatMinutes(Int(rem.rounded())))") }
        if let eff = night.appleHealthSleepEfficiency { parts.append(String(format: "%.0f%% eff", eff)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func appleHealthVitalsLine(_ night: DashboardNightAggregate) -> String? {
        var parts: [String] = []
        if let hr = night.appleHealthAverageHR { parts.append("HR \(Int(hr.rounded()))") }
        if let rhr = night.appleHealthRestingHR { parts.append("RHR \(Int(rhr.rounded()))") }
        if let hrv = night.appleHealthHRVSDNN { parts.append("HRV \(Int(hrv.rounded()))ms SDNN") }
        if let spo2 = night.appleHealthSpO2 { parts.append("SpO2 \(Int(spo2.rounded()))%") }
        if let rr = night.appleHealthRespiratoryRate { parts.append(String(format: "RR %.1f", rr)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct DashboardPeriodComparisonCard: View {
    @Environment(\.dashboardPalette) private var palette
    @ObservedObject var model: DashboardAnalyticsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("vs. Prior \(model.selectedRange.label)")
                    .font(.headline)
                Spacer()
                Text("\(model.priorPeriodNights.count) prior nights")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Text("Changes versus the preceding equal-length period: rate in percentage points (pp), other metrics in relative percent. Missing values are excluded; increases are not automatically improvements. Sleep: \(model.sleepSource.rawValue).")
                .font(.caption).foregroundColor(.secondary)
            ForEach(model.periodComparison, id: \.metricName) { delta in
                VStack(alignment: .leading, spacing: 6) {
                    Text(delta.metricName).font(.subheadline.bold())
                    Text("Current: \(delta.current.map { formatValue(delta.metricName, $0) } ?? "No data") · Prior: \(delta.prior.map { formatValue(delta.metricName, $0) } ?? "No data")")
                        .font(.subheadline).foregroundColor(comparisonColor(delta.metricName))
                    Text(delta.delta.map { String(format: "%+.0f", $0) + " " + delta.deltaUnit } ?? (delta.isNew ? "From a zero baseline" : "Change unavailable"))
                        .font(.caption.bold())
                        .foregroundColor(comparisonColor(delta.metricName))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(comparisonColor(delta.metricName).opacity(0.15)))
                }.accessibilityElement(children: .combine)
                Divider()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }

    private func comparisonColor(_ name: String) -> Color {
        ["Avg Sleep", "Sleep Quality", "Recovery", "HRV"].contains(name) ? palette.sleep : palette.timing
    }

    private func formatValue(_ name: String, _ value: Double) -> String {
        switch name {
        case "Recorded On-Time %": return String(format: "%.0f%%", value)
        case "Avg Interval": return TimeIntervalMath.formatMinutes(Int(value.rounded()))
        case "Avg Sleep": return TimeIntervalMath.formatMinutes(Int(value.rounded()))
        case "Recovery": return String(format: "%.0f%%", value)
        case "HRV": return String(format: "%.1f ms", value)
        case "Sleep Quality": return String(format: "%.1f / 5", value)
        default: return String(format: "%.1f", value)
        }
    }

}

/// A small read-only entry point; exact record inspection remains in Session Replay.
struct DashboardHomeTrend: View {
    @ObservedObject var model: DashboardAnalyticsModel
    @Environment(\.dashboardPalette) private var palette
    private var pairs: [DashboardNightAggregate] {
        Array(model.populatedNights.filter { $0.exactIntervalMinutes != nil }.prefix(14)).reversed()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Dose spacing").font(.headline)
            if pairs.isEmpty {
                Label("No recorded pairs in this period", systemImage: "chart.xyaxis.line")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20)
                Text("A trend appears when both dose times are recorded with a valid interval.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Chart(pairs) { night in
                    if let interval = night.exactIntervalMinutes {
                        PointMark(x: .value("Treatment night", night.sessionDate),
                                  y: .value("Minutes between doses", interval))
                            .foregroundStyle(palette.timing).symbolSize(45)
                            .accessibilityLabel("Treatment night " + night.sessionDate)
                            .accessibilityValue("\(interval) minutes between recorded doses")
                    }
                }.chartYAxisLabel("Minutes")
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisTick()
                        AxisValueLabel { if let day = value.as(String.self) { Text(String(day.suffix(5))) } }
                    } }
                    .frame(height: 150)
                    .accessibilityIdentifier("dashboard-home-spacing-chart")
                Text("Most recent \(pairs.count) valid pairs in this period. Missing pairs are omitted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}
