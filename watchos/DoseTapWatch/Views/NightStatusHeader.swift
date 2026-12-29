import SwiftUI
import DoseCore

/// Scoped header using `TimelineView` so only the status header ticks at 1 Hz
/// in active luminance (and once per minute in Always-On reduced luminance).
struct NightStatusHeader: View {
    let model: WatchNightModel
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if isLuminanceReduced {
            TimelineView(.everyMinute) { timeline in
                headerContent(at: timeline.date, reduced: true)
            }
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                headerContent(at: timeline.date, reduced: false)
            }
        }
    }

    @ViewBuilder
    private func headerContent(at now: Date, reduced: Bool) -> some View {
        let p = model.presentation(at: now)
        let deepNight = p.isDeepNight || reduced
        let phaseColor = WatchNightTheme.phaseColor(for: p.phase, syncState: p.syncState)
        let phaseSymbol = WatchNightTheme.phaseSymbol(for: p.phase, syncState: p.syncState)

        VStack(alignment: .leading, spacing: 4) {
            if !reduced {
                SyncStatusPill(syncState: p.syncState, deepNight: deepNight)
            }

            HStack(spacing: 6) {
                Image(systemName: phaseSymbol)
                    .font(.headline)
                    .foregroundStyle(phaseColor)
                Text(p.phaseTitle)
                    .font(.headline)
                    .foregroundStyle(phaseColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let remaining = p.countdownRemainingSeconds {
                Text(formatCountdown(remaining, phase: p.phase, reduced: reduced))
                    .font(dynamicTypeSize.isAccessibilitySize ? .title3.monospacedDigit().bold() : .title2.monospacedDigit().bold())
                    .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }

            if let detail = detailLine(for: p, at: now, reduced: reduced) {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(voiceOverLabel(for: p, at: now))
    }

    private func formatCountdown(_ seconds: TimeInterval, phase: DoseWindowPhase?, reduced: Bool) -> String {
        let totalSeconds = max(0, Int(ceil(seconds)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60

        if reduced {
            if hours > 0 {
                return "≈\(hours)h \(minutes)m left"
            }
            return "≈\(minutes)m left"
        }

        let suffix = (phase == .active || phase == .nearClose) ? " left" : ""
        if hours > 0 {
            return String(format: "%d:%02d:%02d%@", hours, minutes, secs, suffix)
        }
        return String(format: "%02d:%02d%@", minutes, secs, suffix)
    }

    private func detailLine(for p: WatchNightPresentation, at now: Date, reduced: Bool) -> String? {
        guard let snapshot = model.snapshot else {
            if case .stale(let last) = p.syncState, let last {
                return "Last synced \(last.formatted(date: .omitted, time: .shortened))"
            }
            return nil
        }

        if reduced {
            return "Bathroom tonight: \(p.bathroomTile.tonightCount)"
        }

        if case .cached(let asOf) = p.syncState {
            return "as of \(asOf.formatted(date: .omitted, time: .shortened))"
        }

        if case .stale(let last) = p.syncState {
            if let last {
                return "Last synced \(last.formatted(date: .omitted, time: .shortened))"
            }
            return nil
        }

        switch p.phase {
        case .noDose1:
            return "No dose recorded tonight"
        case .dose1TimeUnknown:
            return "Review on iPhone"
        case .beforeWindow:
            if let opensAt = p.opensAt, let d1 = snapshot.dose1Time {
                return "at \(opensAt.formatted(date: .omitted, time: .shortened)) · Dose 1 \(d1.formatted(date: .omitted, time: .shortened))"
            }
            return nil
        case .active:
            if let closesAt = p.closesAt {
                let closeStr = "Closes \(closesAt.formatted(date: .omitted, time: .shortened))"
                if !snapshot.dose2ReminderEnabled {
                    return "\(closeStr) · No alarm"
                }
                if let alarm = snapshot.scheduledAlarmTime {
                    return "\(closeStr) · Alarm \(alarm.formatted(date: .omitted, time: .shortened))"
                }
                return closeStr
            }
            return nil
        case .nearClose:
            if let closesAt = p.closesAt {
                return "Closes \(closesAt.formatted(date: .omitted, time: .shortened))"
            }
            return nil
        case .closed:
            if let closesAt = p.closesAt {
                let minsAgo = max(1, Int(now.timeIntervalSince(closesAt) / 60))
                return "Window ended \(closesAt.formatted(date: .omitted, time: .shortened)) (\(minsAgo) min ago)"
            }
            return nil
        case .completed:
            if snapshot.checkInCompleted {
                return nil
            }
            if snapshot.dose2Skipped {
                return "Not taken"
            }
            if snapshot.dose2TimeUnknown {
                return "Time unknown"
            }
            if let d2 = snapshot.dose2Time {
                let d2Str = d2.formatted(date: .omitted, time: .shortened)
                if !snapshot.dose1TimeUnknown, let d1 = snapshot.dose1Time {
                    let mins = max(0, Int(d2.timeIntervalSince(d1) / 60))
                    return "\(d2Str) · \(mins / 60)h \(mins % 60)m after Dose 1"
                }
                return d2Str
            }
            if snapshot.dose2Recorded {
                return "Time unknown"
            }
            return nil
        case .finalizing:
            return "Finish morning check-in on iPhone"
        case nil:
            return nil
        }
    }

    /// Minute-granularity VoiceOver announcement so screen readers do not announce every second.
    private func voiceOverLabel(for p: WatchNightPresentation, at now: Date) -> String {
        var parts = [p.phaseTitle]
        if let remaining = p.countdownRemainingSeconds {
            let totalMins = max(0, Int(ceil(remaining / 60)))
            let h = totalMins / 60
            let m = totalMins % 60
            if h > 0 {
                parts.append("\(h) hour \(m) minutes left")
            } else {
                parts.append("\(m) minutes left")
            }
        }
        if let closesAt = p.closesAt, p.phase == .active || p.phase == .nearClose {
            parts.append("Closes at \(closesAt.formatted(date: .omitted, time: .shortened))")
        }
        if let alarm = model.snapshot?.scheduledAlarmTime, p.phase == .active, model.snapshot?.dose2ReminderEnabled == true {
            parts.append("Alarm at \(alarm.formatted(date: .omitted, time: .shortened))")
        }
        return parts.joined(separator: ". ")
    }
}
