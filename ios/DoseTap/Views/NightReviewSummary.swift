import SwiftUI
import DoseCore

// MARK: - Dose Timing Card
struct DoseTimingCard: View {
    let sessionKey: String
    @ObservedObject private var sessionRepo = SessionRepository.shared

    private var doseLog: StoredDoseLog? {
        sessionRepo.fetchDoseLog(forSession: sessionKey)
    }

    private var doseEvents: [DoseCore.StoredDoseEvent] {
        sessionRepo.fetchDoseEvents(forSessionDate: sessionKey)
    }

    private var hasDose1Skipped: Bool {
        doseEvents.contains { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1Skipped }
    }

    private var dose1UnknownTime: Bool {
        doseEvents.contains { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 && $0.hasUnknownOccurrenceTime }
    }

    private var dose2UnknownTime: Bool {
        doseEvents.contains { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2 && $0.hasUnknownOccurrenceTime }
    }

    private var exactInterval: TimeInterval? {
        guard !dose1UnknownTime, !dose2UnknownTime,
              let first = doseLog?.dose1Time, let second = doseLog?.dose2Time else { return nil }
        return second.timeIntervalSince(first)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("💊 Dose Timing")
                    .font(.headline)
                Spacer()
                statusBadge
            }

            VStack(spacing: 8) {
                if hasDose1Skipped {
                    DoseTimeRow(label: "Dose 1", time: nil, icon: "1.circle.fill", skipped: true)
                    DoseTimeRow(label: "Dose 2", time: nil, icon: "2.circle.fill", skipped: true)
                } else {
                    DoseTimeRow(label: "Dose 1", time: doseLog?.dose1Time, icon: "1.circle.fill", unknownTime: dose1UnknownTime)
                    DoseTimeRow(label: "Dose 2", time: doseLog?.dose2Time, icon: "2.circle.fill", skipped: doseLog?.dose2Skipped ?? false, unknownTime: dose2UnknownTime)
                }

                if let interval = exactInterval, interval.isFinite {
                    Divider()
                    HStack {
                        Text("Interval")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(formatInterval(interval))
                            .font(.headline)
                            .foregroundStyle(intervalColor(interval))
                    }
                } else if doseLog?.dose1Time != nil && doseLog?.dose2Time != nil && (dose1UnknownTime || dose2UnknownTime) {
                    Divider()
                    HStack {
                        Text("Interval")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Time unknown")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(radius: 2)
    }

    private var statusBadge: some View {
        let (text, color): (String, Color) = {
            if hasDose1Skipped {
                return ("No Medication", .orange)
            } else if doseLog?.dose2Skipped == true {
                return ("Skipped", .orange)
            } else if doseLog?.dose2Time != nil {
                if dose1UnknownTime || dose2UnknownTime {
                    return ("Time Unknown", .secondary)
                }
                if let interval = exactInterval {
                    switch MedicationTiming.classify(elapsedSeconds: interval) {
                    case .inWindow: return ("Within window", .green)
                    case .late: return ("Late", .orange)
                    case .early: return ("Early", .orange)
                    case .invalid: return ("Invalid interval", .red)
                    }
                }
                return ("Complete", .green)
            } else if doseLog?.dose1Time != nil {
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
    var unknownTime: Bool = false

    var body: some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(skipped ? .orange : .blue)
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            if skipped {
                Text("Skipped")
                    .foregroundStyle(.orange)
            } else if unknownTime && time != nil {
                Text("Time unknown")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let time = time {
                Text(time, style: .time)
                    .font(.headline)
            } else {
                Text("—")
                    .foregroundStyle(.gray)
            }
        }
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
        let doseLog = sessionRepo.fetchDoseLog(forSession: sessionKey)
        let doseEvents = sessionRepo.fetchDoseEvents(forSessionDate: sessionKey)
        let events = sessionRepo.fetchSleepEventsLocal(for: sessionKey)
        let checkIn = sessionRepo.fetchMorningCheckIn(for: sessionKey)
        let hasLightsOut = events.contains { $0.eventType == "lights_out" }
        let hasWakeFinal = events.contains { $0.eventType == "wake_final" }
        let hasUnknownTime = doseEvents.contains {
            (CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1
             || CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2)
            && $0.hasUnknownOccurrenceTime
        }
        let interval: Double? = hasUnknownTime ? nil : doseLog?.intervalMinutes.map(Double.init)

        let input = NightScoreInput(
            intervalMinutes: interval,
            dose2Skipped: doseLog?.dose2Skipped ?? false,
            dose1Taken: doseLog?.dose1Time != nil,
            dose2Taken: doseLog?.dose2Time != nil,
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
                Text("No dose data to calculate a score")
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
