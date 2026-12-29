import SwiftUI
import DoseCore

struct Dose2ConfirmView: View {
    let model: WatchNightModel
    let review: WatchMedicationReview
    let onDismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var wakeMethod: Dose2WakeKind = .unknown
    @State private var isArmed: Bool = false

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
                    confirmForm
                }
            }
            .navigationTitle("Confirm Dose 2")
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

    private var confirmForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Have you taken Dose 2?")
                    .font(.headline)
                    .foregroundStyle(WatchNightTheme.textPrimary)

                Text("Confirm only if you've already taken it. Stopping an alarm doesn't record a dose.")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("How did you wake? (optional)")
                    .font(.footnote.bold())
                    .foregroundStyle(WatchNightTheme.textPrimary)
                    .padding(.top, 4)

                wakeChoiceButton(title: "Woke naturally", option: .natural)
                wakeChoiceButton(title: "Woke to an alarm", option: .alarm)

                Button {
                    model.submit(review, payload: .dose2(wakeMethod: wakeMethod))
                } label: {
                    Text("Yes — Record Dose 2 Now")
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
                .accessibilityLabel("Yes, record Dose 2 now.")

                Text("Earlier time, early or extra dose: use iPhone.")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 12)
        }
        .background(WatchNightTheme.bg.ignoresSafeArea())
    }

    private func wakeChoiceButton(title: String, option: Dose2WakeKind) -> some View {
        let selected = wakeMethod == option
        return Button {
            wakeMethod = selected ? .unknown : option
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(selected ? WatchNightTheme.phaseOpen : WatchNightTheme.textTertiary)
                Text(title)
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
                    .stroke(selected ? WatchNightTheme.phaseOpen : WatchNightTheme.outline, lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "Selected" : "Not selected")
    }
}
