import SwiftUI
import DoseCore
#if canImport(UIKit)
import UIKit
#endif

/// View for exporting session diagnostics
/// Per SSOT v2.14.0: Settings → Support & Diagnostics → Export Last Session
///
/// Exports:
/// - meta.json (session metadata)
/// - events.jsonl (event stream)
/// - errors.jsonl (errors subset)
///
/// All local, no cloud upload.
struct DiagnosticExportView: View {
    @State private var availableSessions: [String] = []
    @State private var selectedSession: String?
    @State private var isExporting = false
    @State private var showExportConsentAlert = false
    @State private var showShareSheet = false
    @State private var exportURL: URL?
    @State private var errorMessage: String?
    
    var body: some View {
        List {
            Section {
                Text("Export local diagnostic logs to review or share with support. Logs stay on your device unless you share them. They include session IDs, dose timestamps, dosing window phases, timezone offsets, and (when Tier 2 is enabled) sleep-event and check-in timing metadata.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                
                Text("Exported as a .zip file containing meta.json, events.jsonl, and errors.jsonl. Review the contents before sharing.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                Text("Tip: Use 'Save to Files' to inspect the archive locally before sending it anywhere.")
                    .font(.caption)
                    .foregroundColor(.blue)
            }
            
            Section("Available Sessions") {
                if availableSessions.isEmpty {
                    Text("No diagnostic logs available")
                        .foregroundColor(.secondary)
                        .italic()
                } else {
                    ForEach(availableSessions, id: \.self) { session in
                        Button {
                            selectedSession = session
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(formatSessionDate(session))
                                        .font(.headline)
                                    Text(session)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if selectedSession == session {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            
            if selectedSession != nil {
                Section {
                    Button {
                        showExportConsentAlert = true
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.up")
                            Text("Review & Export Selected Session")
                        }
                    }
                    .disabled(isExporting)
                }
            }
            
            if let error = errorMessage {
                Section {
                    Text(error)
                        .foregroundColor(.red)
                        .font(.footnote)
                }
            }
            
            Section("What's Included") {
                VStack(alignment: .leading, spacing: 8) {
                    DiagnosticInfoRow(icon: "doc.text", title: "meta.json", description: "Device model, app version, timezone offset")
                    DiagnosticInfoRow(icon: "list.bullet.rectangle", title: "events.jsonl", description: "Dose timestamps, window phases, alarm events, and (Tier 2) sleep-event types")
                    DiagnosticInfoRow(icon: "exclamationmark.triangle", title: "errors.jsonl", description: "Warnings and errors from events.jsonl")
                }
                .padding(.vertical, 4)
            }
            
            Section("Privacy & Disclosure") {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Local export only — no automatic cloud upload", systemImage: "lock.shield")
                    Label("Includes dose and sleep timing metadata — review before sharing", systemImage: "exclamationmark.shield")
                    Label("Excludes free-text diary notes and medication mg amounts", systemImage: "text.badge.xmark")
                }
                .font(.footnote)
                .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Export Diagnostics")
        .onAppear {
            loadAvailableSessions()
        }
        .alert("Share Diagnostic Logs?", isPresented: $showExportConsentAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Continue to Export") {
                exportSession()
            }
        } message: {
            Text("This diagnostic zip includes dose timestamps, window phases, timezone info, and (if Tier 2 logging was enabled) sleep-event types and check-in timing. Only share it with recipients you trust.")
        }
        .sheet(isPresented: $showShareSheet, onDismiss: cleanupExportedArchive) {
            Group {
                if let url = exportURL {
                    ActivityViewController(activityItems: [url])
                }
            }
            .nightModePresentation()
        }
    }
    
    private func loadAvailableSessions() {
        let active: Set<URL> = exportURL.map { [$0] } ?? []
        Task {
            _ = await DiagnosticLogger.shared.cleanupStaleExportedArchives(excluding: active)
            let sessions = await DiagnosticLogger.shared.availableSessions()
            await MainActor.run {
                availableSessions = sessions
                if selectedSession == nil, let first = sessions.first {
                    selectedSession = first
                }
            }
        }
    }

    private func cleanupExportedArchive() {
        guard let url = exportURL else { return }
        exportURL = nil
        Task {
            _ = await DiagnosticLogger.shared.cleanupExportedArchive(at: url)
        }
    }
    
    private func exportSession() {
        guard let session = selectedSession else { return }
        
        cleanupExportedArchive()
        isExporting = true
        errorMessage = nil
        
        Task {
            if let url = await DiagnosticLogger.shared.exportSession(session) {
                await MainActor.run {
                    exportURL = url
                    showShareSheet = true
                    isExporting = false
                }
            } else {
                await MainActor.run {
                    errorMessage = "Failed to export session. Files may not exist."
                    isExporting = false
                }
            }
        }
    }
    
    private func formatSessionDate(_ sessionId: String) -> String {
        guard let date = AppFormatters.sessionDate.date(from: sessionId) else {
            return sessionId
        }
        return AppFormatters.fullDate.string(from: date)
    }
}

// MARK: - Supporting Views

private struct DiagnosticInfoRow: View {
    let icon: String
    let title: String
    let description: String
    
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(description)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Preview

#if DEBUG
struct DiagnosticExportView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            DiagnosticExportView()
        }
    }
}
#endif
