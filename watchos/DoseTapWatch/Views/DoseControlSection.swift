import SwiftUI
import DoseCore

/// Nighttime Dose controls separated from the Bathroom tile by a 16 pt gap and section label.
/// Visually distinct filled buttons; every medication action opens an explicit confirmation view.
struct DoseControlSection: View {
    let presentation: WatchNightPresentation
    let model: WatchNightModel

    private var deepNight: Bool { presentation.isDeepNight }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Dose")
                    .font(.footnote.bold())
                    .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                Rectangle()
                    .fill(WatchNightTheme.outline)
                    .frame(height: 1)
            }
            .accessibilityAddTraits(.isHeader)

            primaryDoseArea

            if presentation.showSkipButtonInUI || showSnoozeControl {
                secondaryControls
            }
        }
    }

    private var showSnoozeControl: Bool {
        if case .hidden = presentation.snoozeControl { return false }
        return true
    }

    @ViewBuilder
    private var primaryDoseArea: some View {
        switch presentation.doseControl {
        case .dose1Available:
            Button {
                model.clearLiveCommandState()
                model.presentedSheet = .dose1Confirm
            } label: {
                Text("Dose 1…")
                    .font(.body.bold())
                    .foregroundStyle(WatchNightTheme.doseText)
                    .frame(maxWidth: .infinity, minHeight: WatchNightTheme.doseButtonMinHeight)
                    .background(
                        RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                            .fill(deepNight ? WatchNightTheme.bg : WatchNightTheme.doseFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                            .stroke(WatchNightTheme.doseFill, lineWidth: deepNight ? 2 : 0)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Record Dose 1")
            .accessibilityHint("Opens a confirmation. Nothing is recorded until you confirm.")

        case .blockedByPriorReview(let reason):
            PhoneHandoffView(reason: reason, deepNight: deepNight)

        case .waitingBeforeWindow:
            Text("Early Dose 2 needs your iPhone.")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                        .fill(deepNight ? WatchNightTheme.bg : WatchNightTheme.surface)
                )

        case .dose2Available(_, _, let isNearClose):
            let fillColor = isNearClose ? WatchNightTheme.phaseClosing : WatchNightTheme.doseFill
            Button {
                model.clearLiveCommandState()
                model.presentedSheet = .dose2Confirm
            } label: {
                Text("Record Dose 2…")
                    .font(.body.bold())
                    .foregroundStyle(WatchNightTheme.doseText)
                    .frame(maxWidth: .infinity, minHeight: WatchNightTheme.doseButtonMinHeight)
                    .background(
                        RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                            .fill(deepNight ? WatchNightTheme.bg : fillColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                            .stroke(fillColor, lineWidth: deepNight ? 2 : 0)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Record Dose 2")
            .accessibilityHint("Opens a confirmation. Nothing is recorded until you confirm.")

        case .requiresPhone(let reason, let closedAt, _):
            if reason == .expiredWindowResolution {
                Text("Record the actual time on iPhone.")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                            .fill(deepNight ? WatchNightTheme.bg : WatchNightTheme.surface)
                    )
            } else {
                PhoneHandoffView(reason: reason, closesAt: closedAt, deepNight: deepNight)
            }

        case .completedTaken:
            Text("Extra doses: iPhone only.")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .completedSkipped, .completedCheckIn:
            EmptyView()

        case .finalizing:
            Text("Finish morning check-in on iPhone.")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                .fixedSize(horizontal: false, vertical: true)

        case .checkingPhone:
            HStack(spacing: 8) {
                ProgressView()
                    .tint(WatchNightTheme.phaseOpen)
                Text("Checking iPhone…")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                    .fill(WatchNightTheme.surface)
            )

        case .phoneRequired(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                        .fill(deepNight ? WatchNightTheme.bg : WatchNightTheme.surface)
                )
        }
    }

    @ViewBuilder
    private var secondaryControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .disabled(let reason) = presentation.snoozeControl {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    snoozeButton
                    skipButton
                }
                VStack(spacing: 8) {
                    snoozeButton
                    skipButton
                }
            }
        }
    }

    @ViewBuilder
    private var snoozeButton: some View {
        if case .enabled(let minutes) = presentation.snoozeControl {
            Button {
                model.submitSnooze()
            } label: {
                Text("Snooze \(minutes)m")
                    .font(.footnote.bold())
                    .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                    .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(WatchNightTheme.surfaceRaised)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(WatchNightTheme.outline, lineWidth: 1.5)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Snooze \(minutes) minutes")
            .accessibilityHint("Delays tonight's Dose 2 alarm by \(minutes) minutes.")
        }
    }

    @ViewBuilder
    private var skipButton: some View {
        if presentation.showSkipButtonInUI,
           case .enabled(let label, let isClosedPhase) = presentation.skipControl {
            Button {
                model.clearLiveCommandState()
                model.presentedSheet = .skipConfirm(isClosedPhase: isClosedPhase)
            } label: {
                Text(label)
                    .font(.footnote.bold())
                    .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                    .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(WatchNightTheme.surfaceRaised)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(WatchNightTheme.phaseUnresolved, lineWidth: 1.5)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isClosedPhase ? "Mark Dose 2 not taken" : "Skip Dose 2")
            .accessibilityHint("Opens a confirmation. Nothing is recorded until you confirm.")
        }
    }
}
