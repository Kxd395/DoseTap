import SwiftUI
import DoseCore

struct SyncStatusPill: View {
    let syncState: WatchSyncFreshness
    let deepNight: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbolName)
                .font(.footnote)
                .foregroundStyle(tint)
            Text(labelText)
                .font(.footnote)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(labelText)
    }

    private var symbolName: String {
        switch syncState {
        case .live: return "dot.radiowaves.left.and.right"
        case .checking: return "arrow.triangle.2.circlepath"
        case .cached: return "iphone.slash"
        case .stale: return "iphone.slash"
        case .companionNotInstalled: return "exclamationmark.triangle"
        case .timezoneChanged: return "clock.badge.exclamationmark"
        }
    }

    private var tint: Color {
        switch syncState {
        case .live: return WatchNightTheme.secondaryText(deepNight: deepNight)
        case .checking: return WatchNightTheme.phaseOpen
        case .cached, .stale, .timezoneChanged: return WatchNightTheme.syncWarn
        case .companionNotInstalled: return WatchNightTheme.syncFail
        }
    }

    private var textColor: Color {
        switch syncState {
        case .live, .checking: return WatchNightTheme.secondaryText(deepNight: deepNight)
        case .cached, .stale, .timezoneChanged: return WatchNightTheme.syncWarn
        case .companionNotInstalled: return WatchNightTheme.syncFail
        }
    }

    private var labelText: String {
        switch syncState {
        case .live(let syncedAt):
            return "Synced \(syncedAt.formatted(date: .omitted, time: .shortened))"
        case .checking:
            return "Checking iPhone…"
        case .cached(let asOf):
            return "iPhone not reachable · \(asOf.formatted(date: .omitted, time: .shortened))"
        case .stale(let last):
            if let last {
                return "iPhone not reachable · \(last.formatted(date: .omitted, time: .shortened))"
            }
            return "No recent iPhone data"
        case .companionNotInstalled:
            return "Install DoseTap on iPhone"
        case .timezoneChanged:
            return "Time zone changed — syncing"
        }
    }
}
