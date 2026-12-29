import SwiftUI

// MARK: - Sleep Plan Summary Card
struct SleepPlanSummaryCard: View {
    let wakeBy: Date
    let recommendedInBed: Date
    let windDown: Date
    let expectedSleepMinutes: Double

    private var timeFormatter: DateFormatter { AppFormatters.shortTime }

    var body: some View {
        // TimelineView drives a re-render every 60 seconds so the card stays live
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let phase = sleepPhase(now: now)
            let liveSleep = liveSleepMinutes(now: now)

            VStack(alignment: .leading, spacing: 10) {
                // Header row
                HStack {
                    Label("Sleep Plan", systemImage: "bed.double.fill")
                        .font(.headline)
                    Spacer()
                    Text("Wake by \(timeFormatter.string(from: wakeBy))")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Divider()

                // Contextual guidance banner
                guidanceBanner(phase: phase, now: now)

                // Metrics row — adapts labels to current phase
                HStack(spacing: 0) {
                    // Left: schedule target or past-bedtime warning
                    VStack(alignment: .leading, spacing: 4) {
                        Text(phase == .pastBedtime ? "Past bedtime" : "In bed by")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if phase == .pastBedtime {
                            let lateMin = Int(now.timeIntervalSince(recommendedInBed) / 60)
                            Text("+\(lateMin)m late")
                                .font(.body.bold())
                                .foregroundColor(.orange)
                        } else {
                            Text(timeFormatter.string(from: recommendedInBed))
                                .font(.body.bold())
                        }
                    }
                    Spacer()

                    // Center: wind down status
                    VStack(alignment: .leading, spacing: 4) {
                        Text(phase == .beforeWindDown ? "Wind down at" : "Wind down")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if phase == .beforeWindDown {
                            Text(timeFormatter.string(from: windDown))
                                .font(.body.bold())
                        } else if phase == .windingDown {
                            Text("Now")
                                .font(.body.bold())
                                .foregroundColor(.yellow)
                        } else {
                            // past bedtime — wind down is moot
                            Text("Passed")
                                .font(.body.bold())
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()

                    // Right: live sleep estimate — always ticks down
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Sleep if in bed now")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(formatSleepDuration(liveSleep))
                            .font(.body.bold())
                            .foregroundColor(sleepColor(liveSleep))
                    }
                }
            }
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.secondarySystemBackground))
            )
        }
    }

    // MARK: - Phase computation

    private enum SleepPhase {
        case beforeWindDown  // now < windDown
        case windingDown     // windDown <= now < recommendedInBed
        case pastBedtime     // now >= recommendedInBed
    }

    private func sleepPhase(now: Date) -> SleepPhase {
        if now < windDown { return .beforeWindDown }
        if now < recommendedInBed { return .windingDown }
        return .pastBedtime
    }

    /// Recompute live sleep minutes from the current clock
    private func liveSleepMinutes(now: Date) -> Double {
        // Same formula as SleepPlanCalculator.expectedSleepIfInBedNow
        // but using the live `now` from TimelineView
        let raw = wakeBy.timeIntervalSince(now) / 60 - 15  // sleepLatency default
        return max(0, raw)
    }

    // MARK: - Guidance banner

    @ViewBuilder
    private func guidanceBanner(phase: SleepPhase, now: Date) -> some View {
        switch phase {
        case .beforeWindDown:
            let minutesUntil = Int(windDown.timeIntervalSince(now) / 60)
            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .foregroundColor(.green)
                Text("Start winding down in \(formatCountdown(minutesUntil))")
                    .font(.subheadline)
                    .foregroundColor(.green)
            }
        case .windingDown:
            let minutesUntilBed = Int(recommendedInBed.timeIntervalSince(now) / 60)
            HStack(spacing: 6) {
                Image(systemName: "moon.stars")
                    .foregroundColor(.yellow)
                Text("Wind-down time — bed in \(formatCountdown(minutesUntilBed))")
                    .font(.subheadline)
                    .foregroundColor(.yellow)
            }
        case .pastBedtime:
            let minutesLate = Int(now.timeIntervalSince(recommendedInBed) / 60)
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                if minutesLate < 60 {
                    Text("You're \(minutesLate)m past your bedtime")
                        .font(.subheadline)
                        .foregroundColor(.orange)
                } else {
                    Text("You're \(formatCountdown(minutesLate)) past your bedtime")
                        .font(.subheadline)
                        .foregroundColor(.orange)
                }
            }
        }
    }

    // MARK: - Helpers

    private func sleepColor(_ minutes: Double) -> Color {
        // Green when on track, yellow when cutting it close, red when critical
        let hours = minutes / 60
        if hours >= 7 { return .green }
        if hours >= 5 { return .primary }
        if hours >= 3 { return .orange }
        return .red
    }

    private func formatCountdown(_ totalMinutes: Int) -> String {
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 && m > 0 { return "\(h)h \(m)m" }
        if h > 0 { return "\(h)h" }
        return "\(m)m"
    }

    private func formatSleepDuration(_ minutes: Double) -> String {
        let total = Int(minutes)
        let h = total / 60
        let m = total % 60
        if h > 0 && m > 0 { return "\(h)h \(m)m" }
        if h > 0 { return "\(h)h" }
        return "\(m)m"
    }
}

// MARK: - Sleep Plan Override Card
struct SleepPlanOverrideCard: View {
    @Binding var overrideEnabled: Bool
    @Binding var overrideWake: Date
    let onUpdate: (Date) -> Void
    let onClear: () -> Void
    let baselineWake: Date?
    
    private var timeFormatter: DateFormatter { AppFormatters.shortTime }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Just for tonight", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Toggle("", isOn: $overrideEnabled)
                    .labelsHidden()
                    .accessibilityLabel("Change wake time just for tonight")
                    .accessibilityIdentifier("preSleepWakeOverride")
                    .onChange(of: overrideEnabled) { newValue in
                        if newValue {
                            onUpdate(overrideWake)
                        } else {
                            onClear()
                        }
                    }
            }
            
            if overrideEnabled {
                DatePicker(
                    "Wake by",
                    selection: $overrideWake,
                    displayedComponents: .hourAndMinute
                )
                .datePickerStyle(.compact)
                .accessibilityIdentifier("preSleepWakeTime")
                .onChange(of: overrideWake) { newValue in
                    onUpdate(newValue)
                }
                
                Button(role: .destructive) {
                    if let baselineWake { overrideWake = baselineWake }
                    overrideEnabled = false
                    onClear()
                } label: {
                    Label("Reset to weekly schedule", systemImage: "arrow.uturn.backward")
                }
                .font(.caption)
                .accessibilityIdentifier("resetPreSleepWakeTime")
            } else if let baselineWake {
                Text("Uses your weekly wake time (\(timeFormatter.string(from: baselineWake)))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text("No required wake time. Enable a one-night time only if you need one.").font(.caption)
            }
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).stroke(Color(.separator)))
    }
}

// MARK: - Pre-Sleep Card
enum PreSleepCardAction: Equatable {
    case start
    case edit(id: String)
}

struct PreSleepCardState: Equatable {
    let logId: String?
    let completionState: String?
    let createdAtUtc: String?
    let localOffsetMinutes: Int?
    
    init(log: StoredPreSleepLog?) {
        logId = log?.id
        completionState = log?.completionState
        createdAtUtc = log?.createdAtUtc
        localOffsetMinutes = log?.localOffsetMinutes
    }
    
    var isLogged: Bool {
        logId != nil
    }
    
    var action: PreSleepCardAction {
        if let logId = logId {
            return .edit(id: logId)
        }
        return .start
    }
}

struct TonightWakeLabel: View {
    let wake: Date?
    let scheduleLoadFailed: Bool

    @ViewBuilder private var wakeValue: some View {
        if let wake {
            Text(wake, style: .time)
        } else {
            Text(scheduleLoadFailed ? "Schedule unavailable" : "No required wake time")
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Label("Wake by", systemImage: "bed.double.fill")
                    .fixedSize()
                Spacer(minLength: 8)
                wakeValue.fixedSize().accessibilityIdentifier("tonightWakeTime")
            }
            VStack(alignment: .leading, spacing: 4) {
                Label("Wake by", systemImage: "bed.double.fill")
                wakeValue.accessibilityIdentifier("tonightWakeTime")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.semibold))
    }
}

struct PreSleepCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let state: PreSleepCardState
    let onAction: (PreSleepCardAction) -> Void
    
    private var titleText: String {
        if state.isLogged {
            return state.completionState == "skipped" ? "Pre-sleep skipped" : "Pre-sleep logged"
        }
        return "Pre-Sleep Check"
    }
    
    private var subtitleText: String {
        if state.isLogged {
            return "At \(timestamp)"
        }
        return "Quick 30-second check-in"
    }
    
    private var iconName: String {
        if state.isLogged {
            return state.completionState == "skipped" ? "minus.circle.fill" : "checkmark.seal.fill"
        }
        return "moon.stars.fill"
    }
    
    private var iconColor: Color {
        if state.isLogged {
            return state.completionState == "skipped" ? .orange : .green
        }
        return .indigo
    }
    
    private var timestamp: String {
        guard let createdAtUtc = state.createdAtUtc else {
            return "unknown"
        }
        guard let date = AppFormatters.iso8601Fractional.date(from: createdAtUtc) else {
            return "unknown"
        }
        // Use shortTime formatter with custom timezone if needed
        if let offset = state.localOffsetMinutes {
            let f = DateFormatter()
            f.timeStyle = .short
            f.timeZone = TimeZone(secondsFromGMT: offset * 60) ?? .current
            return f.string(from: date)
        } else {
            return AppFormatters.shortTime.string(from: date)
        }
    }
    
    private var editLabel: some View {
        Text("Edit")
            .font(.caption.bold())
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
    }

    var body: some View {
        Button {
            onAction(state.action)
        } label: {
            HStack(spacing: 8) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: iconName)
                        .font(.title3)
                        .foregroundColor(iconColor)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.subheadline.bold())
                    Text(subtitleText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if dynamicTypeSize.isAccessibilitySize && state.isLogged {
                        editLabel
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                if !dynamicTypeSize.isAccessibilitySize {
                    if state.isLogged {
                        editLabel
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(state.isLogged ? Color(.secondarySystemBackground) : Color.indigo.opacity(0.1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(
                                state.isLogged ? Color(.separator) : Color.indigo.opacity(0.3),
                                lineWidth: 1
                            )
                    )
            )
            .foregroundColor(state.isLogged ? .primary : .indigo)
        }
        .buttonStyle(.plain)
    }
}

/// Final wake has no scheduling action, even if the usual alarm is disabled
/// or the app is still verifying a restored diary.
private struct FinalWakeAlarmStatusView: View {
    @ObservedObject var service: AlarmService
    @ObservedObject var repository: SessionRepository
    @ObservedObject private var themeManager = ThemeManager.shared
    @State private var retrying = false

    var body: some View {
        if let notice = service.finalWakeCancellationForRetry(in: repository) {
            let theme = themeManager.currentTheme
            VStack(alignment: .leading, spacing: 8) {
                Label("Alarm cancellation not confirmed", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(theme.warningBannerTitleColor)
                Text("Wake saved. The Dose 2 alarm or reminders may still sound.")
                    .font(.footnote)
                    .foregroundStyle(theme.warningBannerBodyColor)
                Button(retrying ? "Checking cancellation…" : "Retry alarm cancellation") {
                    retry(notice)
                }
                .buttonStyle(.bordered)
                .disabled(retrying)
                .accessibilityIdentifier("tonight-retry-final-wake-cancellation")
                .accessibilityHint("Checks this wake and cancels Dose 2 alerts without changing your dose record.")
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(theme.warningBannerBackground, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.warningBannerBorder))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tonight-final-wake-cancellation-warning")
        } else if service.finalWakeCancellationVerified(in: repository) {
            Label("No future Dose 2 alarm for this night.", systemImage: "bell.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Label("Checking Dose 2 alarm cancellation…", systemImage: "clock")
                .font(.footnote)
        }
    }

    private func retry(_ notice: AlarmService.FinalWakeContext) {
        retrying = true
        Task {
            await service.retryFinalWakeCancellation(notice, in: repository)
            retrying = false
        }
    }
}

/// Shared by the restore receipt and Tonight, including startup after an
/// interrupted cleanup. Never offer a generic retry for an unknown deadline.
struct RestoredAlarmStatusView: View {
    @ObservedObject var service: AlarmService
    @ObservedObject var repository: SessionRepository
    var showResult = false
    @State private var busy = false

    var body: some View {
        if service.restorePending || showResult {
            VStack(alignment: .leading, spacing: 8) {
                if repository.finalWakeForDose1 != nil {
                    FinalWakeAlarmStatusView(service: service, repository: repository)
                } else if let review = service.restoreReview {
                    Label("Review Dose 2 reminders", systemImage: "bell.slash")
                        .font(.headline)
                    Text(service.lastSchedulingError ?? "No Dose 2 alarm is set.")
                    let choices = service.availableRestoreIntervals(review)
                    if !choices.isEmpty {
                        Menu("Set a new alarm and reminders") {
                            ForEach(choices, id: \.self) { minutes in
                                let target = review.first.addingTimeInterval(Double(minutes * 60))
                                Button("Set alarm for \(target.formatted(date: .omitted, time: .shortened))") {
                                    choose(review, minutes: minutes)
                                }
                            }
                        }
                        .accessibilityIdentifier("restore-alarm-choose")
                    } else {
                        Text("No future alarm options are available. Check notification settings and the Dose 1 time.")
                    }
                    Button("Keep reminders off for this session") { choose(review, minutes: nil) }
                        .accessibilityIdentifier("restore-alarm-off")
                    retry
                } else if service.restorePending {
                    Label(service.lastSchedulingError ?? "Checking Dose 2 reminders…", systemImage: "exclamationmark.triangle")
                    retry
                } else {
                    if service.alarmScheduled, let target = service.targetWakeTime {
                        Label("Dose 2 alarm verified for \(target.formatted(date: .omitted, time: .shortened))", systemImage: "alarm")
                    }
                    if let error = service.lastSchedulingError {
                        Text(error)
                        retry
                    } else if !service.alarmScheduled {
                        if service.restoreCancellationVerified {
                            Label("Verified that no Dose 2 alarm or reminders remain.", systemImage: "bell.slash")
                        } else {
                            Text("No Dose 2 alarm confirmed. Review Tonight and your notification settings.")
                            if service.targetWakeTime != nil { retry }
                        }
                    }
                }
                if busy { ProgressView("Checking alarm…") }
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            .buttonStyle(.bordered)
            .disabled(busy)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("restore-alarm-status")
        }
    }

    private var retry: some View {
        Button("Retry alarm check") {
            busy = true
            Task {
                await service.reconcileSession(repository, reason: .manualRetry, forceReschedule: true)
                busy = false
            }
        }
    }

    private func choose(_ review: AlarmService.RestoreReview, minutes: Int?) {
        busy = true
        Task {
            await service.resolveRestoredAlarm(review, minutes: minutes, in: repository)
            busy = false
        }
    }
}

// MARK: - Alarm Indicator View
/// Shows scheduled wake alarm time (dose 2 target) when dose 1 has been taken
struct AlarmIndicatorView: View {
    let dose1Time: Date?
    @ObservedObject private var alarmService = AlarmService.shared
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @State private var isRetryingAlarm = false
    
    var body: some View {
        if sessionRepo.finalWakeForDose1 != nil {
            FinalWakeAlarmStatusView(service: alarmService, repository: sessionRepo)
        } else if alarmService.restorePending {
            RestoredAlarmStatusView(service: alarmService, repository: sessionRepo)
        } else if let d1 = dose1Time, sessionRepo.dose2Time == nil, !sessionRepo.dose2Skipped {
            if sessionRepo.isDose1TimeUnknown {
                Label("No Dose 2 alarm — Dose 1 time is unconfirmed. Edit tonight's doses to add a time.", systemImage: "bell.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tonight-alarm-unconfirmed-dose1")
            } else if let session = sessionRepo.activeSessionId, alarmService.dose2RemindersDisabled(sessionId: session) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("No alarm selected for this session", systemImage: "bell.slash")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("tonight-no-alarm")
                    if let error = alarmService.lastSchedulingError {
                        Text(error).font(.caption).foregroundStyle(.red)
                        Button(isRetryingAlarm ? "Retrying…" : "Retry turning off reminders") {
                            isRetryingAlarm = true
                            Task {
                                _ = await alarmService.disableDose2Reminders(sessionId: session, activeSessionId: { sessionRepo.activeSessionId })
                                isRetryingAlarm = false
                            }
                        }.disabled(isRetryingAlarm)
                    }
                }
            } else if sessionRepo.checkInCompleted || sessionRepo.currentContext.phase == .closed {
                Label("No future Dose 2 alarm for this night.", systemImage: "bell.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
            // Use AlarmService's target time if available (accounts for snoozes)
            // Otherwise fall back to calculated time
            let alarmTime = alarmService.targetWakeTime ?? d1.addingTimeInterval(Double(sessionRepo.activeDoseTargetMinutes) * 60)
            let snoozeCount = alarmService.snoozeCount
            
            if alarmService.alarmScheduled {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "alarm.fill")
                        .font(.caption)
                        .foregroundColor(.orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dose 2 alarm: \(formattedTime(alarmTime))")
                            .font(.caption.bold())
                            .foregroundColor(.orange)

                        if snoozeCount > 0 {
                            Text("(+\(snoozeCount * alarmService.snoozeDurationMinutes)m)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        if let schedulingError = alarmService.lastSchedulingError {
                            Text(schedulingError)
                                .font(.caption2)
                                .foregroundColor(.red)
                                .fixedSize(horizontal: false, vertical: true)
                            retryButton.controlSize(.small)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.15))
                .cornerRadius(8)
            } else {
                // A missing Dose 2 alarm is the most important failure on Tonight,
                // so it is a full-width warning instead of a caption (DOSETAP-90).
                // Uses explicit Night Mode semantic tokens so .colorMultiply does not
                // crush contrast on dark-red banners (DOSETAP-116).
                let theme = themeManager.currentTheme
                VStack(alignment: .leading, spacing: 8) {
                    Label("Dose 2 alarm not confirmed", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.bold())
                        .foregroundColor(theme.warningBannerTitleColor)
                    Text("Planned for \(formattedTime(alarmTime)). DoseTap cannot confirm a pending alarm. Retry, or check Settings → Locked-phone alarm setup & test.")
                        .font(.footnote)
                        .foregroundColor(theme.warningBannerBodyColor)
                        .fixedSize(horizontal: false, vertical: true)
                    if let schedulingError = alarmService.lastSchedulingError {
                        Text(schedulingError)
                            .font(.footnote)
                            .foregroundColor(theme == .night ? theme.secondaryText : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    retryButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(theme.warningBannerBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(theme == .night ? Color.clear : Color.red.opacity(0.10))
                        )
                )
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.warningBannerBorder, lineWidth: 1))
                .cornerRadius(10)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("tonight-alarm-not-confirmed")
            }
            }
        }
    }

    private var retryButton: some View {
        Button(isRetryingAlarm ? "Retrying…" : "Retry Alarm") {
            isRetryingAlarm = true
            Task {
                await alarmService.reconcileSession(sessionRepo, reason: .manualRetry, forceReschedule: true)
                isRetryingAlarm = false
            }
        }
        .buttonStyle(.bordered)
        .disabled(isRetryingAlarm)
        .accessibilityHint("Rebuilds and verifies the pending Dose 2 alarm and safety reminders")
    }
    
    private func formattedTime(_ date: Date) -> String {
        AppFormatters.shortTime.string(from: date)
    }
}

// MARK: - Incomplete Session Banner
struct IncompleteSessionBanner: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let sessionDate: String
    let isBlocking: Bool
    let onComplete: () -> Void
    let onDismiss: () -> Void

    private var titleText: String {
        isBlocking ? "Finish previous session" : "Earlier check-in"
    }

    private var bodyText: String {
        isBlocking
            ? "\(formattedDate) must be completed before tonight starts"
            : "\(formattedDate): morning answers not found"
    }
    
    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundColor(.orange)
            
            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(.subheadline.bold())
                Text(bodyText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          HStack(spacing: 4) {
            Button("Finish") {
                onComplete()
            }
            .accessibilityHint("Review the morning check-in for \(formattedDate), not tonight's pre-sleep log.")
            .font(.caption.bold())
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(Capsule().fill(Color.orange))
            
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss previous check-in reminder")
          }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.orange.opacity(0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.orange.opacity(0.3), lineWidth: 1)
                )
        )
        .accessibilityElement(children: .contain)
    }
    
    private var formattedDate: String {
        guard let date = AppFormatters.sessionDate.date(from: sessionDate) else {
            return sessionDate
        }
        return AppFormatters.shortDate.string(from: date)
    }
}

// MARK: - Morning Check-In Compact Card
/// Compact card showing completed morning check-in status with edit capability.
struct MorningCheckInCompactCard: View {
    let checkIn: StoredMorningCheckIn
    let onEdit: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    
    var body: some View {
        Button {
            onEdit()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Label("Morning check-in logged", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 2) }
                    Text("Edit")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Text("Sleep \(AppFormatters.compactRating(checkIn.sleepQuality))/5 · Mood: \(checkIn.mood) · Readiness: \(checkIn.readinessForDay)/5")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.secondarySystemBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color(.separator), lineWidth: 1)
                    )
            )
            .foregroundColor(.primary)
        }
        .buttonStyle(.plain)
    }
}
