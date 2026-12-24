import SwiftUI
import DoseCore

struct PhoneHandoffView: View {
    let reason: WatchHandoffReason
    var opensAt: Date? = nil
    var closesAt: Date? = nil
    let deepNight: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "iphone")
                    .font(.footnote.bold())
                    .foregroundStyle(WatchNightTheme.syncWarn)
                Text("Use iPhone")
                    .font(.footnote.bold())
                    .foregroundStyle(WatchNightTheme.syncWarn)
            }
            Text(WatchNightTheme.handoffCopy(for: reason, closesAt: closesAt, opensAt: opensAt))
                .font(.footnote)
                .foregroundStyle(WatchNightTheme.secondaryText(deepNight: deepNight))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                .fill(deepNight ? WatchNightTheme.bg : WatchNightTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: WatchNightTheme.cornerRadius, style: .continuous)
                .stroke(WatchNightTheme.outline, lineWidth: 1.5)
        )
    }
}
