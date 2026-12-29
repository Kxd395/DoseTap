import SwiftUI

// Extracted from SettingsView.swift — HealthKit integration settings

// MARK: - HealthKit Settings View
struct HealthKitSettingsView: View {
    @StateObject private var healthKit = HealthKitService.shared
    @StateObject private var settings = UserSettingsManager.shared
    @State private var isLoading = false
    @State private var isCheckingDiagnostics = false
    @State private var diagnostics: [HealthKitService.MetricDiagnostic] = []
    @State private var showingBaseline = false
    private let defaultProvider: any HealthKitProviding = HealthKitProviderFactory.makeDefault()

    private var connectionTitle: String {
        if !healthKit.isAvailable {
            return "Unavailable"
        }
        if healthKit.isAuthorized && settings.healthKitEnabled {
            return healthKit.sleepHistory.isEmpty ? "Access Requested" : "Data Available"
        }
        if healthKit.isAuthorized {
            return "Access Requested"
        }
        return "Not Connected"
    }

    private var connectionSubtitle: String {
        if !healthKit.isAvailable {
            return "Apple Health is unavailable on this device"
        }
        if healthKit.isAuthorized && settings.healthKitEnabled {
            return healthKit.sleepHistory.isEmpty
                ? "Ready to query sleep data; Apple does not reveal read approval directly"
                : "Readable sleep data was returned to DoseTap"
        }
        if healthKit.isAuthorized {
            return "Read access was requested, but use is disabled in DoseTap"
        }
        return "Grant sleep access to sync Apple Health nights"
    }
    
    var body: some View {
        List {
            if defaultProvider is NoOpHealthKitProvider {
                Section {
                    Label("Apple Health is unavailable (simulator or missing entitlements)", systemImage: "heart.slash")
                        .foregroundColor(.secondary)
                } footer: {
                    Text("On simulator and unsigned builds, Apple Health is unavailable. The app defaults to a no-op provider for safety.")
                }
            } else {
                Section {
                    HStack {
                        Image(systemName: healthKit.isAuthorized ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(healthKit.isAuthorized ? .green : .secondary)
                            .font(.title2)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(connectionTitle)
                                .font(.headline)
                            Text(connectionSubtitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    if healthKit.isAuthorized {
                        Toggle(isOn: $settings.healthKitEnabled) {
                            Label("Use Sleep Data", systemImage: "bed.double.fill")
                        }
                    }
                } header: {
                    Label("Connection", systemImage: "link")
                }

                Section {
                    if !healthKit.isAuthorized {
                        Button {
                            Task {
                                isLoading = true
                                settings.healthKitEnabled = true
                                let authorized = await healthKit.requestAuthorization()
                                isLoading = false
                                if !authorized {
                                    await healthKit.syncAuthorizationState()
                                } else {
                                    await runDataCheck()
                                }
                            }
                        } label: {
                            HStack {
                                Label("Connect Apple Health", systemImage: "link.badge.plus")
                                if isLoading {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isLoading)
                    } else if healthKit.hasAdditionalPermissionsToRequest {
                        Button {
                            Task {
                                isLoading = true
                                _ = await healthKit.requestAuthorization()
                                isLoading = false
                                await runDataCheck()
                            }
                        } label: {
                            HStack {
                                Label("Allow New Overnight Metrics", systemImage: "sparkles")
                                    .foregroundStyle(.blue)
                                if isLoading {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isLoading)
                    }

                    if healthKit.isAuthorized && settings.healthKitEnabled {
                        Button {
                            Task {
                                isLoading = true
                                await healthKit.computeTTFWBaseline(days: 14)
                                isLoading = false
                                showingBaseline = true
                                await runDataCheck()
                            }
                        } label: {
                            HStack {
                                Label("Refresh Sleep & Biometrics", systemImage: "arrow.clockwise")
                                if isLoading {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isLoading)
                    }
                } header: {
                    Label("Actions", systemImage: "hand.tap")
                }

                if healthKit.isAuthorized && settings.healthKitEnabled {
                    Section {
                        if let baseline = healthKit.ttfwBaseline {
                            HStack {
                                Label("Avg Time to First Wake", systemImage: "clock.fill")
                                Spacer()
                                Text("\(Int(baseline)) min")
                                    .foregroundColor(.blue)
                                    .fontWeight(.semibold)
                            }

                            if let nudge = healthKit.calculateNudgeSuggestion() {
                                HStack {
                                    Label("Suggested Nudge", systemImage: "arrow.left.arrow.right")
                                    Spacer()
                                    Text(nudge >= 0 ? "+\(nudge) min" : "\(nudge) min")
                                        .foregroundColor(nudge >= 0 ? .green : .orange)
                                        .fontWeight(.semibold)
                                }
                            }
                        } else {
                            Text("Run sleep baseline once to calculate your average time to first wake.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    } header: {
                        Label("Sleep Analysis", systemImage: "waveform.path.ecg")
                    } footer: {
                        Text("Analyzes 14 nights of sleep data to find your natural wake rhythm.")
                    }

                    Section {
                        if isCheckingDiagnostics && diagnostics.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Checking readable Apple Health metrics…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if diagnostics.isEmpty {
                            Button {
                                Task { await runDataCheck() }
                            } label: {
                                Label("Check Readable Apple Health Data", systemImage: "stethoscope")
                            }
                        } else {
                            ForEach(diagnostics) { metric in
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: diagnosticIcon(for: metric.status))
                                        .foregroundStyle(diagnosticColor(for: metric.status))
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(metric.name)
                                            .font(.subheadline.weight(.medium))
                                        Text(metric.detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    VStack(alignment: .trailing, spacing: 2) {
                                        if let latest = metric.latestReading {
                                            Text(latest)
                                                .font(.subheadline.weight(.semibold))
                                        }
                                        Text(diagnosticCountLabel(for: metric))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }

                            Button {
                                Task { await runDataCheck() }
                            } label: {
                                HStack {
                                    Label("Re-check Last 14 Days", systemImage: "arrow.triangle.2.circlepath")
                                    if isCheckingDiagnostics {
                                        Spacer()
                                        ProgressView()
                                    }
                                }
                            }
                            .disabled(isCheckingDiagnostics)
                        }
                    } header: {
                        Label("Data Readback (14 Days)", systemImage: "checkmark.shield")
                    } footer: {
                        Text("Apple hides denied read permissions as 0 samples. If a metric your Watch records shows 0, open Apple Health → Profile → Apps → DoseTap and turn all switches on.")
                    }

                    if !healthKit.sleepHistory.isEmpty {
                        Section {
                            ForEach(healthKit.sleepHistory.prefix(7)) { night in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(night.date, style: .date)
                                            .font(.subheadline.weight(.medium))
                                        if night.isSplitSleepNight {
                                            Text("Split (\(night.sleepEpisodeCount))")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.purple.opacity(0.15), in: Capsule())
                                                .foregroundStyle(.purple)
                                        }
                                        Spacer()
                                        Text("\(Int(night.totalSleepMinutes / 60))h \(Int(night.totalSleepMinutes.truncatingRemainder(dividingBy: 60)))m")
                                            .font(.subheadline.bold())
                                    }
                                    HStack(spacing: 10) {
                                        if let deep = night.deepSleepMinutes, let rem = night.remSleepMinutes {
                                            Text("Deep \(Int(deep.rounded()))m · REM \(Int(rem.rounded()))m")
                                        }
                                        if let eff = night.sleepEfficiency {
                                            Text("Eff \(Int(eff.rounded()))%")
                                        }
                                        if let ttfw = night.ttfwMinutes {
                                            Text("TTFW \(Int(ttfw.rounded()))m")
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    if let bio = night.biometrics, bio.hasAnyMetric {
                                        HStack(spacing: 10) {
                                            if let hr = bio.averageHeartRate {
                                                Text("HR \(Int(hr.rounded()))")
                                            }
                                            if let hrv = bio.hrvSDNNMs {
                                                Text("HRV \(Int(hrv.rounded()))ms SDNN")
                                            }
                                            if let spo2 = bio.oxygenSaturationPercent {
                                                Text("SpO2 \(Int(spo2.rounded()))%")
                                            }
                                            if let rr = bio.respiratoryRate {
                                                Text(String(format: "RR %.1f", rr))
                                            }
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        } header: {
                            Label("Recent Sleep", systemImage: "moon.zzz.fill")
                        }
                    }
                }
                
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.blue)
                            Text("What We Read (Read-Only)")
                                .font(.subheadline.bold())
                        }
                        Text("• Sleep analysis (stages: Core, Deep, REM, Awake, In-Bed & split-night bouts)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("• Overnight biometrics: Heart Rate, Resting HR, HRV (SDNN), Respiratory Rate")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("• Apple Watch overnight signals: Blood Oxygen (SpO2), Sleeping Wrist Temp, Breathing Disturbances")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("• DoseTap never writes to Apple Health. Reports and exports you share may include health information.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                
                if let error = healthKit.lastError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle("Apple Health")
        .task {
            await healthKit.syncAuthorizationState()
            if healthKit.isAuthorized && settings.healthKitEnabled {
                await runDataCheck()
            }
        }
    }

    private func runDataCheck() async {
        guard !isCheckingDiagnostics else { return }
        isCheckingDiagnostics = true
        diagnostics = await healthKit.runDiagnostics(days: 14)
        isCheckingDiagnostics = false
    }

    private func diagnosticIcon(for status: HealthKitService.MetricDiagnostic.Status) -> String {
        switch status {
        case .readable: return "checkmark.circle.fill"
        case .noRecentSamples: return "circle.dashed"
        case .unsupportedOS: return "minus.circle"
        case .queryError: return "exclamationmark.triangle.fill"
        }
    }

    private func diagnosticColor(for status: HealthKitService.MetricDiagnostic.Status) -> Color {
        switch status {
        case .readable: return .green
        case .noRecentSamples: return .secondary
        case .unsupportedOS: return .secondary
        case .queryError: return .orange
        }
    }

    private func diagnosticCountLabel(for metric: HealthKitService.MetricDiagnostic) -> String {
        switch metric.status {
        case .readable:
            let unit = metric.id == "sleepAnalysis" ? (metric.sampleCount == 1 ? "night" : "nights") : (metric.sampleCount == 1 ? "sample" : "samples")
            return "\(metric.sampleCount) \(unit)"
        case .noRecentSamples:
            return "0 samples"
        case .unsupportedOS:
            return "Requires newer iOS"
        case .queryError:
            return "Query issue"
        }
    }
}

// MARK: - Compact Apple Health Status for Settings List

struct AppleHealthStatusRow: View {
    @StateObject private var healthKit = HealthKitService.shared
    @StateObject private var settings = UserSettingsManager.shared

    private var statusText: String {
        if !healthKit.isAvailable {
            return "Unavailable on this device"
        }
        if healthKit.isAuthorized && settings.healthKitEnabled {
            return healthKit.sleepHistory.isEmpty ? "Access requested" : "Data available"
        }
        if healthKit.isAuthorized {
            return "Access requested, but disabled in DoseTap"
        }
        return "Not connected"
    }

    private var statusColor: Color {
        if healthKit.isAuthorized && settings.healthKitEnabled {
            return .green
        }
        if healthKit.isAuthorized {
            return .orange
        }
        return .secondary
    }

    var body: some View {
        NavigationLink {
            HealthKitSettingsView()
        } label: {
            HStack {
                Image(systemName: "heart.fill")
                    .foregroundColor(.teal)
                    .font(.title2)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Health")
                        .font(.body)
                    Text(statusText)
                        .font(.caption)
                        .foregroundColor(statusColor)
                }

                Spacer()

                if healthKit.isAuthorized && settings.healthKitEnabled {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                }
            }
        }
        .task {
            await healthKit.syncAuthorizationState()
        }
    }
}
