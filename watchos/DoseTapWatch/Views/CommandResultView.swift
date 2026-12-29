import SwiftUI
import DoseCore

/// Replaces a confirmation sheet's content once a live medication command is sent.
/// Dismisses only through Done or Review again.
struct CommandResultView: View {
    let state: LiveCommandState
    let onDone: () -> Void
    let onReviewAgain: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch state {
                case .sending:
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(WatchNightTheme.phaseOpen)
                        Text("Saving on iPhone…")
                            .font(.headline)
                            .foregroundStyle(WatchNightTheme.textPrimary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)

                case .unknown:
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Status unknown", systemImage: "questionmark.circle")
                            .font(.headline)
                            .foregroundStyle(WatchNightTheme.syncWarn)
                        Text("Check DoseTap on iPhone before taking or logging anything else.")
                            .font(.footnote)
                            .foregroundStyle(WatchNightTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    doneButton

                case .result(let ack):
                    resultBody(for: ack)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
        .background(WatchNightTheme.bg.ignoresSafeArea())
    }

    @ViewBuilder
    private func resultBody(for ack: WatchCommandAck) -> some View {
        switch ack.outcome {
        case .committed, .alreadyApplied:
            Label(committedTitle(for: ack), systemImage: "checkmark.circle")
                .font(.headline)
                .foregroundStyle(WatchNightTheme.phaseOpen)
            if !ack.message.isEmpty {
                Text(ack.message)
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            doneButton

        case .committedAttention:
            Label(attentionTitle(for: ack), systemImage: "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(WatchNightTheme.syncWarn)
            Text(ack.message.isEmpty ? "The alarm needs attention on iPhone." : ack.message)
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            doneButton

        case .stale(.interruptedReviewOnPhone):
            Label("Status unknown", systemImage: "questionmark.circle")
                .font(.headline)
                .foregroundStyle(WatchNightTheme.syncWarn)
            Text("Check DoseTap on iPhone before taking or logging anything else.")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            doneButton

        case .stale:
            Label("Tonight changed on iPhone", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
                .foregroundStyle(WatchNightTheme.syncWarn)
            Text("Nothing was recorded. Review again.")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let onReviewAgain {
                Button("Review again", action: onReviewAgain)
                    .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
                    .buttonStyle(.borderedProminent)
                    .tint(WatchNightTheme.doseFill)
                    .foregroundStyle(WatchNightTheme.doseText)
            }
            doneButton

        case .needsPhone(let reason):
            PhoneHandoffView(reason: reason, deepNight: false)
            doneButton

        case .retryLater:
            Label("Not saved yet", systemImage: "iphone.slash")
                .font(.headline)
                .foregroundStyle(WatchNightTheme.syncWarn)
            Text(ack.message.isEmpty ? "Unlock your iPhone once, then try again. Nothing was recorded." : ack.message)
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            doneButton

        case .blocked, .failed, .rejected:
            Label("Not saved", systemImage: "exclamationmark.octagon")
                .font(.headline)
                .foregroundStyle(WatchNightTheme.syncFail)
            Text(ack.message.isEmpty ? "Open DoseTap on iPhone and check Tonight before retrying. Nothing was recorded." : ack.message)
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            doneButton
        }
    }

    private var doneButton: some View {
        Button("Done", action: onDone)
            .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
            .buttonStyle(.bordered)
            .tint(WatchNightTheme.outline)
            .foregroundStyle(WatchNightTheme.textPrimary)
    }

    private func committedTitle(for ack: WatchCommandAck) -> String {
        let timeStr = ack.decidedAt.formatted(date: .omitted, time: .shortened)
        switch ack.kind {
        case .confirmDose1: return "Dose 1 recorded · \(timeStr)"
        case .confirmDose2: return "Dose 2 recorded · \(timeStr)"
        case .snooze: return "Snoozed"
        case .skipDose2: return "Dose 2 skipped"
        default: return "Saved"
        }
    }

    private func attentionTitle(for ack: WatchCommandAck) -> String {
        switch ack.kind {
        case .confirmDose1: return "Dose 1 saved. Alarm needs attention."
        case .confirmDose2: return "Dose 2 saved. Reminders need attention."
        case .skipDose2: return "Dose 2 skipped. Reminders need attention."
        default: return "Saved with attention needed."
        }
    }
}
