import SwiftUI
import DoseCore

/// Page 2 of the vertical TabView: tonight's bathroom timestamps, failed-entry dismissal,
/// secondary nighttime quick logs (Water, Brief Wake, Lights Out — never Wake Up), and sync refresh.
struct NightLogView: View {
    let model: WatchNightModel
    private let secondaryKinds: [WatchSleepEventKind] = [.water, .wakeTemp, .lightsOut]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let now = timeline.date
            let presentation = model.presentation(at: now)
            let deepNight = presentation.isDeepNight

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Tonight")
                        .font(.headline)
                        .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))

                    bathroomLogSection(presentation: presentation, deepNight: deepNight)

                    failedLogs

                    quickLogSection(now: now, deepNight: deepNight)

                    otherEventsSummary(deepNight: deepNight)

                    syncFooter(presentation: presentation, deepNight: deepNight)
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 16)
            }
            .background(WatchNightTheme.bg.ignoresSafeArea())
        }
    }

    @ViewBuilder
    private func bathroomLogSection(presentation: WatchNightPresentation, deepNight: Bool) -> some View {
        let savedBathrooms = (model.snapshot?.recentNightEvents ?? []).filter {
            $0.eventType == WatchSleepEventKind.bathroom.storageType
        }
        let savedIds = Set(savedBathrooms.map(\.id))
        let queuedBathrooms = model.queue.pendingActions(of: .bathroom).filter {
            !savedIds.contains($0.id.uuidString)
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("Bathroom · \(presentation.bathroomTile.tonightCount)")
                .font(.footnote.bold())
                .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))

            if savedBathrooms.isEmpty && queuedBathrooms.isEmpty {
                Text("No bathroom visits logged tonight")
                    .font(.footnote)
                    .foregroundStyle(WatchNightTheme.textTertiary)
            }

            ForEach(queuedBathrooms) { action in
                HStack {
                    Text((action.command.occurredAt ?? action.createdAt).formatted(date: .omitted, time: .shortened))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                    Spacer(minLength: 4)
                    Text("⧗ Queued")
                        .font(.footnote)
                        .foregroundStyle(WatchNightTheme.syncWarn)
                }
            }

            ForEach(savedBathrooms) { event in
                HStack {
                    Text(event.occurredAt.formatted(date: .omitted, time: .shortened))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                    Spacer(minLength: 4)
                    Text("✓ Saved")
                        .font(.footnote)
                        .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                }
            }
        }
    }

    private var failedLogs: some View {
        ForEach(model.queue.failedSleepEventActions()) { action in
            if case .sleepEvent(let kind) = action.command.payload {
                let timeText = (action.command.occurredAt ?? action.createdAt).formatted(date: .abbreviated, time: .shortened)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(kind.displayName) · \(timeText) · Not saved — add in iPhone History")
                        .font(.footnote)
                        .foregroundStyle(WatchNightTheme.syncFail)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Dismiss") {
                        model.dismissFailedEntry(action.id)
                    }
                    .accessibilityLabel("Dismiss \(kind.displayName) at \(timeText)")
                    .font(.footnote.bold())
                    .buttonStyle(.bordered)
                    .tint(WatchNightTheme.outline)
                    .foregroundStyle(WatchNightTheme.textPrimary)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(WatchNightTheme.surfaceRaised)
                )
            }
        }
    }

    @ViewBuilder
    private func quickLogSection(now: Date, deepNight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Quick log")
                .font(.footnote.bold())
                .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))

            if let banner = model.activeUndoBanner {
                UndoBar(banner: banner) {
                    model.undoRecentSleepEvent(now: now)
                }
            }

            ForEach(secondaryKinds, id: \.self) { kind in
                let remaining = model.cooldownRemainingSeconds(for: kind, at: now)
                Button {
                    model.logSleepEvent(kind, now: now)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: kind.iconName)
                            .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                        Text(kind.displayName)
                            .font(.body)
                            .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
                        Spacer(minLength: 4)
                        if remaining > 0 {
                            Text("\(remaining)s")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(WatchNightTheme.syncWarn)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(deepNight ? WatchNightTheme.bg : WatchNightTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(WatchNightTheme.outline, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
                .opacity(remaining == 0 ? 1.0 : 0.65)
                .accessibilityLabel("Log \(kind.displayName)")
                .accessibilityValue(remaining > 0 ? "Available in \(remaining) seconds" : "Ready")
            }
        }
    }

    @ViewBuilder
    private func otherEventsSummary(deepNight: Bool) -> some View {
        let others = (model.snapshot?.recentNightEvents ?? []).filter {
            $0.eventType != WatchSleepEventKind.bathroom.storageType
        }
        if !others.isEmpty {
            let text = others.prefix(4).map { event in
                let label = WatchSleepEventKind(rawValue: event.eventType)?.displayName
                    ?? event.eventType.replacingOccurrences(of: "_", with: " ").capitalized
                return "\(label) \(event.occurredAt.formatted(date: .omitted, time: .shortened))"
            }.joined(separator: " · ")

            Text("Other tonight: \(text)")
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func syncFooter(presentation: WatchNightPresentation, deepNight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SyncStatusPill(syncState: presentation.syncState, deepNight: deepNight)

            Button("Refresh") {
                model.requestSnapshotRefresh()
            }
            .frame(maxWidth: .infinity, minHeight: WatchNightTheme.secondaryMinHeight)
            .buttonStyle(.bordered)
            .tint(WatchNightTheme.outline)
            .foregroundStyle(WatchNightTheme.primaryText(deepNight: deepNight))
            .accessibilityLabel("Refresh from iPhone")
        }
        .padding(.top, 4)
    }
}
