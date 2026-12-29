import SwiftUI
import UniformTypeIdentifiers
import DoseCore

private struct SupplyFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw SupplyStorageError.invalid }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SupplySettingsView: View {
    var showsBottleManagement = true
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var mode: SupplyReminderDateMode = .beforeRunningOut
    @State private var sourceDate = Date()
    @State private var reminderTime = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var leadDays = 7
    @State private var exportFile = SupplyFile(data: Data())
    @State private var exporting = false
    @State private var importing = false
    @State private var fileMessage: String?
    @State private var showConfirmation = false
    @State private var pendingRestore: SupplyBackup?
    @State private var bottleToDelete: UUID?
    @State private var deletingReminder = false
    @State private var didLoadDraft = false

    private var draft: SupplyReminderEntry {
        let calendar = Calendar(identifier: .gregorian)
        let day = calendar.dateComponents([.year, .month, .day], from: sourceDate)
        let time = calendar.dateComponents([.hour, .minute], from: reminderTime)
        var entry = SupplyReminderEntry(year: day.year!, month: day.month!, day: day.day!, hour: time.hour!, minute: time.minute!)
        entry.mode = mode
        entry.leadDays = leadDays
        if mode == .beforeRunningOut {
            entry.timeZonePolicy = "entered-time-zone-v1"
            entry.enteredTimeZoneIdentifier = TimeZone.current.identifier
        }
        return entry
    }

    private var previewCallDay: String? {
        guard let estimate = service.estimate, estimate.status == .available else { return nil }
        return SupplyCivilDay.addDays(-leadDays, to: estimate.firstShortDay)
    }

    private var previewFireDate: Date? {
        if mode == .beforeRunningOut {
            guard let day = previewCallDay,
                  let parts = SupplyCivilDay.dateComponents(from: day) else { return nil }
            var dynamic = draft
            dynamic.mode = .reminderDate
            dynamic.year = parts.year
            dynamic.month = parts.month
            dynamic.day = parts.day
            return dynamic.fireDate(in: .current)
        }
        return draft.fireDate(in: .current)
    }

    var body: some View {
        Form {
            if showsBottleManagement {
                Section { NavigationLink("Bottles & supply") { BottleSupplyManagementView() } }
            }
            Section {
                Picker("Calculate from", selection: $mode) {
                    Text("Before running out (est.)").tag(SupplyReminderDateMode.beforeRunningOut)
                    Text("Last received + 21 days").tag(SupplyReminderDateMode.receivedDate)
                    Text("Reminder date I choose").tag(SupplyReminderDateMode.reminderDate)
                    Text("Cycle end minus lead days").tag(SupplyReminderDateMode.cycleEnd)
                }
                .accessibilityIdentifier("supply-reminder-mode")
                if mode == .beforeRunningOut {
                    Stepper("Lead time: \(leadDays) days", value: $leadDays, in: 0...365)
                    if let day = previewCallDay {
                        Text("Estimated call-by date: \(formatSupplyCivilDay(day))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if service.doseHistoryUnavailable {
                        Text("Could not read dose history to estimate a call-by date.")
                            .font(.caption)
                        Button("Retry reading history") { Task { await service.reconcile() } }
                            .disabled(service.isBusy)
                    } else {
                        Text("Run Check my supply first to calculate a call-by date.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if mode == .receivedDate {
                    DatePicker("Last received", selection: $sourceDate, in: ...Date(), displayedComponents: .date)
                } else {
                    DatePicker(mode == .cycleEnd ? "Cycle ends" : "Remind me on", selection: $sourceDate, displayedComponents: .date)
                }
                if mode == .cycleEnd { Stepper("Lead time: \(leadDays) days", value: $leadDays, in: 0...365) }
                DatePicker("Reminder time", selection: $reminderTime, displayedComponents: .hourAndMinute)
                if let fire = previewFireDate {
                    Text("Remind me: \(fire.formatted(date: .complete, time: .shortened))")
                        .accessibilityIdentifier("supplyReminderPreview")
                    if fire <= Date() { Text("This date has arrived. Choose a later reminder date to schedule an alert.") }
                } else if mode != .beforeRunningOut || service.estimate?.status == .available {
                    Text("This local time does not exist. Choose another time.")
                }
                Button("Save order reminder") { Task { _ = await service.save(draft) } }
                    .accessibilityIdentifier("saveSupplyReminder")
                    .disabled(service.isBusy || (mode == .beforeRunningOut && service.estimate?.status != .available) || (previewFireDate.map { $0 <= Date() } ?? true))
            } header: { Text("Order reminder") } footer: {
                Text("Default lead time is 7 days at 9:00 AM, keeping the time zone you set it in. Uses standard iOS notifications, subject to sound and Focus settings. DoseTap does not place an order.")
            }

            if let earlier = service.suggestedEarlierCallByDay {
                Section("Earlier call-by suggested") {
                    Text("Your current estimate runs low earlier than your saved reminder. Suggested call-by: \(formatSupplyCivilDay(earlier)).")
                        .font(.caption)
                    Button("Use earlier date") {
                        Task { _ = await service.adoptEarlierCallByDate(earlier) }
                    }
                    .accessibilityIdentifier("supplyUseEarlierDate")
                }
            }

            Section("Saved reminder status") {
                Text(service.status).accessibilityIdentifier("supplyReminderStatus")
                if let followUp = service.followUpStatus {
                    Text(followUp)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("supplyFollowUpStatus")
                }
                if service.isBusy { ProgressView("Checking…") }
                if service.backup?.reminder != nil || service.followUpStatus != nil {
                    Button("Retry scheduling") { Task { await service.reconcile(requestPermission: true) } }
                    if service.needsSettings {
                        Button("Open notification settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                }
                if service.backup?.reminder != nil {
                    Button("Mark handled") { Task { await service.setHandledOrDisabled(handled: true) } }
                    Button("Disable reminder") { Task { await service.setHandledOrDisabled(handled: false) } }
                    Button("Delete reminder and its history", role: .destructive) {
                        deletingReminder = true; showConfirmation = true
                    }
                    Text("Handled means you acknowledged this reminder. It does not confirm an order. To reschedule or re-enable, choose a date above and save.")
                        .font(.footnote)
                }
            }.disabled(service.isBusy)

            if showsBottleManagement {
                Section("Bottle openings — optional") {
                    SupplyBottleButton()
                    if let records = service.backup?.bottleStarts, !records.isEmpty {
                        ForEach(records.filter { $0.receiptID == nil && $0.voidedAt == nil }.sorted { $0.openedAt > $1.openedAt }) { record in
                            VStack(alignment: .leading) {
                                Text("Started: \(record.openedAt.formatted(date: .abbreviated, time: .shortened))")
                                if service.backup?.quantityEntries?.contains(where: { $0.bottleID == record.id }) == true {
                                    NavigationLink("Review amount and corrections") { BottleSupplyManagementView() }
                                        .font(.footnote)
                                } else {
                                    Button("Delete this bottle record", role: .destructive) {
                                        bottleToDelete = record.id; showConfirmation = true
                                    }.font(.footnote)
                                }
                            }
                        }
                    } else { Text("No bottle openings recorded.") }
                    Text("Unlinked openings do not change stock. Starting a tracked bottle reduces the unopened count. Neither action changes your reminder or dose records.").font(.footnote)
                }.disabled(service.isBusy)
            }

            if let history = service.backup?.reminder?.history, !history.isEmpty {
                Section("Previous reminder entries") {
                    ForEach(history.reversed(), id: \.revision) { entry in
                        VStack(alignment: .leading) {
                            Text("\(entry.year.description)-\(entry.month)-\(entry.day), \(entry.hour):\(String(format: "%02d", entry.minute))")
                            Text("\(entry.mode == .beforeRunningOut ? "Before running out − \(entry.leadDays) days" : entry.mode == .receivedDate ? "Last received + 21 days" : entry.mode == .cycleEnd ? "Cycle end − \(entry.leadDays) days" : "Direct reminder date") · \(entry.source)")
                            Text(entry.changedAt.formatted(date: .abbreviated, time: .shortened))
                        }.font(.footnote)
                    }
                }
            }
            Section("Supply backup") {
                Button("Export supply records") {
                    do {
                        exportFile = SupplyFile(data: try JSONEncoder().encode(service.backup ?? SupplyBackup()))
                        exporting = true
                    } catch { fileMessage = error.localizedDescription }
                }.disabled(service.backup == nil)
                Button("Restore supply records…") { importing = true }
                Text("Includes the reminder and its history, received bottles, openings, and retained corrections. Restore replaces these supply records only. Keep exported files private.").font(.footnote)
                if let fileMessage { Text(fileMessage) }
            }.disabled(service.isBusy)
        }
        .navigationTitle("Supply & reminders")
        .task {
            await service.reconcile()
            if service.backup != nil && !didLoadDraft { loadDraft(); didLoadDraft = true }
        }
        .onChange(of: service.backup) { value in
            if value != nil && !didLoadDraft { loadDraft(); didLoadDraft = true }
        }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json, defaultFilename: "DoseTap-supply") { result in
            if case .failure(let error) = result { fileMessage = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                let value = try SupplyBackupFileCodec.decode(contentsOf: url)
                pendingRestore = value; showConfirmation = true
            } catch { fileMessage = "Restore failed: \(error.localizedDescription)" }
        }
        .confirmationDialog("Confirm supply change", isPresented: $showConfirmation, titleVisibility: .visible) {
            if let restored = pendingRestore {
                Button("Replace supply records", role: .destructive) {
                    Task { if await service.change(requestPermission: true, { $0 = restored }) { loadDraft() } }
                }
            } else if let id = bottleToDelete {
                Button("Delete bottle record", role: .destructive) {
                    Task { await service.change { $0.bottleStarts.removeAll { $0.id == id } } }
                }
            } else if deletingReminder {
                Button("Delete reminder", role: .destructive) { Task { await service.change { $0.reminder = nil } } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Medication and sleep history will be preserved.") }
        .onChange(of: showConfirmation) { shown in
            if !shown { pendingRestore = nil; bottleToDelete = nil; deletingReminder = false }
        }
    }

    private func loadDraft() {
        guard let entry = service.backup?.reminder?.current else { return }
        mode = entry.mode; leadDays = entry.leadDays
        let calendar = Calendar(identifier: .gregorian)
        sourceDate = calendar.date(from: DateComponents(year: entry.year, month: entry.month, day: entry.day, hour: 12)) ?? sourceDate
        reminderTime = calendar.date(bySettingHour: entry.hour, minute: entry.minute, second: 0, of: Date()) ?? reminderTime
    }
}

struct PreSleepBottleSection: View {
    var isHistoryMode: Bool = false
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var showingConfirm = false

    var body: some View {
        QuestionSection(title: "Started a new bottle?", icon: "drop.fill") {
            if isHistoryMode {
                if let latest = service.backup?.activeBottleStart {
                    Text("Last recorded opening: \(latest.openedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .accessibilityIdentifier("preSleepLastBottleOpening")
                } else {
                    Text("No bottle opening recorded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Read-only when editing a past night. Bottle openings are not changed from History.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("preSleepBottleReadOnly")
            } else {
                let isLowOpenBottle = (service.estimate?.openBottleNightsLeft.map { $0 <= 2 } ?? false)
                    || (service.estimate?.status == .available && (service.estimate?.nightsLeft ?? 99) <= 2)
                Button {
                    showingConfirm = true
                } label: {
                    HStack {
                        Label(isLowOpenBottle ? "Open bottle running low · Opened a bottle?" : "Opened a bottle?", systemImage: "plus.circle")
                            .foregroundStyle(isLowOpenBottle ? .orange : .primary)
                        Spacer()
                        Text("Yes")
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.bordered)
                .tint(isLowOpenBottle ? .orange : nil)
                .accessibilityIdentifier("preSleepStartedNewBottle")
                .sheet(isPresented: $showingConfirm) {
                    BottleTrackingEntrySheet(receiving: false)
                        .nightModePresentation()
                }
                if let latest = service.backup?.activeBottleStart {
                    Text("Last recorded opening: \(latest.openedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .accessibilityIdentifier("preSleepLastBottleOpening")
                }
                Text("Optional. Saved when you confirm, even if you skip this check. Your reorder date stays the same.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SupplyBottleButton: View {
    @ObservedObject private var service = SupplyReminderService.shared
    var accessibilityID = "startedNewBottle"
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: { Label("Started a new bottle", systemImage: "plus.circle") }
            .accessibilityIdentifier(accessibilityID)
            .sheet(isPresented: $showing) {
                NavigationStack { BottleSupplyManagementView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showing = false } } } }
                    .nightModePresentation()
            }
    }
}
