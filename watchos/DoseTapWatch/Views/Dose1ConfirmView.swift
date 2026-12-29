import SwiftUI
import DoseCore

struct Dose1ConfirmView: View {
    let model: WatchNightModel
    let review: WatchMedicationReview
    let onDismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var selectedInterval: Int
    @State private var noAlarm: Bool
    @State private var isArmed: Bool = false

    init(model: WatchNightModel, review: WatchMedicationReview, onDismiss: @escaping () -> Void) {
        self.model = model
        self.review = review
        self.onDismiss = onDismiss
        let defaultInterval = review.preferredTarget
        let validDefault = WatchCompanionSchema.validDose1Targets.contains(defaultInterval) ? defaultInterval : 165
        _selectedInterval = State(initialValue: validDefault)
        _noAlarm = State(initialValue: !review.preferredReminderEnabled)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let live = model.live {
                    CommandResultView(
                        state: live,
                        onDone: {
                            model.clearLiveCommandState()
                            onDismiss()
                        },
                        onReviewAgain: {
                            model.clearLiveCommandState()
                            onDismiss()
                        }
                    )
                } else {
                    reviewForm
                }
            }
            .navigationTitle("Review Dose 1")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.live == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            model.clearLiveCommandState()
                            onDismiss()
                        }
                        .foregroundStyle(WatchNightTheme.textSecondary)
                    }
                }
            }
        }
        .interactiveDismissDisabled(true)
        .task {
            if voiceOverEnabled {
                isArmed = true
            } else {
                isArmed = false
                try? await Task.sleep(nanoseconds: WatchNightTheme.confirmArmingDelayNanoseconds)
                guard !Task.isCancelled else { return }
                isArmed = true
            }
        }
    }

    private var reviewForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Confirm only after taking Dose 1. Opening this records nothing.")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Taken: Now")
                        .font(.body.bold())
                        .foregroundStyle(WatchNightTheme.textPrimary)
                    Text("Earlier tonight? Use iPhone.")
                        .font(.footnote)
                        .foregroundStyle(WatchNightTheme.textTertiary)
                }

                Text("Remind me for Dose 2 after")
                    .font(.footnote.bold())
                    .foregroundStyle(WatchNightTheme.textPrimary)
                    .padding(.top, 4)

                TimelineView(.everyMinute) { timeline in
                    VStack(spacing: 6) {
                        ForEach(WatchCompanionSchema.validDose1Targets, id: \.self) { minutes in
                            let selected = !noAlarm && selectedInterval == minutes
                            let alarmTime = timeline.date.addingTimeInterval(Double(minutes) * 60)
                            Button {
                                noAlarm = false
                                selectedInterval = minutes
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? WatchNightTheme.phaseOpen : WatchNightTheme.textTertiary)
                                    Text("\(minutes / 60)h \(String(format: "%02d", minutes % 60))m")
                                        .font(.body)
                                        .foregroundStyle(WatchNightTheme.textPrimary)
                                    Spacer(minLength: 4)
                                    Text("→ \(alarmTime.formatted(date: .omitted, time: .shortened))")
                                        .font(.footnote)
                                        .foregroundStyle(WatchNightTheme.textSecondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(WatchNightTheme.surfaceRaised)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(selected ? WatchNightTheme.phaseOpen : WatchNightTheme.outline, lineWidth: selected ? 2 : 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(minutes / 60) hours \(minutes % 60) minutes, alarm at \(alarmTime.formatted(date: .omitted, time: .shortened))")
                            .accessibilityValue(selected ? "Selected" : "Not selected")
                        }

                        Button {
                            noAlarm = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: noAlarm ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(noAlarm ? WatchNightTheme.phaseOpen : WatchNightTheme.textTertiary)
                                Text("No alarm")
                                    .font(.body)
                                    .foregroundStyle(WatchNightTheme.textPrimary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(WatchNightTheme.surfaceRaised)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(noAlarm ? WatchNightTheme.phaseOpen : WatchNightTheme.outline, lineWidth: noAlarm ? 2 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("No alarm")
                        .accessibilityValue(noAlarm ? "Selected" : "Not selected")
                    }
                }

                Text("Tonight only. This doesn't change your dosing window.")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    let reminder: WatchDose1Reminder = noAlarm ? .noAlarm : .interval(minutes: selectedInterval)
                    model.submit(review, payload: .dose1(reminder: reminder))
                } label: {
                    Text(noAlarm ? "Confirm Dose 1 taken · No alarm" : "Confirm Dose 1 taken & set alarm")
                        .font(.body.bold())
                        .multilineTextAlignment(.center)
                        .foregroundStyle(WatchNightTheme.doseText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: WatchNightTheme.doseButtonMinHeight)
                        .background(
                            RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                                .fill(WatchNightTheme.doseFill)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!isArmed)
                .opacity(isArmed ? 1.0 : 0.5)
                .accessibilityLabel(noAlarm ? "Confirm Dose 1 taken, no alarm" : "Confirm Dose 1 taken and set alarm")
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 12)
        }
        .background(WatchNightTheme.bg.ignoresSafeArea())
    }
}
