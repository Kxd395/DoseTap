import SwiftUI

// MARK: - Quick Event Panel (Compact)
struct QuickEventPanel: View {
    @ObservedObject var eventLogger: EventLogger
    @ObservedObject var settings = UserSettingsManager.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // Show every button Settings allows; the two limits must not drift apart.
    private var quickEvents: [(name: String, icon: String, color: Color)] {
        let all = settings.quickLogButtons.map { ($0.name, $0.icon, $0.color) }
        return Array(all.prefix(UserSettingsManager.maxQuickLogButtons))
    }

    private var columnsForCount: Int {
        Self.columns(forCount: quickEvents.count, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    /// Dynamic grid layout based on icon count:
    /// - 9 icons = 3x3
    /// - 10 icons = 5x2
    /// - 12 icons = 4x3
    /// - 13-15 icons = 5x3
    /// - 16 icons = 4x4
    /// Accessibility text sizes use at most 3 columns so labels stay readable.
    static func columns(forCount count: Int, isAccessibilitySize: Bool) -> Int {
        let standard: Int
        switch count {
        case ...0: standard = 1
        case 1...3: standard = count  // Single row
        case 4: standard = 4          // 4x1
        case 5: standard = 5          // 5x1
        case 6: standard = 3          // 3x2
        case 7...8: standard = 4      // 4x2
        case 9: standard = 3          // 3x3
        case 10: standard = 5         // 5x2
        case 11...12: standard = 4    // 4x3
        case 13...15: standard = 5    // 5x3
        default: standard = 4         // 4x4 for 16
        }
        return isAccessibilitySize ? min(3, standard) : standard
    }
    
    // Split into rows based on dynamic column count
    private var eventRows: [[(name: String, icon: String, color: Color)]] {
        let cols = columnsForCount
        var rows: [[(name: String, icon: String, color: Color)]] = []
        var currentRow: [(name: String, icon: String, color: Color)] = []
        
        for (index, event) in quickEvents.enumerated() {
            currentRow.append(event)
            if currentRow.count == cols || index == quickEvents.count - 1 {
                rows.append(currentRow)
                currentRow = []
            }
        }
        return rows
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Quick Log")
                    .font(.caption.bold())
                Spacer()
                if !eventLogger.events.isEmpty {
                    Text("\(eventLogger.events.count) tonight")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            
            if quickEvents.isEmpty {
                emptyState
            } else {
                // Display rows with dynamic column count
                ForEach(0..<eventRows.count, id: \.self) { rowIndex in
                    HStack(spacing: 4) {
                        ForEach(eventRows[rowIndex], id: \.name) { event in
                            quickButton(for: event)
                        }
                        // Fill remaining space if row is incomplete
                        let cols = columnsForCount
                        if eventRows[rowIndex].count < cols {
                            ForEach(0..<(cols - eventRows[rowIndex].count), id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemGray6))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityPanelLabel)
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "slider.horizontal.3")
                .font(.title3)
                .foregroundColor(.secondary)
            Text("No Quick Log buttons enabled")
                .font(.caption)
                .foregroundColor(.secondary)
            Text("Add them in Settings → Quick Log")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("No Quick Log buttons enabled. Add them in Settings, Quick Log.")
    }

    private var accessibilityPanelLabel: String {
        let count = eventLogger.events.count
        let suffix: String
        switch count {
        case 0: suffix = "No events logged tonight."
        case 1: suffix = "1 event logged tonight."
        default: suffix = "\(count) events logged tonight."
        }
        return "Quick Log panel. \(suffix)"
    }
    
    @ViewBuilder
    private func quickButton(for event: (name: String, icon: String, color: Color)) -> some View {
        let cooldown = settings.cooldown(for: event.name)
        CompactQuickButton(
            name: event.name,
            icon: event.icon,
            color: event.color,
            cooldownSeconds: cooldown,
            cooldownEnd: eventLogger.cooldownEnd(for: event.name),
            lastLogTime: eventLogger.lastEventTime(for: event.name),
            onTap: {
                eventLogger.logEvent(name: event.name, color: event.color, cooldownSeconds: cooldown)
            }
        )
    }
}

// MARK: - Compact Quick Event Button
struct CompactQuickButton: View {
    let name: String
    let icon: String
    let color: Color
    let cooldownSeconds: TimeInterval
    let cooldownEnd: Date?
    let lastLogTime: Date?
    let onTap: () -> Void
    
    var body: some View {
        QuickLogCooldownButton(name: name, cooldownEnd: cooldownEnd, cooldownDuration: cooldownSeconds, onTap: onTap) { isOnCooldown, progress, waitLabel in
            VStack(spacing: 2) {
                ZStack {
                    Circle()
                        .fill(color.opacity(isOnCooldown ? 0.2 : 0.15))
                        .frame(width: 44, height: 44)  // Minimum 44pt tap target
                    
                    if isOnCooldown {
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(color.opacity(0.5), lineWidth: 2)
                            .frame(width: 44, height: 44)
                            .rotationEffect(.degrees(-90))
                    }
                    
                    Image(systemName: icon)
                        .font(.caption)
                        .foregroundColor(isOnCooldown ? color.opacity(0.4) : color)
                }
                
                // Text styles scale with Dynamic Type; fixed 8-9pt text did not.
                Text(name)
                    .font(.caption2)
                    .foregroundColor(isOnCooldown ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                // P3-4: "time since" badge
                if let badge = waitLabel ?? EventLogger.relativeBadge(since: lastLogTime) {
                    Text(badge)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(waitLabel == nil ? color.opacity(0.7) : .primary)
                        .lineLimit(1)
                } else {
                    // Invisible spacer to maintain consistent layout
                    Text(" ")
                        .font(.caption2)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// One clock drives both the duplicate-tap wait and the button's enabled state.
/// No medication window or alarm state participates in quick-log eligibility.
struct QuickLogCooldownButton<Label: View>: View {
    let name: String
    let cooldownEnd: Date?
    let cooldownDuration: TimeInterval
    let onTap: () -> Void
    let label: (Bool, CGFloat, String?) -> Label

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, cooldownEnd?.timeIntervalSince(context.date) ?? 0)
            let isOnCooldown = remaining > 0
            let progress = cooldownDuration > 0
                ? CGFloat(max(0, min(1, 1 - remaining / cooldownDuration))) : 1
            let waitLabel = isOnCooldown ? "Wait \(Int(ceil(remaining)))s" : nil
            Button(action: onTap) {
                label(isOnCooldown, progress, waitLabel)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .disabled(isOnCooldown)
            .accessibilityLabel("\(name) event button")
            .accessibilityValue(waitLabel ?? "Ready")
            .accessibilityHint(isOnCooldown
                ? "Recently logged. Available again after this wait."
                : "Double tap to log \(name) event")
        }
    }
}

// MARK: - Wake Up & End Session Button
struct WakeUpButton: View {
    @ObservedObject var eventLogger: EventLogger
    @Binding var showMorningCheckIn: Bool
    @ObservedObject var settings = UserSettingsManager.shared
    private let sessionRepo = SessionRepository.shared
    @State private var showConfirmation = false
    
    private var hasDoseOrEventContext: Bool {
        sessionRepo.dose1Time != nil || !eventLogger.events.isEmpty
    }

    private var confirmationTitle: String {
        hasDoseOrEventContext ? "End Sleep Session?" : "Start Morning Check-In?"
    }

    private var confirmationMessage: String {
        if hasDoseOrEventContext {
            return "This will log your wake time and open the morning check-in."
        }
        return "No Dose 1 or sleep events are logged yet. Continue if you need to backfill missed doses in the morning check-in."
    }

    private var confirmationButtonTitle: String {
        hasDoseOrEventContext ? "Wake Up & Start Check-In" : "Start Check-In Anyway"
    }
    
    var body: some View {
        let end = eventLogger.cooldownEnd(for: "Wake Up")
        TimelineView(.explicit([Date(), end].compactMap { $0 }.sorted())) { context in
            wakeButton(isOnCooldown: end.map { context.date < $0 } ?? false)
        }
    }

    private func wakeButton(isOnCooldown: Bool) -> some View {
        Button {
            // Show confirmation dialog first
            showConfirmation = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sun.max.fill")
                    .font(.title2)
                    .foregroundColor(.yellow)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wake Up & End Session")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text("Complete your morning check-in")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Spacer()
                
                Image(systemName: "chevron.right")
                    .foregroundColor(.secondary)
            }
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.yellow.opacity(0.15))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.yellow.opacity(0.3), lineWidth: 1)
                    )
            )
        }
        .disabled(isOnCooldown)
        .opacity(isOnCooldown ? 0.5 : 1.0)
        .accessibilityLabel(wakeButtonAccessibilityLabel(isOnCooldown))
        .accessibilityHint(wakeButtonAccessibilityHint(isOnCooldown))
        .accessibilityAddTraits(.isButton)
        .confirmationDialog(
            confirmationTitle,
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button(confirmationButtonTitle) {
                logWakeAndShowCheckIn()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(confirmationMessage)
        }
    }
    
    private func logWakeAndShowCheckIn() {
        guard sessionRepo.setWakeFinalTime(Date()) else { return }
        let sessionId = sessionRepo.activeSessionId, wakeTime = sessionRepo.wakeFinalTime
        let generation = sessionRepo.dataResetGeneration
        Task { @MainActor in
            guard generation == sessionRepo.dataResetGeneration else { return }
            let cleanup = await AlarmService.shared.completeFinalWake(in: sessionRepo, sessionId: sessionId, wakeTime: wakeTime)
            if let warning = cleanup.warning {
                sessionRepo.sleepEventSaveError = "Wake saved. \(warning)"
            }
        }
        // Log the Wake Up event for UI cooldown only (sessionRepo handles persistence)
        eventLogger.logEvent(
            name: "Wake Up",
            color: .yellow,
            cooldownSeconds: EventLogger.finalWakeCooldown,
            persist: false
        )

        
        // Show check-in immediately (slight delay to let confirmation dismiss)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            showMorningCheckIn = true
        }
    }
    
    private func wakeButtonAccessibilityLabel(_ isOnCooldown: Bool) -> String {
        if isOnCooldown {
            return "Wake up and end session, on cooldown"
        }
        return hasDoseOrEventContext
            ? "Wake up and end session. Complete your morning check-in."
            : "Start morning check-in. No dose or events logged yet."
    }

    private func wakeButtonAccessibilityHint(_ isOnCooldown: Bool) -> String {
        if isOnCooldown { return "Wait for cooldown to end before logging another wake-up." }
        return hasDoseOrEventContext
            ? "Double tap to log your wake time and open the morning check-in."
            : "Double tap to start the morning check-in and backfill doses."
    }
}
