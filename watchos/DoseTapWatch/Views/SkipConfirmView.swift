import SwiftUI
import DoseCore

struct SkipConfirmView: View {
    let model: WatchNightModel
    let review: WatchMedicationReview
    let isClosedPhase: Bool
    let closesAt: Date?
    let onDismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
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
                    confirmBody
                }
            }
            .navigationTitle(isClosedPhase ? "Mark not taken?" : "Skip Dose 2?")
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

    private var confirmBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(bodyCopy)
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button(role: .destructive) {
                    model.submit(review, payload: .skipDose2(userConfirmed: true))
                } label: {
                    Text(isClosedPhase ? "Mark Not Taken" : "Skip Dose 2 — Not Taken")
                        .font(.body.bold())
                        .multilineTextAlignment(.center)
                        .foregroundStyle(WatchNightTheme.doseText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: WatchNightTheme.doseButtonMinHeight)
                        .background(
                            RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                                .fill(WatchNightTheme.phaseUnresolved)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!isArmed)
                .opacity(isArmed ? 1.0 : 0.5)
                .accessibilityLabel(isClosedPhase ? "Mark Dose 2 not taken" : "Skip Dose 2, not taken")

                Button("Cancel") {
                    model.clearLiveCommandState()
                    onDismiss()
                }
                .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
                .buttonStyle(.bordered)
                .tint(WatchNightTheme.outline)
                .foregroundStyle(WatchNightTheme.textPrimary)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 12)
        }
        .background(WatchNightTheme.bg.ignoresSafeArea())
    }

    private var bodyCopy: String {
        if isClosedPhase {
            if let closesAt {
                return "The window ended at \(closesAt.formatted(date: .omitted, time: .shortened)). If you did take it, record the actual time on iPhone instead."
            }
            return "The window ended. If you did take it, record the actual time on iPhone instead."
        }
        return "This records Dose 2 as skipped — not taken. Tonight's Dose 2 reminders stop."
    }
}
