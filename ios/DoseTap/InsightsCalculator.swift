import Foundation
import SwiftUI
import DoseCore

/// Counts recorded entries, never inferred awakenings or awake minutes.
struct BathroomLogSummary {
    let totalLogs: Int
    let nightsWithLogs: Int
    let recordedNights: Int

    init(nightEvents: [[StoredSleepEvent]]) {
        let counts = nightEvents.map { events in
            events.filter { normalizeStoredEventType($0.eventType) == "bathroom" }.count
        }
        totalLogs = counts.reduce(0, +)
        nightsWithLogs = counts.filter { $0 > 0 }.count
        recordedNights = counts.count
    }

    var valueText: String { recordedNights == 0 ? "No history" : "\(totalLogs) logged" }
    var coverageText: String {
        recordedNights == 0 ? "No recorded nights in this summary."
            : "\(nightsWithLogs) of \(recordedNights) recorded nights have bathroom logs."
    }
    var explanation: String {
        "\(coverageText) Logs do not measure awake time; no entry does not mean no awakening."
    }
}

/// Calculates descriptive metrics from historical session records.
@MainActor
public class InsightsCalculator: ObservableObject {
    
    static let shared = InsightsCalculator()
    private let repository: SessionRepository

    init(repository: SessionRepository? = nil) {
        self.repository = repository ?? .shared
    }
    
    // MARK: - Published Metrics
    @Published var onTimePercentage: Double = 0
    @Published var averageIntervalMinutes: Double = 0
    @Published var naturalWakePercentage: Double = 0
    @Published var wakeMethodSampleCount: Int = 0
    @Published var bathroomLogs = BathroomLogSummary(nightEvents: [])
    @Published var totalSessions: Int = 0
    @Published var completedSessions: Int = 0
    @Published var skippedSessions: Int = 0
    @Published var onTimeSessionCount: Int = 0
    @Published var intervalSampleCount: Int = 0
    
    // MARK: - Recent Sessions Data
    @Published var recentSessions: [SessionInsight] = []
    
    // MARK: - Session Insight Model
    struct SessionInsight: Identifiable {
        let id = UUID()
        let sessionDate: String
        let dose1Time: Date?
        let dose2Time: Date?
        let intervalMinutes: Int?
        let isOnTime: Bool?  // nil when there is no measurable pair
        let isSkipped: Bool
        let snoozeCount: Int
        let eventCount: Int
        let bathroomLogCount: Int
    }

    // MARK: - Compute Insights
    
    /// Compute all insights from recent session history
    /// - Parameter days: Number of days to analyze (default 14)
    func computeInsights(days: Int = 14) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--uitesting-bathroom-insights") {
            // Display-only fixture; never seeds source events or medication records.
            resetMetrics()
            totalSessions = 3
            let event = StoredSleepEvent(id: "insight-fixture", eventType: "Bathroom",
                timestamp: Date(timeIntervalSince1970: 0), sessionDate: "2026-09-08")
            bathroomLogs = BathroomLogSummary(nightEvents: [[event, event], [event], []])
            return
        }
        #endif
        let sessions = days > 0 ? repository.fetchRecentSessions(days: days) : []
        
        guard !sessions.isEmpty else {
            resetMetrics()
            return
        }
        
        totalSessions = sessions.count
        
        var onTimeSessions = 0
        var completedCount = 0
        var skippedCount = 0
        var totalInterval: Double = 0
        var intervalsCount = 0
        var wakeMethods: [Dose2WakeKind] = []
        var nightEvents: [[StoredSleepEvent]] = []
        
        var insights: [SessionInsight] = []
        
        for session in sessions {
            var intervalMinutes: Int? = nil
            var isOnTime: Bool?
            // A failed diary read must not suppress independently readable medication history.
            let diary = try? repository.nightOutcomeSnapshot(sessionDate: session.sessionDate)
            let history = diary?.history ?? (try? repository.historySnapshot(sessionDate: session.sessionDate))
            let doses = NightDoseMeasurements(history?.events ?? [])
            let resolvedDose1 = doses.exactFirst
            let resolvedDose2 = doses.exactSecond
            let resolvedDose2Skipped = doses.secondSkipped || session.dose2Skipped
            let resolvedSnoozeCount = max(session.snoozeCount,
                repository.fetchDoseLog(forSession: session.sessionDate)?.snoozeCount ?? 0)
            if doses.completed { completedCount += 1 }
            if doses.second != nil, let method = diary?.record?.answers.wakeMethod {
                wakeMethods.append(method)
            }
            if let d1 = resolvedDose1, let d2 = resolvedDose2 {
                let seconds = d2.timeIntervalSince(d1)
                if seconds.isFinite, seconds > 0 {
                    intervalMinutes = TimeIntervalMath.minutesBetween(start: d1, end: d2)
                    totalInterval += seconds / 60
                    intervalsCount += 1
                    isOnTime = MedicationTiming.classify(elapsedSeconds: seconds) == .inWindow
                    if isOnTime == true { onTimeSessions += 1 }
                }
            }

            if resolvedDose2Skipped {
                skippedCount += 1
            }
            
            let events = repository.fetchSleepEvents(forSession: session.sessionDate)
            nightEvents.append(events)
            let bathroomCount = BathroomLogSummary(nightEvents: [events]).totalLogs
            
            let insight = SessionInsight(
                sessionDate: session.sessionDate,
                dose1Time: resolvedDose1,
                dose2Time: resolvedDose2,
                intervalMinutes: intervalMinutes,
                isOnTime: isOnTime,
                isSkipped: resolvedDose2Skipped,
                snoozeCount: resolvedSnoozeCount,
                eventCount: session.eventCount,
                bathroomLogCount: bathroomCount
            )
            insights.append(insight)
        }
        
        // Calculate percentages and averages
        completedSessions = completedCount
        skippedSessions = skippedCount
        onTimeSessionCount = onTimeSessions
        intervalSampleCount = intervalsCount
        bathroomLogs = BathroomLogSummary(nightEvents: nightEvents)
        let wakeSummary = WakeMethodSummary(wakeMethods)
        wakeMethodSampleCount = wakeSummary.answeredCount
        naturalWakePercentage = wakeSummary.naturalPercentage ?? 0
        
        if intervalsCount > 0 {
            onTimePercentage = Double(onTimeSessions) / Double(intervalsCount) * 100
            averageIntervalMinutes = totalInterval / Double(intervalsCount)
        } else {
            onTimePercentage = 0
            averageIntervalMinutes = 0
        }

        recentSessions = insights
    }
    
    /// Reset all metrics to zero
    private func resetMetrics() {
        onTimePercentage = 0
        averageIntervalMinutes = 0
        naturalWakePercentage = 0
        wakeMethodSampleCount = 0
        bathroomLogs = BathroomLogSummary(nightEvents: [])
        totalSessions = 0
        completedSessions = 0
        skippedSessions = 0
        onTimeSessionCount = 0
        intervalSampleCount = 0
        recentSessions = []
    }
    
    // MARK: - Formatted Values
    
    var formattedOnTimePercentage: String {
        guard intervalSampleCount > 0 else { return "No data yet" }
        return String(format: "%.0f%%", onTimePercentage)
    }
    
    var formattedAverageInterval: String {
        guard intervalSampleCount > 0 else { return "No data yet" }
        let hours = Int(averageIntervalMinutes) / 60
        let mins = Int(averageIntervalMinutes) % 60
        return "\(hours)h \(mins)m"
    }
    
    var formattedNaturalWakePercentage: String {
        guard wakeMethodSampleCount > 0 else { return "No data yet" }
        return String(format: "%.0f%%", naturalWakePercentage)
    }
    
    var onTimeSummary: String {
        guard intervalSampleCount > 0 else { return "No data yet" }
        return "\(onTimeSessionCount)/\(intervalSampleCount) nights with exact times in the 150–240 min window"
    }

    var intervalSummary: String {
        if intervalSampleCount == 0 {
            return "Needs both exact dose times in order on the same night"
        }
        if intervalSampleCount < 3 {
            return "Early trend (\(intervalSampleCount)/3 nights)"
        }
        return "Based on \(intervalSampleCount) nights with exact dose times"
    }

    var naturalWakeSummary: String {
        guard wakeMethodSampleCount > 0 else {
            return "Record how you woke for Dose 2; snoozes do not identify wake method"
        }
        return "\(wakeMethodSampleCount) explicitly answered Dose 2 wakes; unknown answers excluded"
    }

    var completionRate: String {
        guard totalSessions > 0 else { return "–" }
        let rate = Double(completedSessions) / Double(totalSessions) * 100
        return String(format: "%.0f%%", rate)
    }
}

// MARK: - Insights Summary Card View

struct InsightsSummaryCard: View {
    @ObservedObject var insights = InsightsCalculator.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var title: String = "Your Insights"
    var showDefinitions: Bool = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let headerLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout())
            headerLayout {
                Text(title)
                    .font(.headline)
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Text("Recorded nights: \(insights.totalSessions)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
                                     count: dynamicTypeSize.isAccessibilitySize ? 1 : (showDefinitions ? 2 : 4)),
                      alignment: .center, spacing: 8) {
                InsightMetricView(
                    title: "On-Time",
                    value: insights.formattedOnTimePercentage,
                    icon: "checkmark.circle.fill",
                    color: insights.intervalSampleCount == 0 ? .gray : (insights.onTimePercentage >= 80 ? .green : (insights.onTimePercentage >= 50 ? .orange : .red)),
                    detail: insights.onTimeSummary,
                    showDetail: showDefinitions
                )
                
                InsightMetricView(
                    title: "Avg Interval",
                    value: insights.formattedAverageInterval,
                    icon: "clock.fill",
                    color: insights.intervalSampleCount == 0 ? .gray : .blue,
                    detail: insights.intervalSummary,
                    showDetail: showDefinitions
                )
                InsightMetricView(
                    title: "Natural Wake",
                    value: insights.formattedNaturalWakePercentage,
                    icon: "sun.max.fill",
                    color: insights.wakeMethodSampleCount == 0 ? .gray : .yellow,
                    detail: insights.naturalWakeSummary,
                    showDetail: showDefinitions
                )
                
                InsightMetricView(
                    title: "Bathroom Logs",
                    value: insights.bathroomLogs.valueText,
                    icon: "list.bullet",
                    color: insights.bathroomLogs.totalLogs == 0 ? .gray : .purple,
                    detail: insights.bathroomLogs.explanation,
                    showDetail: false
                )
            }
            Text(insights.bathroomLogs.explanation)
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.systemGray6))
        )
        .onAppear {
            insights.computeInsights()
        }
        .onReceive(SessionRepository.shared.sessionDidChange) { _ in
            insights.computeInsights()
        }
    }
}

struct InsightMetricView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let value: String
    let icon: String
    let color: Color
    let detail: String?
    let showDetail: Bool
    
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(color)
            
            Text(value)
                .font(.system(.subheadline, design: .rounded).bold())
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.7)
            
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if showDetail, let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value). \(detail ?? "")")
        .accessibilityIdentifier("insight-\(title)")
    }
}
