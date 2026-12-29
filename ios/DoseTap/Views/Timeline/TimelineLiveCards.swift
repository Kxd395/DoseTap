import SwiftUI
import DoseCore

struct LiveNextActionCard: View {
    @ObservedObject var core: DoseTapCore
    let events: [LoggedEvent]
    @ObservedObject private var sessionRepo = SessionRepository.shared

    private var hasLoggedEvents: Bool {
        !events.isEmpty
    }

    private var isFinalizing: Bool {
        sessionRepo.awaitingRolloverMessage != nil
    }

    struct Copy: Equatable {
        let headline: String
        let detail: String
    }

    private var isPreDoseLogging: Bool {
        core.dose1Time == nil && !core.isDose1TimeUnknown && hasLoggedEvents && !isFinalizing
    }

    private var wakeLoggedAt: Date? {
        events.first(where: { EventType($0.name) == .wakeFinal })?.time
    }

    static func copy(
        status: DoseStatus,
        isFinalizing: Bool,
        isPreDoseLogging: Bool,
        wakeLoggedAt: Date?,
        eventCount: Int,
        awaitingRolloverMessage: String?,
        measurableDose1Time: Date?
    ) -> Copy {
        if isFinalizing {
            let detail: String
            if let wakeLoggedAt {
                detail = "Wake logged at \(wakeLoggedAt.formatted(date: .omitted, time: .shortened)). Complete the morning check-in to close the session and reconcile missed doses."
            } else {
                detail = awaitingRolloverMessage ?? "Complete the morning check-in to close the session."
            }
            return Copy(headline: "Next Action: Complete Morning Check-In", detail: detail)
        }
        if isPreDoseLogging {
            let countLabel = eventCount > 0 ? "\(eventCount) logged event\(eventCount == 1 ? "" : "s")" : "pre-dose logging"
            return Copy(
                headline: "Pre-Dose Tracking Active",
                detail: "You already have \(countLabel). Take Dose 1 to unlock dose-window guidance while keeping those events attached to tonight."
            )
        }
        switch status {
        case .noDose1:
            return Copy(
                headline: "Next Action: Take Dose 1",
                detail: "Take Dose 1 when you're ready to begin. Pre-dose events can still be logged before the session formally starts."
            )
        case .dose1TimeUnknown:
            return Copy(
                headline: "Next Action: Review Dose 1 Time",
                detail: "Dose 1 was logged without a confirmed time. Use Edit tonight's doses on Tonight to confirm a time or record Dose 2."
            )
        case .beforeWindow:
            let detail: String
            if let dose1 = measurableDose1Time {
                let windowOpen = dose1.addingTimeInterval(150 * 60)
                detail = "Dose 2 window opens at \(windowOpen.formatted(date: .omitted, time: .shortened))."
            } else {
                detail = "Confirm Dose 1 time in Edit tonight's doses to calculate the Dose 2 window."
            }
            return Copy(headline: "Next Action: Wait for Dose 2 Window", detail: detail)
        case .active, .nearClose:
            let detail: String
            if let dose1 = measurableDose1Time {
                let windowOpen = dose1.addingTimeInterval(150 * 60)
                let windowClose = dose1.addingTimeInterval(240 * 60)
                detail = "Sleep window: \(windowOpen.formatted(date: .omitted, time: .shortened)) - \(windowClose.formatted(date: .omitted, time: .shortened))."
            } else {
                detail = "Confirm Dose 1 time in Edit tonight's doses to calculate the Dose 2 window."
            }
            return Copy(headline: "Next Action: Take Dose 2", detail: detail)
        case .closed:
            let detail: String
            if let dose1 = measurableDose1Time {
                let windowClose = dose1.addingTimeInterval(240 * 60)
                detail = "The planned window ended at \(windowClose.formatted(date: .omitted, time: .shortened)). Record what actually happened."
            } else {
                detail = "The planned window ended. Record what actually happened."
            }
            return Copy(headline: "Next Action: Complete Dose 2 Record", detail: detail)
        case .completed, .finalizing:
            return Copy(headline: "Session Complete", detail: "Review last night for tonight's adjustments.")
        }
    }

    private var resolvedCopy: Copy {
        Self.copy(
            status: core.currentStatus,
            isFinalizing: isFinalizing,
            isPreDoseLogging: isPreDoseLogging,
            wakeLoggedAt: wakeLoggedAt,
            eventCount: events.count,
            awaitingRolloverMessage: sessionRepo.awaitingRolloverMessage,
            measurableDose1Time: core.measurableDose1Time
        )
    }

    private var headline: String { resolvedCopy.headline }
    private var detail: String { resolvedCopy.detail }

    private var accent: Color {
        if isFinalizing {
            return .yellow
        }
        if isPreDoseLogging {
            return .indigo
        }
        switch core.currentStatus {
        case .dose1TimeUnknown:
            return .orange
        case .active:
            return .green
        case .nearClose:
            return .orange
        case .closed:
            return .orange
        case .completed, .finalizing:
            return .blue
        default:
            return .indigo
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(headline)
                .font(.headline)
                .foregroundColor(accent)
            Text(detail)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(accent.opacity(0.12))
        )
    }
}

struct LiveTimelineItem: Identifiable {
    let id: String
    let title: String
    let time: Date?
    let sortTime: Date
    let color: Color
    let isUpcoming: Bool
}

struct TonightTimelineProgressCard: View {
    @ObservedObject var core: DoseTapCore
    let events: [LoggedEvent]
    @ObservedObject private var sessionRepo = SessionRepository.shared

    private var titleText: String {
        if sessionRepo.awaitingRolloverMessage != nil {
            return "Session Timeline"
        }
        if core.dose1Time == nil && !core.isDose1TimeUnknown {
            return "Pre-Dose Timeline"
        }
        return "Tonight Timeline (So Far)"
    }

    private var emptyStateText: String {
        if core.dose1Time == nil && !core.isDose1TimeUnknown {
            return "No events logged yet. Quick log works before Dose 1."
        }
        return "No timeline events yet."
    }

    static func buildItems(
        dose1Time: Date?,
        isDose1TimeUnknown: Bool,
        dose2Time: Date?,
        isDose2TimeUnknown: Bool,
        events: [LoggedEvent],
        now: Date = Date()
    ) -> [LiveTimelineItem] {
        var markers: [LiveTimelineItem] = []

        if isDose1TimeUnknown {
            markers.append(LiveTimelineItem(
                id: "dose1",
                title: "Dose 1 (time unknown)",
                time: nil,
                sortTime: dose1Time ?? .distantPast,
                color: .orange,
                isUpcoming: false
            ))
        } else if let dose1 = dose1Time {
            markers.append(LiveTimelineItem(
                id: "dose1",
                title: "Dose 1",
                time: dose1,
                sortTime: dose1,
                color: .blue,
                isUpcoming: false
            ))

            let windowOpen = dose1.addingTimeInterval(150 * 60)
            let windowClose = dose1.addingTimeInterval(240 * 60)
            markers.append(LiveTimelineItem(
                id: "window_open",
                title: "Window Opens",
                time: windowOpen,
                sortTime: windowOpen,
                color: .orange,
                isUpcoming: windowOpen > now
            ))
            markers.append(LiveTimelineItem(
                id: "window_close",
                title: "Window Closes",
                time: windowClose,
                sortTime: windowClose,
                color: .red,
                isUpcoming: windowClose > now
            ))
        }

        if isDose2TimeUnknown {
            markers.append(LiveTimelineItem(
                id: "dose2",
                title: "Dose 2 (time unknown)",
                time: nil,
                sortTime: dose2Time ?? .distantFuture,
                color: .green,
                isUpcoming: false
            ))
        } else if let dose2 = dose2Time {
            markers.append(LiveTimelineItem(
                id: "dose2",
                title: "Dose 2",
                time: dose2,
                sortTime: dose2,
                color: .green,
                isUpcoming: false
            ))
        }

        for event in events {
            markers.append(LiveTimelineItem(
                id: event.id.uuidString,
                title: EventDisplayName.displayName(for: event.name),
                time: event.time,
                sortTime: event.time,
                color: event.color,
                isUpcoming: false
            ))
        }

        return markers.sorted(by: { $0.sortTime < $1.sortTime })
    }

    private var items: [LiveTimelineItem] {
        Self.buildItems(
            dose1Time: core.dose1Time,
            isDose1TimeUnknown: core.isDose1TimeUnknown,
            dose2Time: core.dose2Time,
            isDose2TimeUnknown: core.isDose2TimeUnknown,
            events: events
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(titleText)
                .font(.headline)

            if items.isEmpty {
                Text(emptyStateText)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(item.color.opacity(item.isUpcoming ? 0.45 : 1))
                            .frame(width: 10, height: 10)
                        Text(item.title)
                            .font(.subheadline)
                        Spacer()
                        Text(item.time.map { $0.formatted(date: .omitted, time: .shortened) } ?? "Time unknown")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if item.isUpcoming {
                            Text("Up next")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }
}

struct LiveEventsPreviewCard: View {
    let events: [LoggedEvent]
    let onViewAll: () -> Void

    private var duplicateGroups: [LoggedEventDuplicateGroup] {
        buildLoggedEventDuplicateGroups(events: events)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tonight's Events")
                    .font(.headline)
                Spacer()
                Button("View All") {
                    onViewAll()
                }
                .font(.caption)
                .foregroundColor(.blue)
            }

            if !duplicateGroups.isEmpty {
                ForEach(duplicateGroups) { group in
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text("Possible duplicate: \(group.displayName) (\(group.events.count))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if events.isEmpty {
                Text("No events logged tonight")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(events.sorted(by: { $0.time > $1.time }).prefix(6)) { event in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(event.color)
                            .frame(width: 10, height: 10)
                        Text(EventDisplayName.displayName(for: event.name))
                            .font(.subheadline)
                        Spacer()
                        Text(event.time.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
    }
}

struct LoggedEventDuplicateGroup: Identifiable {
    let id: String
    let displayName: String
    let events: [LoggedEvent]
}

func buildLoggedEventDuplicateGroups(events: [LoggedEvent], threshold: TimeInterval = 30 * 60) -> [LoggedEventDuplicateGroup] {
    let grouped = Dictionary(grouping: events.sorted(by: { $0.time < $1.time })) {
        normalizeLoggedEventName($0.name)
    }
    var duplicates: [LoggedEventDuplicateGroup] = []

    for (normalizedName, group) in grouped {
        let clusters = clusterEventsByTime(events: group, threshold: threshold)
        for cluster in clusters where cluster.count > 1 {
            duplicates.append(
                LoggedEventDuplicateGroup(
                    id: "\(normalizedName)-\(cluster.first?.id.uuidString ?? UUID().uuidString)",
                    displayName: EventDisplayName.displayName(for: normalizedName),
                    events: cluster
                )
            )
        }
    }

    return duplicates.sorted(by: {
        ($0.events.first?.time ?? .distantPast) > ($1.events.first?.time ?? .distantPast)
    })
}

func clusterEventsByTime(events: [LoggedEvent], threshold: TimeInterval) -> [[LoggedEvent]] {
    var clusters: [[LoggedEvent]] = []
    var current: [LoggedEvent] = []

    for event in events.sorted(by: { $0.time < $1.time }) {
        guard let last = current.last else {
            current = [event]
            continue
        }
        if event.time.timeIntervalSince(last.time) <= threshold {
            current.append(event)
        } else {
            clusters.append(current)
            current = [event]
        }
    }

    if !current.isEmpty {
        clusters.append(current)
    }
    return clusters
}

func normalizeLoggedEventName(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .replacingOccurrences(of: " ", with: "_")
}
