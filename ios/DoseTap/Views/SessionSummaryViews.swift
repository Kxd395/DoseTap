import SwiftUI
import DoseCore

// MARK: - Compact Session Summary (horizontal)
struct CompactSessionSummary: View {
    @ObservedObject var core: DoseTapCore
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @EnvironmentObject var undoState: UndoStateManager
    @State private var showEventsPopover = false
    @State private var doseEvents: [StoredDoseEvent] = []
    @State private var preSleepLog: StoredPreSleepLog?
    
    var body: some View {
        HStack(spacing: 16) {
            CompactSummaryItem(
                icon: "1.circle.fill",
                value: Self.dose1DisplayValue(dose1Time: core.measurableDose1Time, isUnknown: core.isDose1TimeUnknown),
                detail: dose1AmountText,
                label: "Dose 1",
                color: (core.dose1Time != nil || core.isDose1TimeUnknown) ? .green : .gray
            )
            
            Divider()
                .frame(height: 36)
            
            CompactSummaryItem(
                icon: "2.circle.fill",
                value: dose2Value,
                detail: dose2AmountText,
                label: "Dose 2",
                color: dose2Color
            )
            
            Divider()
                .frame(height: 36)
            
            // Tappable Events item - opens sheet/popover
            Button(action: {
                showEventsPopover = true
            }) {
                VStack(spacing: 2) {
                    Image(systemName: "list.bullet")
                        .font(.caption)
                        .foregroundColor(.blue)
                    Text("\(eventLogger.events.count)")
                        .font(.caption.bold())
                    Text("Events")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            
            Divider()
                .frame(height: 36)
            
            CompactSummaryItem(
                icon: "bell.fill",
                value: "\(core.snoozeCount)/3",
                detail: nil,
                label: "Snooze",
                color: core.snoozeCount > 0 ? .orange : .gray
            )
        }
        .padding(.vertical, 12)
        .padding(.horizontal)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.systemGray6))
        )
        .onAppear { loadDoseContext() }
        .onReceive(sessionRepo.sessionDidChange) { _ in
            loadDoseContext()
        }
        .sheet(isPresented: $showEventsPopover) {
            TonightEventsSheet(
                events: eventLogger.events,
                onDelete: { id in
                    if let snapshot = eventLogger.deleteEventReturningSnapshot(id: id) {
                        undoState.register(.deleteEvent(snapshot: snapshot))
                    }
                },
                onEditTime: { id, newTime in
                    eventLogger.updateEventTime(id: id, newTime: newTime)
                },
                onEditNotes: { id, notes in
                    eventLogger.updateEventNotes(id: id, notes: notes)
                },
                onAddEvent: { eventType, color, timestamp in
                    eventLogger.logManualEvent(eventType: eventType, color: color, timestamp: timestamp)
                },
                storedEventLookup: { id in
                    eventLogger.storedEvent(for: id)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .nightModePresentation()
        }
    }
    
    static func dose1DisplayValue(dose1Time: Date?, isUnknown: Bool) -> String {
        if isUnknown { return "Time unknown" }
        return dose1Time?.formatted(date: .omitted, time: .shortened) ?? "–"
    }

    static func dose2DisplayValue(dose2Time: Date?, isUnknown: Bool, isSkipped: Bool) -> String {
        if isUnknown { return "Time unknown" }
        if let time = dose2Time {
            return time.formatted(date: .omitted, time: .shortened)
        }
        if isSkipped { return "Skip" }
        return "–"
    }

    private var dose2Value: String {
        Self.dose2DisplayValue(dose2Time: core.measurableDose2Time, isUnknown: core.isDose2TimeUnknown, isSkipped: core.isSkipped)
    }
    
    private var dose2Color: Color {
        if core.dose2Time != nil || core.isDose2TimeUnknown { return .green }
        if core.isSkipped { return .orange }
        return .gray
    }

    private var dose1AmountText: String? {
        guard core.dose1Time != nil || core.isDose1TimeUnknown else { return nil }
        return plannedAmountText(for: "dose1")
    }

    private var dose2AmountText: String? {
        guard core.dose2Time != nil || core.isDose2TimeUnknown else { return nil }
        return plannedAmountText(for: "dose2")
    }

    private func loadDoseContext() {
        doseEvents = sessionRepo.fetchDoseEventsForActiveSession()
        let sessionKey = sessionRepo.preSleepDisplaySessionKey()
        preSleepLog = sessionRepo.fetchMostRecentPreSleepLog(sessionId: sessionKey)
    }

    private func plannedAmountText(for eventType: String) -> String? {
        if let amount = amountFromMetadata(for: eventType) {
            return "\(amount.formatted(.number.grouping(.automatic))) mg"
        }

        guard let answers = preSleepLog?.answers else { return nil }
        let plannedAmount: Int?
        if eventType == "dose1" {
            if let explicit = answers.plannedDose1Mg {
                plannedAmount = explicit
            } else if let total = answers.resolvedPlannedTotalNightlyMg {
                plannedAmount = Int((Double(total) * answers.resolvedPlannedDoseSplitRatio[0]).rounded())
            } else {
                plannedAmount = nil
            }
        } else {
            if let explicit = answers.plannedDose2Mg {
                plannedAmount = explicit
            } else if let total = answers.resolvedPlannedTotalNightlyMg {
                plannedAmount = Int((Double(total) * answers.resolvedPlannedDoseSplitRatio[1]).rounded())
            } else {
                plannedAmount = nil
            }
        }
        guard let plannedAmount else { return nil }
        return "\(plannedAmount.formatted(.number.grouping(.automatic))) mg"
    }

    private func amountFromMetadata(for eventType: String) -> Int? {
        guard
            let metadata = doseEvents.first(where: { $0.eventType == eventType })?.metadata,
            let data = metadata.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        if let value = json["amount_mg"] as? Int {
            return value
        }
        if let value = json["amount_mg"] as? Double {
            return Int(value.rounded())
        }
        return nil
    }
}

// MARK: - Live Dose Intervals Card
struct LiveDoseIntervalsCard: View {
    @ObservedObject var sessionRepo: SessionRepository
    @State private var doseEvents: [DoseCore.StoredDoseEvent] = []

    var body: some View {
        DoseIntervalsCard(doseEvents: doseEvents)
            .onAppear { load() }
            .onReceive(sessionRepo.sessionDidChange) { _ in load() }
    }

    private func load() {
        doseEvents = sessionRepo.fetchDoseEventsForActiveSession()
    }
}

// MARK: - Dose Intervals Card
struct DoseIntervalsCard: View {
    let doseEvents: [DoseCore.StoredDoseEvent]

    struct DoseIntervalRow: Identifiable, Equatable {
        let id: String
        let fromLabel: String
        let toLabel: String
        let minutes: Int?
        let displayValue: String
    }

    private struct DoseEventDisplayItem: Identifiable {
        let id: String
        let index: Int
        let timestamp: Date
        let hasUnknownTime: Bool
        let isApproximate: Bool
        let isExtra: Bool
        let isLate: Bool
        let isEarly: Bool
    }

    static func intervalRows(for doseEvents: [DoseCore.StoredDoseEvent]) -> [DoseIntervalRow] {
        let filtered = doseEvents.filter { event in
            switch CanonicalDoseEventType(canonicalizing: event.eventType) {
            case .dose1, .dose2, .extraDose:
                return true
            default:
                return false
            }
        }
        func slotRank(_ event: DoseCore.StoredDoseEvent) -> Int {
            switch CanonicalDoseEventType(canonicalizing: event.eventType) {
            case .dose1: return 1
            case .dose2: return 2
            case .extraDose: return 3
            default: return 4
            }
        }
        let sorted = filtered.sorted { lhs, rhs in
            let lRank = slotRank(lhs)
            let rRank = slotRank(rhs)
            if lRank != rRank { return lRank < rRank }
            return lhs.timestamp < rhs.timestamp
        }
        let displays: [DoseEventDisplayItem] = sorted.enumerated().map { index, event in
            let flags = parseDoseMetadata(event.metadata)
            let isExtra = CanonicalDoseEventType(canonicalizing: event.eventType) == .extraDose || (index + 1) >= 3
            return DoseEventDisplayItem(
                id: event.id,
                index: index + 1,
                timestamp: event.timestamp,
                hasUnknownTime: event.hasUnknownOccurrenceTime,
                isApproximate: event.hasApproximateOccurrence,
                isExtra: isExtra,
                isLate: flags.isLate,
                isEarly: flags.isEarly
            )
        }
        guard displays.count >= 2 else { return [] }
        var rows: [DoseIntervalRow] = []
        for idx in 1..<displays.count {
            let from = displays[idx - 1]
            let to = displays[idx]
            let unknown = from.hasUnknownTime || to.hasUnknownTime
            let intervalUnknown = unknown || from.isApproximate || to.isApproximate
            let fromLabel = doseLabel(for: from, allowTimingQualifier: !intervalUnknown)
            let toLabel = doseLabel(for: to, allowTimingQualifier: !intervalUnknown)
            if intervalUnknown {
                rows.append(DoseIntervalRow(
                    id: "\(from.id)->\(to.id)",
                    fromLabel: fromLabel,
                    toLabel: toLabel,
                    minutes: nil,
                    displayValue: unknown ? "Time unknown" : "Approximate time"
                ))
            } else {
                let minutes = TimeIntervalMath.minutesBetween(start: from.timestamp, end: to.timestamp)
                rows.append(DoseIntervalRow(
                    id: "\(from.id)->\(to.id)",
                    fromLabel: fromLabel,
                    toLabel: toLabel,
                    minutes: minutes,
                    displayValue: TimeIntervalMath.formatMinutes(minutes)
                ))
            }
        }
        return rows
    }

    private var intervalDisplays: [DoseIntervalRow] {
        Self.intervalRows(for: doseEvents)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Dose Intervals")
                .font(.headline)

            if intervalDisplays.isEmpty {
                Text("No dose intervals yet")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(intervalDisplays) { interval in
                    HStack(spacing: 8) {
                        Text("\(interval.fromLabel) -> \(interval.toLabel)")
                            .font(.subheadline)
                        Spacer()
                        Text(interval.displayValue)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.systemGray6))
        )
    }

    private static func doseLabel(for dose: DoseEventDisplayItem, allowTimingQualifier: Bool) -> String {
        var label = "Dose \(dose.index)"
        if dose.index == 2, allowTimingQualifier {
            if dose.isLate { label += " (Late)" }
            if dose.isEarly { label += " (Early)" }
        } else if dose.isExtra {
            label += " (Extra)"
        }
        return label
    }

    private static func parseDoseMetadata(_ metadata: String?) -> (isLate: Bool, isEarly: Bool) {
        guard let metadata = metadata,
              let data = metadata.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (false, false)
        }
        let isLate = json["is_late"] as? Bool ?? false
        let isEarly = json["is_early"] as? Bool ?? false
        return (isLate, isEarly)
    }
}

// MARK: - Compact Summary Item
struct CompactSummaryItem: View {
    let icon: String
    let value: String
    let detail: String?
    let label: String
    let color: Color
    
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(color)
            Text(value)
                .font(.caption.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Session Summary Card
struct SessionSummaryCard: View {
    @ObservedObject var core: DoseTapCore
    let eventCount: Int
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @State private var doseEvents: [StoredDoseEvent] = []
    @State private var preSleepLog: StoredPreSleepLog?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tonight's Session")
                .font(.headline)
            
            HStack(spacing: 20) {
                SummaryItem(
                    icon: "1.circle.fill",
                    label: "Dose 1",
                    value: CompactSessionSummary.dose1DisplayValue(dose1Time: core.measurableDose1Time, isUnknown: core.isDose1TimeUnknown),
                    detail: dose1AmountText,
                    color: (core.dose1Time != nil || core.isDose1TimeUnknown) ? .green : .gray
                )
                
                SummaryItem(
                    icon: "2.circle.fill",
                    label: "Dose 2",
                    value: doseValue,
                    detail: dose2AmountText,
                    color: dose2Color
                )
                
                SummaryItem(
                    icon: "list.bullet",
                    label: "Events",
                    value: "\(eventCount)",
                    detail: nil,
                    color: .blue
                )
                
                SummaryItem(
                    icon: "bell.fill",
                    label: "Snoozes",
                    value: "\(core.snoozeCount)/3",
                    detail: nil,
                    color: core.snoozeCount > 0 ? .orange : .gray
                )
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemGray6))
        )
        .onAppear { loadDoseContext() }
        .onReceive(sessionRepo.sessionDidChange) { _ in
            loadDoseContext()
        }
    }
    
    private var doseValue: String {
        if core.isDose2TimeUnknown { return "Time unknown" }
        if let time = core.measurableDose2Time {
            return time.formatted(date: .omitted, time: .shortened)
        }
        if core.isSkipped {
            return "Skipped"
        }
        return "–"
    }
    
    private var dose2Color: Color {
        if core.dose2Time != nil || core.isDose2TimeUnknown { return .green }
        if core.isSkipped { return .orange }
        return .gray
    }

    private var dose1AmountText: String? {
        guard core.dose1Time != nil || core.isDose1TimeUnknown else { return nil }
        return plannedAmountText(for: "dose1")
    }

    private var dose2AmountText: String? {
        guard core.dose2Time != nil || core.isDose2TimeUnknown else { return nil }
        return plannedAmountText(for: "dose2")
    }

    private func loadDoseContext() {
        doseEvents = sessionRepo.fetchDoseEventsForActiveSession()
        let sessionKey = sessionRepo.preSleepDisplaySessionKey()
        preSleepLog = sessionRepo.fetchMostRecentPreSleepLog(sessionId: sessionKey)
    }

    private func plannedAmountText(for eventType: String) -> String? {
        if let amount = amountFromMetadata(for: eventType) {
            return "\(amount.formatted(.number.grouping(.automatic))) mg"
        }

        guard let answers = preSleepLog?.answers else { return nil }
        let plannedAmount: Int?
        if eventType == "dose1" {
            if let explicit = answers.plannedDose1Mg {
                plannedAmount = explicit
            } else if let total = answers.resolvedPlannedTotalNightlyMg {
                plannedAmount = Int((Double(total) * answers.resolvedPlannedDoseSplitRatio[0]).rounded())
            } else {
                plannedAmount = nil
            }
        } else {
            if let explicit = answers.plannedDose2Mg {
                plannedAmount = explicit
            } else if let total = answers.resolvedPlannedTotalNightlyMg {
                plannedAmount = Int((Double(total) * answers.resolvedPlannedDoseSplitRatio[1]).rounded())
            } else {
                plannedAmount = nil
            }
        }
        guard let plannedAmount else { return nil }
        return "\(plannedAmount.formatted(.number.grouping(.automatic))) mg"
    }

    private func amountFromMetadata(for eventType: String) -> Int? {
        guard
            let metadata = doseEvents.first(where: { $0.eventType == eventType })?.metadata,
            let data = metadata.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        if let value = json["amount_mg"] as? Int {
            return value
        }
        if let value = json["amount_mg"] as? Double {
            return Int(value.rounded())
        }
        return nil
    }
}

// MARK: - Summary Item
struct SummaryItem: View {
    let icon: String
    let label: String
    let value: String
    let detail: String?
    let color: Color
    
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(color)
            Text(value)
                .font(.subheadline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
