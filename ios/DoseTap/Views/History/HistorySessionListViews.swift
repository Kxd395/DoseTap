import SwiftUI
import DoseCore

struct RecentSessionsList: View {
    var refreshTrigger: Bool = false
    @State private var sessions: [SessionSummary] = []

    private let sessionRepo = SessionRepository.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent Sessions")
                .font(.headline)

            if sessions.isEmpty {
                Text("No recent sessions found")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding()
            } else {
                ForEach(sessions, id: \.sessionDate) { session in
                    SessionRow(session: session)
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
        .onAppear { loadSessions() }
        .onChange(of: refreshTrigger) { _ in loadSessions() }
        .onReceive(sessionRepo.sessionDidChange) { _ in loadSessions() }
    }

    private func loadSessions() {
        sessions = sessionRepo.fetchRecentSessions(days: 7)
    }
}

struct SessionRow: View {
    let session: SessionSummary

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.sessionDate)
                    .font(.subheadline.bold())
                HStack(spacing: 8) {
                    if session.dose1Skipped {
                        Label("No med", systemImage: "moon.zzz.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else {
                        if session.dose1Time != nil {
                            Label("D1", systemImage: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                        if session.dose2Time != nil {
                            Label("D2", systemImage: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        } else if session.dose2Skipped {
                            Label("Skipped", systemImage: "forward.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        } else if session.dose1Time != nil {
                            Label("Needs review", systemImage: "exclamationmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    if session.eventCount > 0 {
                        Label("\(session.eventCount)", systemImage: "list.bullet")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                    }
                }
            }
            Spacer()
            if let interval = session.intervalMinutes {
                Text(TimeIntervalMath.formatMinutes(interval))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if session.dose1Time != nil && session.dose2Time != nil && (session.dose1UnknownTime || session.dose2UnknownTime) {
                Text("Time unknown")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}

struct SessionSearchResultRow: View {
    let session: SessionSummary

    private var statusTag: (String, Color) {
        if session.dose1Skipped { return ("No Med", .orange) }
        if session.dose2Skipped { return ("Skipped", .orange) }
        guard let interval = session.intervalMinutes else {
            if session.dose1Time != nil && session.dose2Time != nil {
                return ("Time Unknown", .secondary)
            }
            if session.dose1Time != nil { return ("Needs review", .orange) }
            return ("No Doses", .gray)
        }
        if (150...165).contains(interval) { return ("On Time", .green) }
        if interval > 165 && MedicationTiming.classify(elapsedSeconds: Double(interval) * 60) == .inWindow { return ("In Window", .green) }
        return ("Out of Window", .red)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(session.sessionDate)
                    .font(.subheadline.bold())
                Spacer()
                Text(statusTag.0)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(statusTag.1.opacity(0.2)))
                    .foregroundStyle(statusTag.1)
            }

            HStack(spacing: 12) {
                if let dose1Time = session.dose1Time {
                    Label(session.dose1UnknownTime ? "Time unknown" : dose1Time.formatted(date: .omitted, time: .shortened), systemImage: "1.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                if let dose2Time = session.dose2Time {
                    Label(session.dose2UnknownTime ? "Time unknown" : dose2Time.formatted(date: .omitted, time: .shortened), systemImage: "2.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let interval = session.intervalMinutes {
                    Label(TimeIntervalMath.formatMinutes(interval), systemImage: "timer")
                        .font(.caption)
                        .foregroundStyle(.purple)
                }
            }

            if !session.sleepEvents.isEmpty {
                let eventNames = Array(Set(session.sleepEvents.map(\.eventType))).sorted().prefix(5)
                HStack(spacing: 4) {
                    ForEach(eventNames, id: \.self) { name in
                        Text(name)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(.systemGray5)))
                    }
                    if session.sleepEvents.count > 5 {
                        Text("+\(session.sleepEvents.count - 5)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.systemGray6))
        )
    }
}
