import SwiftUI
import UniformTypeIdentifiers

// Extracted from SettingsView.swift — Data management and session deletion

// MARK: - Data Management View
struct DataManagementView: View {
    @Environment(\.appContainer) private var container
    @State private var sessions: [SessionSummary] = []
    @State private var selectedSessions: Set<String> = []
    @State private var isSelecting = false
    @State private var showHistoryChangeFailure = false
    @State private var showDeleteConfirmation = false
    @State private var showClearTonightConfirmation = false
    @State private var showClearTonightFailure = false
    @State private var showClearAllEventsConfirmation = false
    @State private var showClearOldDataConfirmation = false
    @State private var showBackupPassphraseSheet = false
    @State private var showRestoreImporter = false
    @State private var showRestorePassphraseSheet = false
    @State private var pendingRestoreURL: URL?
    @State private var backupPassphrase = ""
    @State private var backupPassphraseConfirm = ""
    @State private var restorePassphrase = ""
    @State private var preparedBackupURL: URL?
    @State private var backupShareURL: URL?
    @State private var backupStatusMessage: String?
    @State private var backupErrorMessage: String?
    
    @State private var checkingRestore = false
    @State private var showAlarmResult = false
    @AppStorage(DiaryRecoveryNotice.key) private var missingPreviousDiary = false

    private var sessionRepo: SessionRepository { container?.sessionRepository ?? .shared }
    
    var body: some View {
        List {
            if missingPreviousDiary {
                Section("Your settings were found without the previous diary") {
                    Text("If you saved an encrypted DoseTap backup, restore it before adding records. Restore replaces this diary. Check your reminder settings on this phone.")
                    Button("Keep this diary and dismiss notice") { missingPreviousDiary = false }
                        .accessibilityIdentifier("keep-new-diary")
                }
            }
            // Encrypted Local Backup & Restore Section (DOSETAP-107)
            Section {
                Button {
                    backupStatusMessage = nil
                    backupPassphrase = ""
                    backupPassphraseConfirm = ""
                    backupErrorMessage = nil
                    showBackupPassphraseSheet = true
                } label: {
                    Label("Create Encrypted Local Backup…", systemImage: "lock.doc")
                }
                .accessibilityIdentifier("history.createBackup")

                Button {
                    restorePassphrase = ""
                    backupErrorMessage = nil
                    showRestoreImporter = true
                } label: {
                    Label("Restore From Encrypted Backup…", systemImage: "arrow.counterclockwise.circle")
                }
                .disabled(checkingRestore)

                #if DOSETAP_IPHONE_ONLY
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recovering your diary").font(.headline)
                    Text(AppPrivacySummaryCopy.recoveryNotice)
                        .accessibilityIdentifier("history.deviceBackupExplanation")
                    Text("A report or spreadsheet cannot restore your diary. Apple Health access and alarm permissions must be set up again.")
                }
                .accessibilityIdentifier("history.backupChoices")
                #else
                DisclosureGroup("iPhone backup options") {
                    Text("You can use iPhone backup and a separate encrypted file. iOS controls device backups. DoseTap cannot tell whether your diary is included or when a backup ran.")
                        .accessibilityIdentifier("history.deviceBackupExplanation")
                    Text("Before switching phones, keep a recent encrypted backup somewhere safe off this iPhone. You’ll need the file and passphrase to restore it in DoseTap.")
                    if let guide = URL(string: "https://support.apple.com/en-us/108922") {
                        Link("How to check iCloud Backup in Settings", destination: guide)
                    }
                }
                .accessibilityIdentifier("history.backupChoices")
                #endif

                if let msg = backupStatusMessage {
                    Text(msg)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if checkingRestore {
                    ProgressView("Checking Dose 2 alarm and reminders…")
                } else if let container {
                    RestoredAlarmStatusView(service: container.alarmService, repository: sessionRepo, showResult: showAlarmResult)
                }
            } header: {
                Text("Diary Backup & Restore")
            } footer: {
                Text("An encrypted file includes your local diary, check-ins, supply and saved reports. Save it outside this phone. DoseTap cannot recover a forgotten passphrase.")
            }

            // Quick Actions Section
            Section {
                Button {
                    showClearTonightFailure = false
                    showClearTonightConfirmation = true
                } label: {
                    Label("Clear Tonight's Events", systemImage: "moon.stars")
                }
                
                if showClearTonightFailure {
                    Text("Couldn’t clear tonight’s sleep events. Try again.")
                        .foregroundStyle(.primary)
                }

                Button {
                    showClearOldDataConfirmation = true
                } label: {
                    Label("Clear Data Older Than 30 Days", systemImage: "calendar.badge.minus")
                }
                
                Button(role: .destructive) {
                    showClearAllEventsConfirmation = true
                } label: {
                    Label("Clear All Event History", systemImage: "trash")
                }
            } header: {
                Text("Quick Actions")
            }
            
            // Session List Section
            Section {
                if sessions.isEmpty {
                    Text("No session history")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                } else {
                    ForEach(sessions, id: \.sessionDate) { session in
                        SessionDeleteRow(
                            session: session,
                            isSelecting: isSelecting,
                            isSelected: selectedSessions.contains(session.sessionDate),
                            onToggle: {
                                if selectedSessions.contains(session.sessionDate) {
                                    selectedSessions.remove(session.sessionDate)
                                } else {
                                    selectedSessions.insert(session.sessionDate)
                                }
                            }
                        )
                    }
                    .onDelete(perform: deleteSessions)
                }
            } header: {
                HStack {
                    Text("Sessions (\(sessions.count))")
                    Spacer()
                    if !sessions.isEmpty {
                        Button(isSelecting ? "Done" : "Select") {
                            withAccessibleAnimation {
                                isSelecting.toggle()
                                if !isSelecting {
                                    selectedSessions.removeAll()
                                }
                            }
                        }
                        .font(.subheadline)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if isSelecting && !selectedSessions.isEmpty {
                        Text("\(selectedSessions.count) selected")
                        
                        // Prominent delete button when items are selected
                        Button(role: .destructive) {
                            showDeleteConfirmation = true
                        } label: {
                            HStack {
                                Image(systemName: "trash")
                                Text("Delete \(selectedSessions.count) Session\(selectedSessions.count == 1 ? "" : "s")")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.red)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("Swipe to delete individual sessions, or tap Select for multi-delete.")
                    }
                }
                .padding(.top, 8)
            }
        }
        .navigationTitle("Manage History")
        .toolbar {
            if isSelecting && !selectedSessions.isEmpty {
                ToolbarItem(placement: .bottomBar) {
                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Label("Delete \(selectedSessions.count) Sessions", systemImage: "trash")
                    }
                }
            }
        }
        .onAppear { loadSessions() }
        .alert("History change incomplete", isPresented: $showHistoryChangeFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review the remaining records and try again.")
        }
        // Delete Selected Confirmation
        .alert("Delete Selected Sessions?", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Delete \(selectedSessions.count)", role: .destructive) {
                deleteSelectedSessions()
            }
        } message: {
            Text("This will permanently delete \(selectedSessions.count) session(s) and their events. This cannot be undone.")
        }
        // Clear Tonight Confirmation
        .alert("Clear Tonight's Events?", isPresented: $showClearTonightConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Clear", role: .destructive) {
                clearTonightsEvents()
            }
        } message: {
            Text("This will delete tonight’s sleep and quick-log events. Your dose records and reminders will be preserved.")
        }
        // Clear All Events Confirmation
        .alert("Clear All Event History?", isPresented: $showClearAllEventsConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Clear All", role: .destructive) {
                clearAllEvents()
            }
        } message: {
            Text("This will permanently delete all sleep events from all sessions. Dose logs will be preserved.")
        }
        // Clear Old Data Confirmation
        .alert("Clear Old Data?", isPresented: $showClearOldDataConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Clear", role: .destructive) {
                clearOldData()
            }
        } message: {
            Text("This will delete all sessions and events older than 30 days.")
        }
        .alert("Backup Error", isPresented: Binding(get: { backupErrorMessage != nil }, set: { if !$0 { backupErrorMessage = nil } })) {
            Button("OK", role: .cancel) { backupErrorMessage = nil }
        } message: {
            Text(backupErrorMessage ?? "")
        }
        .sheet(isPresented: $showBackupPassphraseSheet, onDismiss: {
            backupPassphrase = ""
            backupPassphraseConfirm = ""
            // Present the share sheet only after the passphrase sheet has closed.
            if let url = preparedBackupURL {
                preparedBackupURL = nil
                backupShareURL = url
            }
        }) {
            NavigationStack {
                Form {
                    Section {
                        SecureField("Passphrase (8+ characters)", text: $backupPassphrase)
                        SecureField("Confirm passphrase", text: $backupPassphraseConfirm)
                    } footer: {
                        Text("Keep your passphrase separate from the file. After you tap Create, save a copy using the share sheet. Cancelling the share sheet discards the temporary file.")
                    }
                }
                .navigationTitle("Encrypt Local Backup")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showBackupPassphraseSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Create") { createEncryptedBackup() }
                            .disabled(backupPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).count < 8 || backupPassphrase != backupPassphraseConfirm)
                    }
                }
            }
            .nightModePresentation()
        }
        .sheet(isPresented: Binding(get: { backupShareURL != nil }, set: { if !$0 { cleanupSharedBackupFile() } })) {
            Group {
                if let url = backupShareURL {
                    ActivityViewController(activityItems: [url])
                }
            }
            .nightModePresentation()
        }
        .fileImporter(isPresented: $showRestoreImporter, allowedContentTypes: [.data, .json]) { result in
            switch result {
            case .success(let url):
                pendingRestoreURL = url
                restorePassphrase = ""
                showRestorePassphraseSheet = true
            case .failure(let error):
                backupErrorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $showRestorePassphraseSheet) {
            NavigationStack {
                Form {
                    Section {
                        SecureField("Backup passphrase", text: $restorePassphrase)
                    } footer: {
                        Text("Restore replaces local records. A backup missing tonight’s recorded doses, skips, snoozes or final wake will be blocked. Check the alarm result after restore. You may need to choose a new alarm.")
                    }
                }
                .navigationTitle("Restore Backup")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            pendingRestoreURL = nil
                            showRestorePassphraseSheet = false
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Restore") { performEncryptedRestore() }
                            .disabled(restorePassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .nightModePresentation()
        }
    }
    
    private func loadSessions() {
        sessions = sessionRepo.fetchRecentSessions(days: 365) // Get up to a year
    }
    
    private func deleteSessions(at offsets: IndexSet) {
        deleteSessionDates(Set(offsets.map { sessions[$0].sessionDate }))
    }

    private func deleteSelectedSessions() {
        deleteSessionDates(selectedSessions)
        isSelecting = !selectedSessions.isEmpty
    }

    private func deleteSessionDates(_ dates: Set<String>) {
        for date in dates {
            if sessionRepo.deleteSession(sessionDate: date) {
                selectedSessions.remove(date)
            } else {
                showHistoryChangeFailure = true
            }
        }
        loadSessions()
    }

    private func clearTonightsEvents() {
        guard sessionRepo.clearTonightsEvents() else {
            showClearTonightFailure = true
            return
        }
        loadSessions()
    }
    
    private func clearAllEvents() {
        if !sessionRepo.clearAllSleepEvents() { showHistoryChangeFailure = true }
        loadSessions()
    }
    
    private func clearOldData() {
        if !sessionRepo.clearOldData(olderThanDays: 30) { showHistoryChangeFailure = true }
        loadSessions()
    }

    private func createEncryptedBackup() {
        let filename = "DoseTap-backup-\(ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")).dosetapbackup"
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            _ = try sessionRepo.createEncryptedBackup(passphrase: backupPassphrase, to: outURL)
            backupPassphrase = ""
            backupPassphraseConfirm = ""
            showBackupPassphraseSheet = false
            preparedBackupURL = outURL
            backupStatusMessage = "Check your destination for the saved file. DoseTap does not keep a copy of this backup."
        } catch {
            showBackupPassphraseSheet = false
            backupErrorMessage = error.localizedDescription
        }
    }

    private func cleanupSharedBackupFile() {
        if let url = backupShareURL {
            try? FileManager.default.removeItem(at: url)
        }
        backupShareURL = nil
    }

    private func performEncryptedRestore() {
        guard let url = pendingRestoreURL else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
            pendingRestoreURL = nil
            restorePassphrase = ""
            showRestorePassphraseSheet = false
        }
        do {
            guard let container else {
                backupErrorMessage = "Restore unavailable. Reopen Settings and try again."
                return
            }
            let alarms = container.alarmService
            let meta = try alarms.protectingRestore {
                try sessionRepo.restoreKeepingTonight(from: url, passphrase: restorePassphrase)
            }
            missingPreviousDiary = false
            container.doseCoordinator.invalidateAfterRestore()
            URLRouter.shared.dose1Review = nil
            URLRouter.shared.dose2ReviewPendingAfterAlarm = false
            _ = URLRouter.shared.takeDose2ReviewRequest()
            _ = URLRouter.shared.takeSkipReviewRequest()
            container.eventLogger.discardFailedEvent()
            alarms.prepareAfterRestore(sessionRepo)
            container.eventLogger.refresh()
            selectedSessions.removeAll()
            isSelecting = false
            loadSessions()
            backupStatusMessage = "Restored encrypted backup from \(meta.createdAtUTC) (schema v\(meta.schemaVersion))."
            checkingRestore = true
            Task { @MainActor in
                await alarms.reconcileSession(sessionRepo, reason: .manualRetry, forceReschedule: true)
                checkingRestore = false
                showAlarmResult = true
            }
        } catch {
            if error as? EncryptedBackupError == .recoveryRequired {
                container?.doseCoordinator.invalidateAfterRestore()
                sessionRepo.reloadAfterRestore()
            }
            backupErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - Session Delete Row
struct SessionDeleteRow: View {
    let session: SessionSummary
    let isSelecting: Bool
    let isSelected: Bool
    let onToggle: () -> Void
    
    var body: some View {
        HStack {
            if isSelecting {
                Button(action: onToggle) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(isSelected ? .blue : .gray)
                }
                .buttonStyle(.plain)
            }
            
            VStack(alignment: .leading, spacing: 4) {
                Text(formattedDate)
                    .font(.subheadline.bold())
                
                HStack(spacing: 12) {
                    if session.dose1Time != nil || session.dose1UnknownTime {
                        HStack(spacing: 2) {
                            Image(systemName: "1.circle.fill")
                                .font(.caption2)
                            Text(session.dose1TimeNote ?? session.exactDose1Time?.formatted(date: .omitted, time: .shortened) ?? "—")
                                .font(.caption)
                        }
                        .foregroundColor(.green)
                    }
                    
                    if session.dose2Time != nil || session.dose2UnknownTime {
                        HStack(spacing: 2) {
                            Image(systemName: "2.circle.fill")
                                .font(.caption2)
                            Text(session.dose2TimeNote ?? session.exactDose2Time?.formatted(date: .omitted, time: .shortened) ?? "—")
                                .font(.caption)
                        }
                        .foregroundColor(.green)
                    } else if session.skipped {
                        Text("Skipped")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    
                    if session.eventCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "list.bullet")
                                .font(.caption2)
                            Text("\(session.eventCount)")
                                .font(.caption)
                        }
                        .foregroundColor(.blue)
                    }
                }
            }
            
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                onToggle()
            }
        }
    }
    
    private var formattedDate: String {
        // Convert session date string to formatted display
        if let date = AppFormatters.sessionDate.date(from: session.sessionDate) {
            return AppFormatters.shortWeekday.string(from: date)
        }
        return session.sessionDate
    }
}
