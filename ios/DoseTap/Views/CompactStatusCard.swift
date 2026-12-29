import SwiftUI
import Combine
import DoseCore

// MARK: - Window Closing Countdown View
/// Shown when the Dose 2 window closes in less than 15 minutes. One countdown,
/// the closing clock time and plain wording. The earlier design showed two
/// countdowns, a "HARD STOP" banner and "TAKE DOSE NOW!", which pushed a
/// rushed decision at night (DOSETAP-93).
struct HardStopCountdownView: View {
    let timeRemaining: TimeInterval
    var closesAt: Date? = nil
    var tint: Color = .red
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 4) {
            if let closesAt {
                Label {
                    Text("Window closes at \(closesAt.formatted(date: .omitted, time: .shortened))")
                        .foregroundColor(.primary)
                } icon: {
                    Image(systemName: "clock.badge.exclamationmark")
                        .foregroundColor(tint)
                }
                .font(.subheadline.weight(.semibold))
            }

            Text(Self.countdownText(timeRemaining))
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .foregroundColor(.primary)
                .monospacedDigit()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: timeRemaining)
                .accessibilityLabel("\(Int(timeRemaining / 60)) minutes left")

            Text(Self.message(for: timeRemaining))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    static func countdownText(_ timeRemaining: TimeInterval) -> String {
        let clamped = max(0, Int(timeRemaining))
        return String(format: "%d:%02d left", clamped / 60, clamped % 60)
    }

    static func message(for timeRemaining: TimeInterval) -> String {
        timeRemaining < 120
            ? "The window is about to close. Record Dose 2 only if you take it now."
            : "Record Dose 2 before the window closes."
    }
}

// MARK: - Compact Status Card (combines status + timer)
struct CompactStatusCard: View {
    @ObservedObject var core: DoseTapCore
    @EnvironmentObject var themeManager: ThemeManager
    @State private var timeRemaining: TimeInterval = 0
    @State private var windowCloseRemaining: TimeInterval = 0
    @State private var lastAnnouncedMinute: Int = -1
    let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    
    private let windowOpenMinutes: TimeInterval = 150
    private let windowCloseMinutes: TimeInterval = 240
    
    var body: some View {
        VStack(spacing: 8) {
            // Status with icon
            HStack(spacing: 8) {
                Image(systemName: statusIcon)
                    .font(.title3)
                    .foregroundColor(statusColor)
                // Status colors (green, orange, yellow) fail contrast as text on a
                // light card, so the title uses the primary label color.
                Text(statusTitle)
                    .font(.headline)
                    .foregroundColor(.primary)
            }
            
            // P0-01: Never fabricate countdown rings or window times from an unknown Dose 1 anchor.
            if core.currentStatus == .dose1TimeUnknown {
                Text(statusDescription)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            // Timer (waiting for window to open)
            else if core.currentStatus == .beforeWindow, core.measurableDose1Time != nil {
                // P3-10: Progress ring countdown
                ZStack {
                    // Background track
                    Circle()
                        .stroke(Color.orange.opacity(0.15), lineWidth: 6)

                    // Filled progress arc
                    Circle()
                        .trim(from: 0, to: windowProgress)
                        .stroke(Color.orange, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 1), value: windowProgress)

                    // Countdown text inside the ring
                    VStack(spacing: 2) {
                        Text(formatTimeRemaining)
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundColor(.primary)
                            .monospacedDigit()
                            .accessibilityLabel(accessibleTimeRemaining)

                        Text("until window")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(width: 140, height: 140)
                .padding(.vertical, 4)

                Text("Window opens at \(formatWindowOpenTime)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            // Hard Stop Countdown (near close - <15 min)
            else if core.currentStatus == .nearClose, core.measurableDose1Time != nil {
                HardStopCountdownView(timeRemaining: windowCloseRemaining, closesAt: windowCloseTime, tint: statusColor)
            }
            else {
                Text(statusDescription)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(themeManager.currentTheme.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .fill(statusColor.opacity(themeManager.currentTheme == .night ? 0.22 : 0.12))
                )
        )
        .padding(.horizontal)
        // Accessibility
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityStatusLabel)
        .accessibilityHint(accessibilityStatusHint)
        .onAppear { updateTimeRemaining() }
        .onReceive(timer) { _ in 
            updateTimeRemaining()
            announceTimeIfNeeded()
        }
    }
    
    private func updateTimeRemaining() {
        guard !core.isDose1TimeUnknown, let dose1 = core.measurableDose1Time else {
            timeRemaining = 0
            windowCloseRemaining = 0
            return
        }
        let windowOpenTime = dose1.addingTimeInterval(windowOpenMinutes * 60)
        let windowCloseTime = dose1.addingTimeInterval(windowCloseMinutes * 60)
        timeRemaining = max(0, windowOpenTime.timeIntervalSince(Date()))
        windowCloseRemaining = max(0, windowCloseTime.timeIntervalSince(Date()))
    }
    
    /// P3-10: Progress toward window open (0.0 → 1.0 as time elapses)
    private var windowProgress: CGFloat {
        let totalWait = windowOpenMinutes * 60  // 150 min in seconds
        guard totalWait > 0 else { return 1.0 }
        return CGFloat(1.0 - (timeRemaining / totalWait))
    }
    
    /// Announce time at key intervals for VoiceOver users
    private func announceTimeIfNeeded() {
        guard let pending = Self.countdownAnnouncement(
            status: core.currentStatus,
            isDose1TimeUnknown: core.isDose1TimeUnknown,
            timeRemaining: timeRemaining,
            lastAnnouncedMinute: lastAnnouncedMinute
        ) else { return }
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: pending.announcement)
            lastAnnouncedMinute = pending.minute
        }
    }

    static func countdownAnnouncement(
        status: DoseStatus,
        isDose1TimeUnknown: Bool,
        timeRemaining: TimeInterval,
        lastAnnouncedMinute: Int
    ) -> (minute: Int, announcement: String)? {
        guard status == .beforeWindow, !isDose1TimeUnknown else { return nil }
        let currentMinute = Int(timeRemaining) / 60
        guard currentMinute != lastAnnouncedMinute else { return nil }
        let announceMinutes = [60, 30, 15, 10, 5, 1]
        guard announceMinutes.contains(currentMinute) else { return nil }
        return (currentMinute, "\(spokenMinutes(currentMinute)) remaining until dose window opens")
    }
    
    private var formatTimeRemaining: String {
        let hours = Int(timeRemaining) / 3600
        let minutes = (Int(timeRemaining) % 3600) / 60
        let seconds = Int(timeRemaining) % 60
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    
    private var accessibleTimeRemaining: String {
        Self.spokenMinutes(Int(timeRemaining / 60)) + " remaining"
    }
    
    private var accessibilityStatusLabel: String {
        Self.accessibilityLabel(
            for: core.currentStatus,
            isSkipped: core.isSkipped,
            hasDose2: core.dose2Time != nil || core.isDose2TimeUnknown,
            isDose2TimeUnknown: core.isDose2TimeUnknown,
            timeRemaining: timeRemaining,
            windowCloseRemaining: windowCloseRemaining,
            target: plannedTargetTime,
            closesAt: windowCloseTime
        )
    }

    private var accessibilityStatusHint: String {
        Self.accessibilityHint(for: core.currentStatus)
    }

    static func accessibilityLabel(
        for status: DoseStatus,
        isSkipped: Bool,
        hasDose2: Bool,
        isDose2TimeUnknown: Bool = false,
        timeRemaining: TimeInterval = 0,
        windowCloseRemaining: TimeInterval = 0,
        target: Date? = nil,
        closesAt: Date? = nil
    ) -> String {
        switch status {
        case .noDose1:
            return "Dose 1 has not been recorded."
        case .dose1TimeUnknown:
            return "Dose 1 time unconfirmed. Dose 2 window timing cannot be calculated until a Dose 1 time is confirmed."
        case .beforeWindow:
            return "Waiting for window. \(spokenMinutes(Int(timeRemaining / 60))) remaining"
        case .active:
            return "Dose window is open. " + openWindowDescription(target: target, closesAt: closesAt)
        case .nearClose:
            let minutes = Int(windowCloseRemaining / 60)
            return "Window closing soon. \(spokenMinutes(minutes)) remaining."
        case .closed:
            return "The planned window ended. The Dose 2 record is unresolved; record what actually happened."
        case .completed:
            if isSkipped && !hasDose2 {
                return "Dose 2 is marked missed. You can correct the record if it was actually taken."
            }
            return isDose2TimeUnknown ? "Dose 2 recorded with an unconfirmed time." : "Dose 2 occurrence recorded."
        case .finalizing:
            return "Finalizing session. Complete your morning check-in."
        }
    }

    static func accessibilityHint(for status: DoseStatus) -> String {
        switch status {
        case .noDose1: return "Use Record Dose 1 to log a dose already taken."
        case .dose1TimeUnknown: return "Use Edit tonight's doses to confirm Dose 1 time or record Dose 2"
        case .beforeWindow: return "Time remaining until the planned Dose 2 window."
        case .active, .nearClose: return "Use Record Dose 2 to log a dose already taken."
        case .closed: return "Complete the unresolved Dose 2 record"
        case .completed, .finalizing: return ""
        }
    }

    private static func spokenMinutes(_ minutes: Int) -> String {
        let isNegative = minutes < 0
        let total = abs(minutes)
        let hours = total / 60
        let mins = total % 60
        let prefix = isNegative ? "minus " : ""
        if hours > 0 {
            if mins > 0 {
                return "\(prefix)\(hours) hours \(mins) minutes"
            }
            return "\(prefix)\(hours) hours"
        }
        return "\(prefix)\(mins) minutes"
    }
    
    private var formatWindowOpenTime: String {
        guard let dose1 = core.measurableDose1Time else { return "" }
        return dose1.addingTimeInterval(windowOpenMinutes * 60).formatted(date: .omitted, time: .shortened)
    }
    
    private var statusIcon: String {
        switch core.currentStatus {
        case .noDose1: return "1.circle"
        case .dose1TimeUnknown: return "questionmark.circle"
        case .beforeWindow: return "clock"
        case .active: return "checkmark.circle"
        case .nearClose: return "exclamationmark.triangle"
        case .closed: return "questionmark.circle"
        case .completed: return "checkmark.seal.fill"
        case .finalizing: return "sunrise.fill"
        }
    }
    
    private var statusTitle: String {
        switch core.currentStatus {
        case .noDose1: return "Dose 1 Not Recorded"
        case .dose1TimeUnknown: return "Dose 1 Time Unconfirmed"
        case .beforeWindow: return "Waiting for Window"
        case .active: return "Window Open"
        case .nearClose: return "Closing Soon"
        case .closed: return "Dose 2 Record Needed"
        case .completed: return "Dose 2 Outcome Recorded"
        case .finalizing: return "Finalizing Session"
        }
    }
    
    private var statusDescription: String {
        switch core.currentStatus {
        case .noDose1: return "Use Record Dose 1 after it has been taken"
        case .dose1TimeUnknown: return "Dose 1 was logged without a time. Use Edit tonight's doses to confirm a time or record Dose 2."
        case .beforeWindow: return "Before the planned Dose 2 window"
        case .active:
            return Self.openWindowDescription(target: plannedTargetTime, closesAt: windowCloseTime)
        case .nearClose: return "Less than \(TimeIntervalMath.formatMinutes(15)) left"
        case .closed: return "Window ended. Record what happened."
        case .completed:
            if core.isSkipped && core.dose2Time == nil && !core.isDose2TimeUnknown {
                return "Marked missed / not taken"
            }
            return core.isDose2TimeUnknown ? "Dose 2 saved (time unknown)" : "Actual occurrence saved ✓"
        case .finalizing: return "Complete morning check-in"
        }
    }
    
    private var statusColor: Color {
        let theme = themeManager.currentTheme
        switch core.currentStatus {
        case .noDose1: return theme == .night ? theme.accentColor : .blue
        case .dose1TimeUnknown: return theme == .night ? theme.warningColor : .orange
        case .beforeWindow: return theme == .night ? theme.warningColor : .orange
        case .active: return theme == .night ? theme.successColor : .green
        case .nearClose: return theme == .night ? theme.errorColor : .red
        case .closed: return theme == .night ? theme.warningColor : .orange
        case .completed: return theme == .night ? Color(red: 0.6, green: 0.3, blue: 0.2) : .purple
        case .finalizing: return theme == .night ? theme.warningColor : .orange
        }
    }

    private var windowCloseTime: Date? {
        core.measurableDose1Time?.addingTimeInterval(windowCloseMinutes * 60)
    }

    /// Alarm target after snoozes when known, else Dose 1 plus tonight's interval.
    private var plannedTargetTime: Date? {
        guard let dose1 = core.measurableDose1Time else { return nil }
        return AlarmService.shared.targetWakeTime
            ?? dose1.addingTimeInterval(Double(SessionRepository.shared.activeDoseTargetMinutes) * 60)
    }

    static func openWindowDescription(target: Date?, closesAt: Date?) -> String {
        let format: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
        switch (target, closesAt) {
        case let (target?, closesAt?):
            return "Target \(format(target)) · closes \(format(closesAt))"
        case let (nil, closesAt?):
            return "Window closes at \(format(closesAt))"
        default:
            return "Record Dose 2 when you take it"
        }
    }
}
