import SwiftUI
import DoseCore

/// Primary one-tap Bathroom quick-log control.
/// Fixed text lines prevent any vertical layout shift when status transitions,
/// keeping the Dose section below at a stable position for groggy nighttime use.
struct BathroomQuickLogTile: View {
    let model: WatchNightModel
    let deepNight: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let p = model.presentation(at: timeline.date)
            let tile = p.bathroomTile
            let cooldownSeconds = model.snapshot?.bathroomCooldownSeconds ?? WatchSleepEventKind.bathroom.defaultCooldownSeconds

            Button {
                model.logSleepEvent(.bathroom, now: timeline.date)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: WatchSleepEventKind.bathroom.iconName)
                            .font(.body.bold())
                            .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                        Text("Log Bathroom")
                            .font(.body.bold())
                            .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                        Spacer(minLength: 0)
                    }

                    Text(countLine(tile: tile))
                        .font(.footnote)
                        .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                        .lineLimit(1)

                    statusLine(tile: tile, totalCooldown: cooldownSeconds)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: WatchNightTheme.tileMinHeight, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                        .fill(deepNight ? WatchNightTheme.bg : WatchNightTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                        .stroke(strokeColor(for: tile.badge), lineWidth: 2)
                )
            }
            .buttonStyle(.plain)
            .opacity(tile.isInteractive ? 1.0 : 0.72)
            .animation(reduceMotion ? .none : .easeInOut(duration: 0.15), value: tile.badge)
            .accessibilityLabel("Log bathroom")
            .accessibilityValue(accessibilityValue(for: tile))
            .accessibilityHint("Records a bathroom visit now. Doesn't affect doses.")
        }
    }

    private func countLine(tile: WatchBathroomTileState) -> String {
        if let last = tile.lastBathroomTime {
            return "Tonight: \(tile.tonightCount) · last \(last.formatted(date: .omitted, time: .shortened))"
        }
        return "Tonight: \(tile.tonightCount)"
    }

    @ViewBuilder
    private func statusLine(tile: WatchBathroomTileState, totalCooldown: Int) -> some View {
        switch tile.badge {
        case .cooldown(let remaining):
            if reduceMotion || totalCooldown <= 0 {
                Text("Next in \(remaining)s")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.syncWarn)
                    .lineLimit(1)
            } else {
                HStack(spacing: 6) {
                    Text("Next in \(remaining)s")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(WatchNightTheme.syncWarn)
                        .lineLimit(1)
                    ProgressView(
                        value: Double(max(0, totalCooldown - remaining)),
                        total: Double(max(1, totalCooldown))
                    )
                    .tint(WatchNightTheme.syncWarn)
                }
            }
        case .queued(let count):
            Text(count > 1 ? "⧗ Queued for iPhone (\(count))" : "⧗ Queued for iPhone")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.syncWarn)
                .lineLimit(1)
        case .failed:
            Text("! Not saved — check Night Log")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.syncFail)
                .lineLimit(1)
        case .saved:
            Text("✓ Saved")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                .lineLimit(1)
        case .ready:
            Text("Tap to record now")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textTertiary)
                .lineLimit(1)
        }
    }

    private func strokeColor(for badge: WatchBathroomSyncBadge) -> Color {
        switch badge {
        case .failed: return WatchNightTheme.syncFail
        case .queued, .cooldown: return WatchNightTheme.syncWarn
        case .saved, .ready: return WatchNightTheme.outline
        }
    }

    private func accessibilityValue(for tile: WatchBathroomTileState) -> String {
        var parts: [String] = []
        if tile.cooldownRemainingSeconds > 0 {
            parts.append("available in \(tile.cooldownRemainingSeconds) seconds")
        }
        if let last = tile.lastBathroomTime {
            parts.append("\(tile.tonightCount) logged tonight, last at \(last.formatted(date: .omitted, time: .shortened))")
        } else {
            parts.append("\(tile.tonightCount) logged tonight")
        }
        switch tile.badge {
        case .saved: parts.append("saved")
        case .queued: parts.append("queued for iPhone")
        case .failed: parts.append("not saved")
        case .cooldown, .ready: break
        }
        return parts.joined(separator: ", ")
    }
}
