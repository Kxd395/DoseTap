import SwiftUI
import DoseCore

struct SelectedDayView: View {
    let date: Date
    var refreshTrigger: Bool = false
    var onDeleteRequested: (() -> Void)? = nil

    @ObservedObject private var settings = UserSettingsManager.shared
    @StateObject private var healthKit = HealthKitService.shared
    @State private var events: [StoredSleepEvent] = []
    @State private var doseLog: StoredDoseLog?
    @State private var doseEvents: [DoseCore.StoredDoseEvent] = []
    @State private var healthSleepRangeText: String?
    @State private var healthSleepStatusText: String?
    @State private var healthSleepSourceText: String?
    @State private var editingNightDoses = false
    @State private var reminderWarning: String?
    @State private var editingEvent: StoredSleepEvent?
    @State private var eventToDelete: StoredSleepEvent?

    private let sessionRepo = SessionRepository.shared

    private var dose1Event: DoseCore.StoredDoseEvent? {
        doseEvents.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1 }
    }

    private var dose2Event: DoseCore.StoredDoseEvent? {
        doseEvents.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose2 }
    }

    private var hasDose1Skipped: Bool {
        doseEvents.contains { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1Skipped }
    }

    private var hasData: Bool {
        doseLog != nil || hasDose1Skipped || !events.isEmpty
    }

    private struct NapIntervalDisplay: Identifiable {
        let id = UUID()
        let start: Date
        let end: Date?
        let durationMinutes: Int?
    }

    private var napIntervals: [NapIntervalDisplay] {
        let sorted = events.sorted { $0.timestamp < $1.timestamp }
        var intervals: [NapIntervalDisplay] = []
        var pendingStart: Date?

        for event in sorted {
            guard let kind = napEventKind(event.eventType) else { continue }
            if kind == "start" {
                pendingStart = event.timestamp
            } else if kind == "end", let start = pendingStart {
                let minutes = TimeIntervalMath.minutesBetween(start: start, end: event.timestamp)
                intervals.append(NapIntervalDisplay(start: start, end: event.timestamp, durationMinutes: minutes))
                pendingStart = nil
            }
        }

        if let start = pendingStart {
            intervals.append(NapIntervalDisplay(start: start, end: nil, durationMinutes: nil))
        }

        return intervals
    }

    private var sessionDateString: String {
        sessionRepo.sessionDateString(for: eveningAnchorDate(for: date))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(dateTitle)
                    .font(.headline)
                Spacer()
                if hasData {
                    Text("Tap to edit")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if hasData, let onDelete = onDeleteRequested {
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Image(systemName: "trash")
                            .font(.subheadline)
                    }
                    .accessibilityLabel("Delete this night's data")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Apple Health Cross-Check")
                    .font(.subheadline.bold())
                Text("Session key: \(sessionDateString)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let healthSleepRangeText {
                    Text("Sleep range: \(healthSleepRangeText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let healthSleepSourceText {
                    Text(healthSleepSourceText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let healthSleepStatusText {
                    Text(healthSleepStatusText)
                        .font(.caption)
                        .foregroundStyle(healthSleepStatusText.hasPrefix("Matches") ? .green : .orange)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(.secondarySystemBackground))
            )

            if hasData { NightOutcomeButton(sessionDate: sessionDateString) }

            if hasDose1Skipped {
                Button {
                    editingNightDoses = true
                } label: {
                    HStack {
                        Image(systemName: "moon.zzz.fill")
                            .foregroundStyle(.orange)
                        Text("No medication tonight")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("0 g")
                            .foregroundStyle(.secondary)
                        Image(systemName: "pencil")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    }
                    .padding()
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.systemGray6))
                    )
                }
                .buttonStyle(.plain)
            } else if let dose = doseLog {
                let unknownFirst = dose1Event?.hasUnknownOccurrenceTime ?? false
                let unknownSecond = dose2Event?.hasUnknownOccurrenceTime ?? false
                let estimatedFirst = !unknownFirst && (dose1Event?.hasApproximateOccurrence ?? false)
                let estimatedSecond = !unknownSecond && (dose2Event?.hasApproximateOccurrence ?? false)

                if dose.dose2Time == nil && !dose.skipped {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                        Text("Dose 2 not recorded — needs review")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Review") { editingNightDoses = true }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        editingNightDoses = true
                    } label: {
                        HStack {
                            Image(systemName: "1.circle.fill")
                                .foregroundStyle(.green)
                            Text(unknownFirst ? "Dose 1" : (estimatedFirst ? "Dose 1 (estimated)" : "Dose 1"))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(unknownFirst ? "Time unknown" : dose.dose1Time.formatted(date: .omitted, time: .shortened))
                                .foregroundStyle(.secondary)
                            Image(systemName: "pencil")
                                .font(.caption)
                                .foregroundStyle(.blue)
                        }
                    }
                    .buttonStyle(.plain)

                    if let dose2Time = dose.dose2Time {
                        Button {
                            editingNightDoses = true
                        } label: {
                            HStack {
                                Image(systemName: "2.circle.fill")
                                    .foregroundStyle(.green)
                                Text(unknownSecond ? "Dose 2" : (estimatedSecond ? "Dose 2 (estimated)" : "Dose 2"))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(unknownSecond ? "Time unknown" : dose2Time.formatted(date: .omitted, time: .shortened))
                                    .foregroundStyle(.secondary)
                                Image(systemName: "pencil")
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                            }
                        }
                        .buttonStyle(.plain)

                        if !unknownFirst && !unknownSecond {
                            let interval = TimeIntervalMath.minutesBetween(start: dose.dose1Time, end: dose2Time)
                            HStack {
                                Image(systemName: "timer")
                                    .foregroundStyle(.purple)
                                Text(estimatedFirst || estimatedSecond ? "Approximate interval" : "Interval")
                                Spacer()
                                Text(TimeIntervalMath.formatMinutes(interval))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            HStack {
                                Image(systemName: "timer")
                                    .foregroundStyle(.secondary)
                                Text("Interval")
                                Spacer()
                                Text("Time unknown")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if dose.skipped {
                        Button {
                            editingNightDoses = true
                        } label: {
                            HStack {
                                Image(systemName: "2.circle")
                                    .foregroundStyle(.orange)
                                Text("Dose 2")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("Skipped")
                                    .foregroundStyle(.orange)
                                Image(systemName: "pencil")
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(.systemGray6))
                )
            }

            Button {
                editingNightDoses = true
            } label: {
                Label(doseLog == nil && !hasDose1Skipped ? "Add Doses for This Night" : "Edit / Switch Doses", systemImage: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("history-day-edit-doses")

            if doseLog != nil {
                DoseIntervalsCard(doseEvents: doseEvents)
            }

            if !events.isEmpty {
                Text("Events (\(events.count))")
                    .font(.subheadline.bold())
                    .padding(.top, 8)

                ForEach(events, id: \.id) { event in
                    Button {
                        editingEvent = event
                    } label: {
                        HStack {
                            Circle()
                                .fill(Color(hex: event.colorHex ?? "#888888") ?? .gray)
                                .frame(width: 10, height: 10)
                            Text(EventDisplayName.displayName(for: event.eventType))
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(event.timestamp.formatted(date: .omitted, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "pencil")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                    .contextMenu {
                        Button {
                            editingEvent = event
                        } label: {
                            Label("Edit Time", systemImage: "pencil")
                        }
                        if EventType(event.eventType) != .wakeFinal {
                            Button(role: .destructive) {
                                eventToDelete = event
                            } label: {
                                Label("Delete Event", systemImage: "trash")
                            }
                        }
                    }
                }
            } else {
                Text("No events logged")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if !napIntervals.isEmpty {
                Text("Naps")
                    .font(.subheadline.bold())
                    .padding(.top, 8)
                ForEach(napIntervals) { nap in
                    HStack(spacing: 10) {
                        Image(systemName: "bed.double.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(napLabel(for: nap))
                                .font(.subheadline)
                            Text(napDetail(for: nap))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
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
        .onChange(of: date) { _ in loadData() }
        .onChange(of: refreshTrigger) { _ in loadData() }
        .onReceive(sessionRepo.sessionDidChange) { _ in loadData() }
        .onAppear { loadData() }
        .sheet(isPresented: $editingNightDoses) {
            NightDosesEditorSheet(
                sessionDate: sessionDateString,
                surface: "history_editor",
                source: "history_user_review"
            ) { result in
                loadData()
                if case .attentionRequired(let message) = result { reminderWarning = message }
            }
            .nightModePresentation()
        }
        .sheet(item: $editingEvent) { event in
            HistoryRecordsEditor(sessionDate: sessionDateString, initialSleepID: event.id, onCommitted: { loadData() })
                .nightModePresentation()
        }
        .alert("Check your reminders", isPresented: Binding(
            get: { reminderWarning != nil },
            set: { if !$0 { reminderWarning = nil } }
        )) {
            Button("OK") { reminderWarning = nil }
        } message: {
            Text(reminderWarning ?? "")
        }
        .alert("Delete Event?", isPresented: Binding<Bool>(
            get: { eventToDelete != nil },
            set: { if !$0 { eventToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { eventToDelete = nil }
            Button("Delete", role: .destructive) {
                if let event = eventToDelete {
                    sessionRepo.deleteSleepEvent(id: event.id)
                    loadData()
                }
                eventToDelete = nil
            }
        } message: {
            if let event = eventToDelete {
                Text("Delete \"\(EventDisplayName.displayName(for: event.eventType))\" at \(event.timestamp.formatted(date: .omitted, time: .shortened))?")
            }
        }
    }

    private var dateTitle: String {
        AppFormatters.weekdayMedium.string(from: eveningAnchorDate(for: date))
    }

    private func loadData() {
        let sessionDate = sessionDateString
        events = sessionRepo.fetchSleepEvents(for: sessionDate)
        doseLog = sessionRepo.fetchDoseLog(forSession: sessionDate)
        doseEvents = sessionRepo.fetchDoseEvents(forSessionDate: sessionDate)
        loadHealthCrossCheck(for: sessionDate)
    }

    private func loadHealthCrossCheck(for sessionDate: String) {
        healthSleepRangeText = nil
        healthSleepSourceText = nil
        healthSleepStatusText = nil

        Task { @MainActor in
            guard settings.healthKitEnabled else {
                healthSleepStatusText = "Apple Health disabled in Settings."
                return
            }

            await healthKit.syncAuthorizationState()
            guard healthKit.isAuthorized else {
                healthSleepStatusText = "Apple Health access needs review in Settings."
                return
            }

            guard let nightDate = AppFormatters.sessionDate.date(from: sessionDate) else {
                healthSleepStatusText = "Unable to parse session date."
                return
            }

            let queryStart = eveningAnchorDate(for: nightDate, hour: 18)
            guard let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: nightDate) else {
                healthSleepStatusText = "Unable to compute Apple Health query window."
                return
            }
            let queryEnd = eveningAnchorDate(for: nextDay, hour: 12)

            do {
                let segments = try await healthKit.fetchSegmentsForTimeline(from: queryStart, to: queryEnd)
                guard !segments.isEmpty else {
                    healthSleepStatusText = "No Apple Health sleep samples in this night window."
                    return
                }

                let start = segments.map(\.start).min() ?? queryStart
                let end = segments.map(\.end).max() ?? queryEnd
                let formatter = AppFormatters.mediumDateTime
                healthSleepRangeText = "\(formatter.string(from: start)) -> \(formatter.string(from: end))"

                let sourceNames = Set(segments.map(\.source)).sorted()
                if !sourceNames.isEmpty {
                    healthSleepSourceText = "Source: \(sourceNames.joined(separator: ", "))"
                }

                let derivedKey = sessionRepo.sessionDateString(for: start)
                healthSleepStatusText = derivedKey == sessionDate
                    ? "Matches: Health sleep start maps to session \(derivedKey)."
                    : "Mismatch: Health sleep start maps to \(derivedKey), session is \(sessionDate)."
            } catch {
                healthSleepStatusText = "Apple Health error: \(error.localizedDescription)"
            }
        }
    }

    private func napEventKind(_ eventType: String) -> String? {
        let normalized = eventType
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = normalized.replacingOccurrences(of: " ", with: "")
        if normalized == "nap start" || compact == "napstart" { return "start" }
        if normalized == "nap end" || compact == "napend" { return "end" }
        return nil
    }

    private func napLabel(for nap: NapIntervalDisplay) -> String {
        nap.end == nil ? "Nap in progress" : "Nap"
    }

    private func napDetail(for nap: NapIntervalDisplay) -> String {
        let start = nap.start.formatted(date: .omitted, time: .shortened)
        if let end = nap.end {
            let endString = end.formatted(date: .omitted, time: .shortened)
            let duration = nap.durationMinutes.map { TimeIntervalMath.formatMinutes($0) } ?? "-"
            return "\(start) -> \(endString) (\(duration))"
        }
        return "Started at \(start) (no end logged)"
    }
}
