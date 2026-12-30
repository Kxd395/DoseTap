import SwiftUI
import DoseCore

// MARK: - Dose Timing Card
struct DoseTimingCard: View {
    let sessionKey: String
    var reviewedEvents: [DoseCore.StoredDoseEvent]? = nil
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @Environment(\.dynamicTypeSize) private var typeSize

    private var row: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout())
    }

    var body: some View {
        let events = reviewedEvents ?? (try? sessionRepo.historySnapshot(sessionDate: sessionKey).events) ?? []
        let doses = NightDoseMeasurements(events)
        let hasDose1Skipped = events.contains { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1Skipped }
        let unknown = doses.first?.hasUnknownOccurrenceTime == true || doses.second?.hasUnknownOccurrenceTime == true
        let interval = doses.exactFirst.flatMap { first in doses.exactSecond.map { $0.timeIntervalSince(first) } }
        VStack(alignment: .leading, spacing: 12) {
            row {
                Label("Dose timing", systemImage: "pills.fill")
                    .font(.headline)
                if !typeSize.isAccessibilitySize { Spacer() }
                statusBadge(doses, skippedFirst: hasDose1Skipped, interval: interval, unknown: unknown)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 8) {
                if hasDose1Skipped {
                    DoseTimeRow(label: "Dose 1", time: nil, icon: "1.circle.fill", skipped: true)
                    DoseTimeRow(label: "Dose 2", time: nil, icon: "2.circle.fill", skipped: true)
                } else {
                    DoseTimeRow(label: "Dose 1", time: doses.exactFirst, icon: "1.circle.fill",
                                report: doses.first)
                    DoseTimeRow(label: "Dose 2", time: doses.exactSecond, icon: "2.circle.fill",
                                skipped: doses.secondSkipped, report: doses.second)
                }

                if let interval, interval.isFinite, interval > 0 {
                    Divider()
                    row {
                        Text("Interval")
                            .foregroundStyle(.secondary)
                        if !typeSize.isAccessibilitySize { Spacer() }
                        Text(formatInterval(interval))
                            .font(.headline)
                            .foregroundStyle(intervalColor(interval))
                    }
                } else if doses.completed && interval == nil {
                    Divider()
                    row {
                        Text("Interval")
                            .foregroundStyle(.secondary)
                        if !typeSize.isAccessibilitySize { Spacer() }
                        Text(unknown ? "Time unknown" : "Approximate time")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
        .shadow(radius: 2)
    }

    private func statusBadge(_ doses: NightDoseMeasurements, skippedFirst: Bool,
                             interval: TimeInterval?, unknown: Bool) -> some View {
        let (text, color): (String, Color) = {
            if skippedFirst {
                return ("No Medication", .orange)
            } else if doses.secondSkipped {
                return ("Skipped", .orange)
            } else if doses.completed {
                if let interval {
                    switch MedicationTiming.classify(elapsedSeconds: interval) {
                    case .inWindow: return ("Within window", .green)
                    case .late: return ("Late", .orange)
                    case .early: return ("Early", .orange)
                    case .invalid: return ("Invalid interval", .red)
                    }
                }
                return (unknown ? "Time unknown" : "Approximate time", .secondary)
            } else if doses.first != nil || doses.second != nil {
                return ("Needs Review", .orange)
            } else {
                return ("Not Started", .gray)
            }
        }()

        return Text(text)
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.2))
            .foregroundColor(color)
            .cornerRadius(8)
    }

    private func formatInterval(_ interval: TimeInterval) -> String {
        let hours = Int(interval) / 3600
        let mins = (Int(interval) % 3600) / 60
        return "\(hours)h \(mins)m"
    }

    private func intervalColor(_ interval: TimeInterval) -> Color {
        let mins = interval / 60
        if MedicationTiming.classify(elapsedSeconds: Double(mins) * 60) == .inWindow { return .green }
        if mins >= 120 { return .orange }
        return .red
    }
}

struct DoseTimeRow: View {
    let label: String
    let time: Date?
    let icon: String
    var skipped: Bool = false
    var report: DoseCore.StoredDoseEvent? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout())
        layout {
            Label {
                Text(label).foregroundStyle(.secondary)
            } icon: {
                Image(systemName: icon).foregroundStyle(skipped ? .orange : Color.accentColor)
            }
            if !typeSize.isAccessibilitySize { Spacer() }
            if skipped {
                Text("Skipped")
                    .foregroundStyle(.orange)
            } else if let report, report.hasNonExactOccurrenceTime {
                Text(report.hasUnknownOccurrenceTime ? "Time unknown" : "Approximate time")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let time = time {
                Text(time, style: .time)
                    .font(.headline)
            } else {
                Text("Not recorded")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sleep Events Card
struct SleepEventsCard: View {
    let sessionKey: String
    @ObservedObject private var sessionRepo = SessionRepository.shared

    private var events: [StoredSleepEvent] {
        sessionRepo.fetchSleepEventsLocal(for: sessionKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("📝 Sleep Events")
                    .font(.headline)
                Spacer()
                Text("\(events.count) events")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if events.isEmpty {
                Text("No events logged for this session")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding()
            } else {
                ForEach(events, id: \.id) { event in
                    SleepEventRow(event: event)
                }
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(radius: 2)
    }
}

struct SleepEventRow: View {
    let event: StoredSleepEvent

    var body: some View {
        HStack {
            Circle()
                .fill(Color(hex: event.colorHex ?? "#888888") ?? .gray)
                .frame(width: 12, height: 12)

            Text(event.eventType.replacingOccurrences(of: "_", with: " ").capitalized)
                .font(.subheadline)

            Spacer()

            Text(event.timestamp, style: .time)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Night Score Card
struct NightScoreCard: View {
    let sessionKey: String
    @ObservedObject private var sessionRepo = SessionRepository.shared

    private var result: NightScoreResult? {
        guard let history = try? sessionRepo.historySnapshot(sessionDate: sessionKey) else { return nil }
        let doses = NightDoseMeasurements(history.events)
        guard doses.first?.hasNonExactOccurrenceTime != true,
              doses.second?.hasNonExactOccurrenceTime != true else { return nil }
        let events = sessionRepo.fetchSleepEventsLocal(for: sessionKey)
        let checkIn = sessionRepo.fetchMorningCheckIn(for: sessionKey)
        let hasLightsOut = events.contains { $0.eventType == "lights_out" }
        let hasWakeFinal = events.contains { $0.eventType == "wake_final" }
        let interval = doses.exactFirst.flatMap { first in
            doses.exactSecond.map { Double(TimeIntervalMath.minutesBetween(start: first, end: $0)) }
        }

        let input = NightScoreInput(
            intervalMinutes: interval,
            dose2Skipped: doses.secondSkipped,
            dose1Taken: doses.first != nil,
            dose2Taken: doses.second != nil,
            checkInCompleted: checkIn != nil,
            lightsOutLogged: hasLightsOut,
            wakeFinalLogged: hasWakeFinal
        )
        return NightScoreCalculator.calculate(input)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("🌙 Night Score")
                    .font(.headline)
                Spacer()
                if let r = result {
                    Text(r.label)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(labelColor(r.label))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(labelColor(r.label).opacity(0.15))
                        .cornerRadius(8)
                }
            }

            if let r = result {
                HStack {
                    Spacer()
                    ZStack {
                        Circle()
                            .stroke(scoreColor(r.score).opacity(0.2), lineWidth: 8)
                            .frame(width: 80, height: 80)
                        Circle()
                            .trim(from: 0, to: Double(r.score) / 100.0)
                            .stroke(scoreColor(r.score), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 80, height: 80)
                        VStack(spacing: 0) {
                            Text("\(r.score)")
                                .font(.title2)
                                .fontWeight(.bold)
                            Text("/ 100")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                }

                VStack(spacing: 6) {
                    componentRow("Interval Accuracy", value: r.components.intervalAccuracy, weight: "40%")
                    componentRow("Dose Completeness", value: r.components.doseCompleteness, weight: "25%")
                    componentRow("Session Logging", value: r.components.sessionCompleteness, weight: "20%")
                    if let sq = r.components.sleepQuality {
                        componentRow("Sleep Quality", value: sq, weight: "15%")
                    } else {
                        HStack {
                            Text("Sleep Quality")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("No data")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            } else {
                Text("Insufficient exact dose data to calculate a score")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding()
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(radius: 2)
    }

    private func componentRow(_ label: String, value: Double, weight: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.gray.opacity(0.15))
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(barColor(value))
                        .frame(width: geo.size.width * value, height: 6)
                }
            }
            .frame(width: 80, height: 6)
            Text("\(Int(value * 100))%")
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
    }

    private func scoreColor(_ score: Int) -> Color {
        switch score {
        case 85...100: return .green
        case 70..<85: return .blue
        case 50..<70: return .orange
        default: return .red
        }
    }

    private func labelColor(_ label: String) -> Color {
        switch label {
        case "Excellent": return .green
        case "Good": return .blue
        case "Fair": return .orange
        default: return .red
        }
    }

    private func barColor(_ value: Double) -> Color {
        switch value {
        case 0.85...1.0: return .green
        case 0.7..<0.85: return .blue
        case 0.5..<0.7: return .orange
        default: return .red
        }
    }
}
