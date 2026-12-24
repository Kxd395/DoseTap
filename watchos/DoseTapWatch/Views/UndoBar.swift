import SwiftUI
import DoseCore

struct UndoBar: View {
    let banner: ActiveUndoBanner
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("\(banner.kind.displayName) \(banner.occurredAt.formatted(date: .omitted, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Undo") {
                onUndo()
            }
            .font(.footnote.bold())
            .foregroundStyle(WatchNightTheme.doseText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(WatchNightTheme.doseFill)
            )
            .buttonStyle(.plain)
            .accessibilityLabel("Undo \(banner.kind.displayName)")
            .accessibilityHint("Removes the event you just logged.")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                .fill(WatchNightTheme.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                .stroke(WatchNightTheme.syncWarn, lineWidth: 1)
        )
    }
}
