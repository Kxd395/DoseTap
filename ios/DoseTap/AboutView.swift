import SwiftUI

// Extracted from SettingsView.swift — About screen

enum AppBuildInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    static var buildDate: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "DoseTapBuildDate") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "Unknown"
    }
}

// MARK: - About View
struct AboutView: View {
    private var versionString: String {
        "\(AppBuildInfo.version) (\(AppBuildInfo.build))"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    Image(systemName: "pills.fill")
                        .font(.system(size: 60))
                        .foregroundColor(.blue)

                    Text("DoseTap")
                        .font(.title.bold())

                    Text("Nighttime dose and sleep diary")
                        .font(.subheadline)
                        .foregroundColor(.secondary)

                    Text("Version \(versionString)")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Text("Build Date \(AppBuildInfo.buildDate)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("about-build-date")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }

            Section("Core Features") {
                Label("150-240 minute dose window", systemImage: "timer")
                Label("Smart notifications", systemImage: "bell.badge")
                Label("Sleep event tracking", systemImage: "bed.double.fill")
                Label("Health data integration", systemImage: "heart.text.square")
                Label("Offline-first design", systemImage: "wifi.slash")
            }

            Section("Privacy") {
                Label(AppPrivacySummaryCopy.privacyHighlights[0], systemImage: "lock.shield.fill")
                Label(AppPrivacySummaryCopy.privacyHighlights[1], systemImage: "person.badge.minus")
                Label(AppPrivacySummaryCopy.privacyHighlights[2], systemImage: "heart.slash")
                Label(AppPrivacySummaryCopy.privacyHighlights[3], systemImage: "ipad.and.iphone")
                Label(AppPrivacySummaryCopy.privacyHighlights[4], systemImage: "hand.raised.fill")
            }

            Section("Medical Use") {
                Label("Use DoseTap as a reminder and log, not as a substitute for medical advice", systemImage: "cross.case")
                Label("Always follow your prescriber's instructions for dose timing and safety", systemImage: "stethoscope")
                Label("DoseTap is an independent diary. It is not affiliated with Jazz Pharmaceuticals.", systemImage: "info.circle")
            }

            Section("Help") {
                NavigationLink {
                    PrivacyPolicyView()
                } label: {
                    Label("Privacy Policy", systemImage: "doc.text")
                }

                NavigationLink {
                    SupportView()
                } label: {
                    Label("Support", systemImage: "questionmark.circle")
                }
            }
        }
        .navigationTitle("About")
    }
}

enum AppPrivacySummaryCopy {
    static let publicPolicyURL = URL(string: "https://dosetap.app/privacy/")

    struct Section: Equatable {
        let title: String
        let items: [String]
    }

    #if DOSETAP_IPHONE_ONLY
    static let recoveryNotice = "DoseTap asks iOS to exclude the diary from device backups. To recover it on another iPhone, save an encrypted backup off this phone and keep the passphrase separately. Without both, losing or deleting the app can mean losing your records."
    private static let transferHighlight = "Keep an encrypted backup for a replacement iPhone"
    #else
    static let recoveryNotice = "Deleting the app removes its local app sandbox. iOS system device backups and files saved outside the app are managed separately by iOS and your device settings."
    private static let transferHighlight = "Paired Apple Watch and Nearby iPad transfers stay device-to-device"
    #endif

    #if DOSETAP_IPHONE_ONLY
    private static let pairedSections: [Section] = []
    #else
    private static let watchDisclosures = [
        "Apple Watch companion (DoseTapWatch): when installed on a paired Apple Watch, iPhone sends local snapshots of current night status, dose times and unknown-time flags, alarm state, snooze counts, recent sleep events, and acknowledgments over Apple WatchConnectivity. The Watch caches the latest snapshot and pending sleep-event queue locally with device protection. Medication commands require a live reachable iPhone and are never queued offline. To stop paired Watch transfers, remove DoseTap from your Apple Watch in the Apple Watch app; Apple manages Watch unpairing backups separately.",
    ]
    private static let pairedSections = [
        Section(
            title: "Paired Device Transfers",
            items: watchDisclosures + [
                "Nearby iPad Dashboard: optional, foreground-only transfer over your local network after you accept the connection and confirm a matching six-digit code on both devices. The iPad receives a read-only report and cannot change phone records or alarms. Optional 30-day Apple Health sleep evidence is off by default for each connection.",
            ]
        ),
    ]
    #endif

    #if DOSETAP_IPHONE_ONLY
    private static let scheduledExports: [String] = []
    #else
    private static let scheduledExports = [
        "Optional Scheduled Export creates local ZIP subsets in private app storage. Use a manual export to save or share a file.",
    ]
    #endif

    static let privacyHighlights: [String] = [
        "Local-first records stored on your device",
        "No DoseTap account or DoseTap server uploads",
        "Apple Health access is optional and read-only",
        transferHighlight,
        "On-device usage and session diagnostics are off by default",
    ]

    static func sections(whoopAvailable: Bool = WHOOPService.isAvailableInBuild) -> [Section] {
        var result: [Section] = [
            Section(
                title: "Summary",
                items: [
                    "DoseTap stores your dose logs, sleep events, questionnaires, schedules, and settings locally on your device.",
                    "DoseTap does not require an account and does not transmit health records to DoseTap-operated servers.",
                    "DoseTap reads Apple Health data only on demand after you grant permission, never writes to Apple Health, and does not use HealthKit background delivery.",
                ]
            ),
            Section(
                title: "Apple Health (Optional, Read-Only)",
                items: [
                    "If you enable Apple Health, DoseTap can read eight categories on demand: sleep analysis, heart rate, respiratory rate, heart rate variability (SDNN), resting heart rate, blood oxygen, sleeping wrist temperature (iOS 16+), and breathing disturbances (iOS 18+).",
                    "Apple Health data is read for sleep and review context only. It does not automatically adjust medication windows or dose amounts.",
                    "Saved physician reports and sleep associations may retain Apple Health measurements or references after you turn access off. Reports, backups and exports can include them. Deleting local data does not remove copies you already shared.",
                    "You can turn off Apple Health use in DoseTap Settings or change permissions in iOS Settings > Privacy & Security > Health.",
                ]
            ),
        ] + pairedSections + [
            Section(
                title: "Optional On-Device Diagnostics",
                items: [
                    "On-Device Usage Diagnostics and Diagnostic Logging are both off by default. Turning on the setup toggle enables both, including Tier 1 safety/lifecycle events and Tier 2 session context (sleep-event types and check-in timing).",
                    "Settings > Privacy & Diagnostics lets you control them separately, turn off Tier 2 while keeping Tier 1, or delete diagnostic session folders at any time.",
                    "Usage diagnostics stay local in Documents/analytics_events.json (up to 1,000 entries). Diagnostic session folders stay local in Documents/diagnostics/sessions/, prune entries older than 14 days on launch, exclude free-text diary notes and medication mg amounts, and can be shared through a diagnostic ZIP. Full exports may also include diagnostic timing details.",
                ]
            ),
            Section(
                title: "Storage, Exports & Deletion",
                items: scheduledExports + [
                    "Manual exports (Excel, Studio bundle, physician reports, encrypted local backups, and diagnostic ZIPs) are created only when you initiate them and shared only to destinations you choose.",
                    "Saving a capture adds it to Photos with permission. Your Photos settings control syncing. Copy keeps the image on the local clipboard for up to five minutes. Recipients and other apps can retain copies.",
                    "Clear All Data in Settings deletes local diary history and resets app preferences, while retaining diagnostic files, local usage diagnostic files, exported files, and Apple Health records.",
                    recoveryNotice,
                    "DoseTap does not sell health data or include third-party advertising or analytics SDKs.",
                ]
            ),
        ]

        if whoopAvailable {
            result.append(
                Section(
                    title: "WHOOP (Development Builds Only)",
                    items: [
                        "WHOOP integration is disabled in shipping Release builds. In Debug development builds, optional WHOOP OAuth reads sleep, recovery, cycles, and basic profile data only after explicit authorization, stores tokens in Keychain, and stops when you disconnect.",
                    ]
                )
            )
        }

        result.append(
            Section(
                title: "Contact",
                items: [
                    "Support and privacy questions: support@dosetap.app",
                ]
            )
        )
        return result
    }
}

private struct PrivacyPolicyView: View {
    var body: some View {
        List {
            if let url = AppPrivacySummaryCopy.publicPolicyURL {
                Link(destination: url) {
                    Label("Read the privacy policy online", systemImage: "arrow.up.right.square")
                }
            }
            Section("External links") {
                Text("If you open the XYWAV label, your browser visits DailyMed. DoseTap sends no diary entries with the link. The site's privacy policy applies there.")
            }
            ForEach(AppPrivacySummaryCopy.sections(), id: \.title) { section in
                Section(section.title) {
                    ForEach(section.items, id: \.self) { item in
                        Text(item)
                    }
                }
            }
        }
        .navigationTitle("Privacy Policy")
    }
}

private struct SupportView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section("Contact") {
                Button {
                    guard let emailURL = URL(string: "mailto:support@dosetap.app?subject=DoseTap%20Support") else {
                        return
                    }
                    openURL(emailURL)
                } label: {
                    Label("Email support@dosetap.app", systemImage: "envelope")
                }
                .buttonStyle(.plain)

                Text("If Mail is not configured on this device, contact support@dosetap.app from any email client.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section("Include") {
                Text("Describe what happened, what you expected, and the steps to reproduce it.")
                Text("If support asks for logs, choose Export Session Diagnostics in Settings. Review the file before sharing it.")
            }
        }
        .navigationTitle("Support")
    }
}
