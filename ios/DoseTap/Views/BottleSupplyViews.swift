import SwiftUI
import DoseCore

/// One checked read of source supply plus a read-only history projection.
@MainActor
final class BottleSupplyModel: ObservableObject {
    @Published var supply: SupplyBackup?
    @Published var usage: SupplyUsageSummary?
    @Published var estimate: SupplyEstimate?
    @Published var error: String?
    @Published var doseEvidence: [SupplyDoseEvidence]?
    var remainingMg: Int? {
        guard let supply else { return nil }
        let quantityBalance = supply.activeBottleStart.flatMap { supply.remainingBottleMg($0.id) }
        if let latestCheck = supply.latestShelfCheck {
            let latestQuantityRecorded = (supply.quantityEntries ?? [])
                .filter { $0.voidedAt == nil }
                .map(\.recordedAt)
                .max() ?? .distantPast
            if latestCheck.recordedAt >= latestQuantityRecorded {
                return estimate?.estimatedOpenBottleMg ?? latestCheck.openBottle.knownMg
            }
        }
        return quantityBalance
    }
    var refillNotice: String? {
        guard let value = supply, value.activeBottleStart?.receiptID != nil,
              value.trackedUnopenedBottleCount == 0 else { return nil }
        return (usage?.recordedNights ?? 0) >= 3
            ? "Third recorded night reached: contact your pharmacy about your next supply."
            : "Last tracked bottle: plan your next supply."
    }
    private let repository: SessionRepository
    init(repository: SessionRepository? = nil) { self.repository = repository ?? .shared }
    func refresh(now: Date = Date()) {
        supply = nil; usage = nil; estimate = nil; error = nil; doseEvidence = nil
        do {
            let value = try repository.loadSupply()
            supply = value
            if let active = value.activeBottleStart {
                usage = try repository.supplyUsage(since: active.openedAt, through: now)
            }
            let nights = try repository.supplyNightDoseRecords()
            let lead = value.reminder?.current.leadDays ?? SupplyEstimateEngine.defaultLeadDays
            estimate = SupplyEstimateEngine.estimate(
                supply: value,
                nightRecords: nights,
                todayDay: SupplyCivilDay.dosingNightDay(for: now),
                now: now,
                leadDays: lead
            )
        } catch { self.error = "Bottle usage is unavailable. Your records have not been changed. Retry or review supply history." }
        do { doseEvidence = try repository.supplyDoseEvidence() }
        catch { self.error = "Linked-dose verification is unavailable. Your supply records were not changed. Retry before relying on allocations." }
    }
}

struct BottleSupplyCard: View {
    @StateObject private var model = BottleSupplyModel()
    @ObservedObject private var repo = SessionRepository.shared
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var showing = false
    @State private var showingAmounts = false
    @State private var showingCheck = false
    @State private var showingExpectedDelivery = false
    @State private var showingDeliveryArrived = false
    @State private var showingStartBottle = false
    @State private var showHowEstimated = false

    private var isActiveNightMode: Bool {
        repo.dose1Time != nil && repo.dose2Time == nil
    }

    var body: some View {
        Group {
            if isActiveNightMode {
                Button { showing = true } label: {
                    HStack {
                        Text(compactNightSummary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
                .accessibilityIdentifier("manage-bottle-supply")
            } else {
                fullCardBody
            }
        }
        .onAppear { model.refresh() }
        .onReceive(repo.sessionDidChange) { _ in model.refresh() }
        .sheet(isPresented: $showing, onDismiss: { model.refresh() }) {
            NavigationStack { BottleSupplyManagementView().toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { showing = false } }
            } }
            .nightModePresentation()
        }
        .sheet(isPresented: $showingAmounts, onDismiss: { model.refresh() }) {
            NavigationStack { BottleQuantityView().toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { showingAmounts = false } }
            } }
            .nightModePresentation()
        }
        .sheet(isPresented: $showingCheck, onDismiss: { model.refresh() }) {
            SupplyCheckSheet().nightModePresentation()
        }
        .sheet(isPresented: $showingExpectedDelivery, onDismiss: { model.refresh() }) {
            SupplyExpectedDeliverySheet().nightModePresentation()
        }
        .sheet(isPresented: $showingDeliveryArrived, onDismiss: { model.refresh() }) {
            SupplyDeliveryArrivedSheet().nightModePresentation()
        }
        .sheet(isPresented: $showingStartBottle, onDismiss: { model.refresh() }) {
            BottleTrackingEntrySheet(receiving: false).nightModePresentation()
        }
    }

    private var compactNightSummary: String {
        if let est = model.estimate, est.status == .available {
            return "Supply · \(est.isAtLeast ? "at least " : "about ")\(est.nightsLeft) nights"
        }
        if let remaining = model.remainingMg {
            return "Supply · \(supplyGrams(remaining)) in bottle"
        }
        if let unopened = model.supply?.effectiveSealedBottleCount {
            return "Supply · \(unopened) unopened"
        }
        return "Supply"
    }

    private var fullCardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showing = true } label: {
                HStack {
                    Label("Bottle & supply", systemImage: "cross.case").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
            }.accessibilityIdentifier("manage-bottle-supply")
                .accessibilityHint("Review bottle amounts, unopened stock and bottle openings.")

            if let est = model.estimate, est.status == .available {
                Text("\(est.isAtLeast ? "At least" : "About") \(est.nightsLeft) nights")
                    .font(.title2.bold())
                    .accessibilityIdentifier("bottle-card-nights-left")
                Text(est.isCallDueToday ? "Call pharmacy today" : "Call pharmacy by \(formatSupplyCivilDay(est.callByDay))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(est.isCallDueToday ? .orange : .accentColor)
                    .accessibilityIdentifier("bottle-card-call-by")
                let d2Part = est.planDose2Mg > 0 ? " + \(supplyGrams(est.planDose2Mg))" : ""
                Text("\(supplyGrams(est.nightlyPlanMg)) a night (\(supplyGrams(est.planDose1Mg))\(d2Part))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if est.isStale {
                    Button { showingCheck = true } label: {
                        Text("Last checked \(est.anchorDay.map(formatSupplyCivilDay) ?? "a while ago") · Check what you have")
                            .font(.caption.bold())
                    }
                    .accessibilityIdentifier("bottle-card-stale-check")
                }
                DisclosureGroup("How estimated", isExpanded: $showHowEstimated) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(est.anchorDescription)
                        Text("Logged nights: \(est.loggedNightsCounted) · Unlogged assumed used: \(est.unloggedNightsAssumedUsed)")
                        if est.lossesSubtractedMg > 0 {
                            Text("Reported losses deducted: \(supplyGrams(est.lossesSubtractedMg))")
                        }
                        ForEach(est.missingNotes, id: \.self) { note in
                            Text("• \(note)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .font(.caption)
                .accessibilityIdentifier("bottle-card-how-estimated")
            }

            refillWorkflowBanner

            if let est = model.estimate, est.status == .available, est.openBottleShouldBeEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your estimate has reached zero. Did you open another bottle?")
                        .font(.caption.bold())
                        .accessibilityIdentifier("bottle-card-should-be-empty")
                    Button("Review new bottle") { showingStartBottle = true }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(service.isBusy)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }

            if let supply = model.supply {
                if let remaining = model.remainingMg {
                    BottleQuantityEstimate(remaining: remaining, accessibilityPrefix: "bottle-card")
                } else {
                    Text("Amount remaining: not recorded").font(.subheadline.bold())
                        .accessibilityIdentifier("bottle-card-quantity-missing")
                    Text("Enter the amount in your bottle to see the remaining grams. Nights since opening cannot establish the amount left.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(supply.effectiveSealedBottleCount.map { "Unopened bottles: \($0)" } ?? "Unopened bottles: not recorded")
                    .font(.subheadline).accessibilityIdentifier("bottle-card-unopened")
                if let fire = service.scheduledFireDate, !service.isReminderDue {
                    HStack {
                        Text("Reminder \(fire.formatted(date: .abbreviated, time: .shortened))")
                        Spacer()
                        Text(service.status.hasPrefix("Scheduled:") ? "Scheduled" : "Needs attention")
                            .foregroundStyle(service.status.hasPrefix("Scheduled:") ? .green : .orange)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bottle-card-reminder-status")
                }
                HStack(spacing: 12) {
                    Button("Edit supply") { showingCheck = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("bottle-card-check-supply")
                    if supply.activeBottleStart != nil {
                        Button(model.remainingMg == nil ? "Set bottle amount" : "Review amounts & prepared doses") { showingAmounts = true }
                            .font(.caption)
                            .accessibilityIdentifier("bottle-card-amounts")
                    }
                }
            }
            if model.supply?.activeBottleStart != nil {
                Text(model.usage.map { "Recorded dosing nights since opening: \($0.recordedNights)" } ?? "Dosing-night count unavailable")
                    .font(.caption).foregroundStyle(.secondary)
                if let usage = model.usage, usage.excludedRows > 0 {
                    Text("\(usage.excludedRows) dose records need review and were excluded.").font(.caption)
                }
                if let notice = model.refillNotice { Text(notice).font(.subheadline.bold()) }
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button("Retry bottle information") { model.refresh() }
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal)
    }

    @ViewBuilder
    private var refillWorkflowBanner: some View {
        let wf = model.supply?.refillWorkflow
        let today = SupplyCivilDay.dayString(for: Date())
        let isSnoozed = wf?.snoozedUntilDay.map { $0 > today } ?? false
        if wf?.phase == .deliveryExpected, let expected = wf?.expectedDeliveryDay {
            let isLate = expected < today
            VStack(alignment: .leading, spacing: 6) {
                Text(isLate ? "Delivery late · check with pharmacy" : "Delivery expected \(formatSupplyCivilDay(expected))")
                    .font(.subheadline.bold())
                    .foregroundStyle(isLate ? .orange : .accentColor)
                    .accessibilityIdentifier("bottle-card-delivery-status")
                Button("Delivery arrived") { showingDeliveryArrived = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityIdentifier("bottle-card-delivery-arrived")
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((isLate ? Color.orange : Color.accentColor).opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        } else if wf?.phase == .called {
            VStack(alignment: .leading, spacing: 6) {
                Text("Pharmacy called")
                    .font(.subheadline.bold())
                    .accessibilityIdentifier("bottle-card-called-status")
                HStack(spacing: 8) {
                    Button("Delivery expected…") { showingExpectedDelivery = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("Delivery arrived") { showingDeliveryArrived = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        } else if !isSnoozed && (service.isReminderDue || (model.estimate?.status == .available && model.estimate?.isCallDueToday == true)) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Call pharmacy today")
                    .font(.subheadline.bold())
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("bottle-card-call-due")
                if let est = model.estimate, est.status == .available {
                    Text("About \(est.nightsLeft) nights left")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("I called") {
                        Task { _ = await service.markPharmacyCalled() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityIdentifier("bottle-card-mark-called")
                    Button("Tomorrow") {
                        Task { _ = await service.snoozeReminderOneDay() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("bottle-card-snooze-tomorrow")
                }
                .disabled(service.isBusy)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        }
    }

}

private struct BottleSupplySummary: View {
    @ObservedObject var model: BottleSupplyModel
    var body: some View {
        if let value = model.supply {
            if let active = value.activeBottleStart {
                if let id = active.receiptID, let receipt = value.receipts?.first(where: { $0.id == id }),
                   let ordinal = value.currentReceiptOrdinal {
                    Text("Current bottle: \(ordinal) of \(receipt.count) added in this entry")
                        .accessibilityIdentifier("bottle-current")
                } else { Text("Current opening is unlinked. Stock-based notices are unavailable for this bottle; use a calendar reminder.") }
                Text("Opened \(active.openedAt.formatted(date: .abbreviated, time: .shortened))").font(.caption)
                if let usage = model.usage {
                    Text("Recorded dosing nights since opening: \(usage.recordedNights)")
                        .accessibilityIdentifier("bottle-night-count")
                    if usage.excludedRows > 0 {
                        Text("\(usage.excludedRows) dose rows need identity review and are excluded.").font(.caption)
                    }
                }
                if let notice = model.refillNotice {
                    Label(notice, systemImage: "exclamationmark.bubble")
                        .font(.subheadline.bold()).accessibilityIdentifier("bottle-refill-notice")
                }
            } else { Text("No current bottle opening recorded.") }
            if let unopened = value.effectiveSealedBottleCount {
                Text("Tracked unopened bottles: \(unopened)").accessibilityIdentifier("bottle-unopened-count")
            } else { Text("Unopened bottle count not recorded.") }
            if let check = value.latestShelfCheck {
                Text("Last shelf check: \(check.checkedAt.formatted(date: .abbreviated, time: .omitted)) · Open: \(check.openBottle.displayLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bottle-last-shelf-check")
            }
            if let plan = value.activeDosePlan(on: SupplyCivilDay.dosingNightDay(for: Date())) {
                let d2 = plan.dose2Mg > 0 ? " + \(supplyGrams(plan.dose2Mg))" : " (single dose)"
                Text("Plan: \(supplyGrams(plan.nightlyTotalMg))/night (\(supplyGrams(plan.dose1Mg))\(d2))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bottle-current-plan")
            }
            if let remaining = model.remainingMg { BottleQuantityEstimate(remaining: remaining, accessibilityPrefix: "bottle-summary") }
            else { Text("Doses remaining: not available — set a confirmed amount and record preparations.").font(.caption).foregroundStyle(.secondary) }
        }
        if let error = model.error {
            Text(error).foregroundStyle(.secondary)
            Button("Retry bottle information") { model.refresh() }
        }
    }
}

/// The ten-second shortcut expires without removing a row under the user's finger.
struct RecentBottleOpening {
    let id: UUID
    let savedAt: ContinuousClock.Instant

    func allowsQuickUndo(at now: ContinuousClock.Instant) -> Bool {
        now >= savedAt && savedAt.duration(to: now) < .seconds(10)
    }
}

struct BottleSupplyManagementView: View {
    @StateObject private var model = BottleSupplyModel()
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var receive = false
    @State private var start = false
    @State private var showingCheck = false
    @State private var showingLoss = false
    @State private var bottleToCorrect: SupplyBottleStart?
    @State private var recentOpening: RecentBottleOpening?
    @State private var undoOpening: UUID?
    @State private var undoReceipt: UUID?
    @State private var undoLoss: UUID?
    @State private var confirmingUndo = false
    @State private var confirmingResetInventory = false
    @State private var message: String?
    var body: some View {
        Form {
            if let recent = recentOpening, recent.id == model.supply?.activeBottleStart?.id {
                Section {
                    HStack {
                        Text("Bottle opening saved")
                            .font(.subheadline.bold())
                        Spacer()
                        Button("Undo") {
                            guard recent.allowsQuickUndo(at: .now) else {
                                undoOpening = recent.id
                                undoReceipt = nil
                                undoLoss = nil
                                confirmingUndo = true
                                return
                            }
                            let time = Date()
                            Task {
                                let ok = await service.change { try $0.voidBottleStart(id: recent.id, at: time, now: time) }
                                message = ok ? "Opening undone. Medication records were unchanged." : service.status
                                model.refresh()
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(service.isBusy)
                        .accessibilityIdentifier("bottle-recent-undo")
                    }
                }
            }
            Section("Current supply") { BottleSupplySummary(model: model) }
            Section("Quick actions") {
                Button("Check my supply") { showingCheck = true }
                    .accessibilityIdentifier("supply-check-open")
                Button("Add unopened bottles") { receive = true }.accessibilityIdentifier("bottle-receive")
                Button("Start a bottle") { start = true }.accessibilityIdentifier("bottle-start")
                Button("Report a loss") { showingLoss = true }
                    .accessibilityIdentifier("supply-report-loss")
                NavigationLink("Amounts & prepared doses") { BottleQuantityView() }
                    .accessibilityIdentifier("bottle-quantities")
                NavigationLink("Set a calendar order reminder") { SupplySettingsView(showsBottleManagement: false) }
                    .accessibilityIdentifier("bottle-calendar-reminder")
                Text("Check my supply records sealed bottles, your open bottle, and your nightly gram plan without inventing openings or deliveries.").font(.footnote)
                Text("Starting another bottle replaces the current opening for display; it does not claim the previous bottle was empty.").font(.footnote)
            }.disabled(service.isBusy || model.supply == nil)
            if let value = model.supply {
                Section("Bottle openings") {
                    ForEach(value.bottleStarts.sorted { $0.openedAt > $1.openedAt }) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.openedAt.formatted(date: .abbreviated, time: .shortened))
                            Text(openingSubtitle(item)).font(.caption).foregroundStyle(.secondary)
                            if item.voidedAt == nil {
                                HStack(spacing: 12) {
                                    Button("Correct date") { bottleToCorrect = item }
                                        .font(.caption)
                                        .accessibilityIdentifier("bottle-correct-date-\(item.id)")
                                    if item.id == value.activeBottleStart?.id {
                                        Button("Undo this opening", role: .destructive) {
                                            undoOpening = item.id; undoReceipt = nil; undoLoss = nil; confirmingUndo = true
                                        }
                                        .font(.caption)
                                    }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                if let losses = value.losses, !losses.isEmpty {
                    Section("Reported losses") {
                        ForEach(losses.sorted { $0.occurredAt > $1.occurredAt }) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(item.kind.title) · \(item.kind == .damagedSealedBottle ? "\(item.bottleCount) bottle(s)" : supplyGrams(item.amountMg))")
                                Text("\(item.reason) · \(item.occurredAt.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
                                if item.voidedAt != nil {
                                    Text("Voided — retained in history").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Button("Undo this loss", role: .destructive) {
                                        undoLoss = item.id; undoOpening = nil; undoReceipt = nil; confirmingUndo = true
                                    }
                                    .font(.caption)
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
                Section("Unopened bottles added to tracking") {
                    ForEach((value.receipts ?? []).sorted { $0.receivedAt > $1.receivedAt }) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(item.count) bottles · \(item.receivedAt.formatted(date: .abbreviated, time: .omitted))")
                            Text(item.voidedAt == nil ? "Unopened stock added; may be part of a delivery" : "Voided — retained in history").font(.caption)
                            if item.voidedAt == nil && !value.bottleStarts.contains(where: { $0.receiptID == item.id && $0.voidedAt == nil }) {
                                Button("Undo this receipt", role: .destructive) { undoReceipt = item.id; undoOpening = nil; undoLoss = nil; confirmingUndo = true }
                            }
                        }
                    }
                }
                Section {
                    Button("Clear bottle & supply inventory…", role: .destructive) {
                        confirmingResetInventory = true
                    }
                    .accessibilityIdentifier("bottle-reset-inventory")
                    Text("Starts bottle tracking fresh without deleting your medication doses, sleep logs, or check-ins.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Start fresh")
                }
            }
            if let message { Section { Text(message) } }
        }.navigationTitle("Bottles & supply")
            .onAppear { model.refresh() }
            .onChange(of: service.backup) { _ in model.refresh() }
            .sheet(isPresented: $showingCheck, onDismiss: { model.refresh() }) {
                SupplyCheckSheet().nightModePresentation()
            }
            .sheet(isPresented: $showingLoss, onDismiss: { model.refresh() }) {
                SupplyLossSheet().nightModePresentation()
            }
            .sheet(item: $bottleToCorrect, onDismiss: { model.refresh() }) { bottle in
                CorrectOpeningDateSheet(bottle: bottle).nightModePresentation()
            }
            .sheet(isPresented: $receive, onDismiss: { model.refresh() }) {
                BottleTrackingEntrySheet(receiving: true).nightModePresentation()
            }
            .sheet(isPresented: $start, onDismiss: { model.refresh() }) {
                BottleTrackingEntrySheet(receiving: false, onSavedOpening: { savedID in
                    recentOpening = RecentBottleOpening(id: savedID, savedAt: .now)
                }).nightModePresentation()
            }
            .confirmationDialog("Undo the selected supply record?", isPresented: $confirmingUndo, titleVisibility: .visible) {
                Button("Undo supply record", role: .destructive) {
                    let opening = undoOpening, receipt = undoReceipt, loss = undoLoss, time = Date()
                    Task {
                        let success = await service.change { value in
                            if let opening { try value.voidBottleStart(id: opening, at: time, now: time) }
                            if let receipt { try value.voidReceipt(id: receipt, at: time, now: time) }
                            if let loss { try value.voidLoss(id: loss, at: time, now: time) }
                        }
                        message = success ? "Supply correction saved. Medication records were unchanged." : service.status
                        model.refresh()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("History is retained. Undoing an opening restores the preceding opening for display and returns that tracked bottle to the unopened count. This does not undo a medication dose.") }
            .confirmationDialog("Clear bottle & supply inventory?", isPresented: $confirmingResetInventory, titleVisibility: .visible) {
                Button("Clear bottles & amounts (keep reminder)", role: .destructive) {
                    Task {
                        let ok = await service.change { $0.resetSupplyInventory(keepReminder: true) }
                        message = ok ? "Bottle & supply inventory cleared. Tap Check my supply to enter what you have now. Dose and sleep history were unchanged." : service.status
                        model.refresh()
                    }
                }
                Button("Clear everything including reminder", role: .destructive) {
                    Task {
                        let ok = await service.change { $0.resetSupplyInventory(keepReminder: false) }
                        message = ok ? "All supply records and reminder cleared. Dose and sleep history were unchanged." : service.status
                        model.refresh()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears receipts, bottle openings, prepared doses, shelf checks, and losses so you can start fresh. Your dose logs, sleep events, and check-ins are never touched.")
            }
            .disabled(service.isBusy)
    }

    private func openingSubtitle(_ item: SupplyBottleStart) -> String {
        if item.voidedAt != nil { return "Voided — retained in history" }
        var parts: [String] = [item.receiptID == nil ? "Unlinked opening" : "Tracked opening"]
        if let level = item.startingLevel, level != .full { parts.append(level.displayLabel) }
        if item.openingDateUnknown == true { parts.append("Date approximate") }
        return parts.joined(separator: " · ")
    }

}

private enum OpeningWhenChoice: String, CaseIterable, Identifiable {
    case tonight, lastNight, earlier, dontKnow
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tonight: return "Tonight"
        case .lastNight: return "Last night"
        case .earlier: return "Earlier…"
        case .dontKnow: return "Don't know"
        }
    }
}

private enum PartialStartChoice: String, CaseIterable, Identifiable {
    case threeQuarters, half, quarter, exact, notSure
    var id: String { rawValue }
    var title: String {
        switch self {
        case .threeQuarters: return "About ¾"
        case .half: return "About ½"
        case .quarter: return "About ¼"
        case .exact: return "Exact g"
        case .notSure: return "Not sure"
        }
    }
}

struct BottleTrackingEntrySheet: View {
    let receiving: Bool
    var onSavedOpening: ((UUID) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var source: SupplyBackup?
    @State private var count = 0
    @State private var occurredAt = Date()
    @State private var whenChoice: OpeningWhenChoice = .tonight
    @State private var isFullBottle: Bool?
    @State private var partialChoice: PartialStartChoice = .notSure
    @State private var exactGramsText = ""
    @State private var previousBottleState = "not_sure"
    @State private var receiptID: UUID?
    @State private var includeDelivery = false
    @State private var deliveryCount = 0
    @State private var deliveryID = UUID()
    @State private var actionID = UUID()
    @State private var recordedAt: Date?
    @State private var showingFixLastDate = false
    @State private var error: String?
    private var available: [SupplyBottleReceipt] {
        (source?.receipts ?? []).filter { item in item.voidedAt == nil &&
            (source?.bottleStarts.filter { $0.receiptID == item.id && $0.voidedAt == nil }.count ?? 0) < item.count }
    }
    private var needsDeliveryCount: Bool {
        !receiving && includeDelivery && available.isEmpty &&
            (source?.effectiveSealedBottleCount == 0 || source?.trackedUnopenedBottleCount == 0)
    }
    private var validCounts: Bool {
        if receiving { return (1...100).contains(count) }
        return !needsDeliveryCount || (1...100).contains(deliveryCount)
    }
    private var previousBottleNotice: String? {
        guard !receiving, let source, let active = source.activeBottleStart,
              let rem = source.remainingBottleMg(active.id), rem > 0 else { return nil }
        if let nightly = source.activeDosePlan(on: SupplyCivilDay.dosingNightDay(for: Date()))?.nightlyTotalMg, nightly > 0, nightly >= (rem + 1) / 2 {
            return nil
        }
        return "Your current bottle has an estimated \(supplyGrams(rem)) remaining. Check the previous opening before starting another bottle."
    }
    private var selectedStartingLevel: SupplyOpenBottleLevel? {
        guard let isFullBottle else { return nil }
        if isFullBottle { return .full }
        switch partialChoice {
        case .threeQuarters: return .threeQuarters
        case .half: return .half
        case .quarter: return .quarter
        case .notSure: return .notSure
        case .exact:
            guard let mg = parseGramsToMg(exactGramsText) else { return nil }
            return .exact(mg: mg)
        }
    }
    private func resolvedOpenedDate(now: Date) -> Date {
        switch whenChoice {
        case .tonight, .dontKnow: return now
        case .lastNight: return Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
        case .earlier: return min(occurredAt, now)
        }
    }

    // A segmented control compresses its labels instead of wrapping them.
    @ViewBuilder private func choices<Value: Hashable>(
        _ label: String, selection: Binding<Value>, options: [(String, Value)], id: String,
        firstIsPrompt: Bool = false
    ) -> some View {
        if textSize >= .xLarge {
            ForEach(options.indices, id: \.self) { index in
                let (title, value) = options[index]
                let isPrompt = firstIsPrompt && index == 0
                let selected = !isPrompt && value == selection.wrappedValue
                Button {
                    selection.wrappedValue = value
                } label: {
                    HStack {
                        Text(isPrompt ? "Clear choice" : title).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .disabled(isPrompt && value == selection.wrappedValue)
                .accessibilityIdentifier("\(id)-\(index)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        } else {
            Picker(label, selection: selection) {
                ForEach(options, id: \.1) { title, value in Text(title).tag(value) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(id)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if receiving {
                    Stepper(count == 0 ? "Choose unopened bottle count" : "Unopened bottles: \(count)", value: $count, in: 0...100).accessibilityIdentifier("bottle-receipt-count")
                    Text("Include only bottles still unopened, even if the delivery contained more. Use their actual received date. Already-open bottles stay unlinked and do not get stock-based notices.")
                    DatePicker("Received on", selection: $occurredAt, in: ...Date(), displayedComponents: .date)
                } else {
                    if let previousBottleNotice {
                        Section {
                            Text("Another bottle, or fix the last one?")
                                .font(.subheadline.bold())
                                .foregroundStyle(.orange)
                                .accessibilityIdentifier("bottle-duplicate-guard")
                            Text(previousBottleNotice)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Fix last opening date") { showingFixLastDate = true }
                                .accessibilityIdentifier("bottle-fix-last-opening")
                        }
                    }
                    Section("When") {
                        choices("When", selection: $whenChoice, options: OpeningWhenChoice.allCases.map { ($0.title, $0) },
                                id: "bottle-when-choice")
                        if whenChoice == .earlier {
                            DatePicker("Opened on", selection: $occurredAt, in: ...Date())
                        }
                    }
                    Section("Was it sealed and full?") {
                        choices("Condition", selection: $isFullBottle,
                                options: [("Choose", nil), ("Yes, 90 g", true), ("Partly used", false)],
                                id: "bottle-full-choice", firstIsPrompt: true)
                        if isFullBottle == false {
                            Picker("Amount in bottle", selection: $partialChoice) {
                                ForEach(PartialStartChoice.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .accessibilityIdentifier("bottle-partial-level")
                            if partialChoice == .exact {
                                TextField("Grams (0–90)", text: $exactGramsText)
                                    .keyboardType(.decimalPad)
                                    .accessibilityIdentifier("bottle-partial-exact-grams")
                            }
                        }
                        Text("Only select full for a sealed 180 mL bottle of XYWAV at 0.5 g/mL. Opening a bottle does not record a dose.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("bottle-full-start-explanation")
                    }
                    Section("The bottle before it") {
                        choices("Previous bottle", selection: $previousBottleState,
                                options: [("Empty", "empty"), ("Some left", "some_left"), ("Not sure", "not_sure")],
                                id: "bottle-previous-state")
                    }
                    if !available.isEmpty {
                        Picker("Use a bottle from", selection: $receiptID) {
                            ForEach(available) { item in
                                Text("\(item.receivedAt.formatted(date: .abbreviated, time: .omitted)) · \(item.count) received").tag(Optional(item.id))
                            }
                        }
                    } else if source?.effectiveSealedBottleCount == 0 || source?.trackedUnopenedBottleCount == 0 {
                        Section {
                            Text("No sealed bottles recorded. Did a delivery arrive?")
                                .font(.subheadline.bold())
                                .accessibilityIdentifier("bottle-zero-sealed-prompt")
                            Toggle("Log a delivery with this opening", isOn: $includeDelivery)
                                .accessibilityIdentifier("bottle-inline-delivery-toggle")
                            if includeDelivery {
                                Stepper(deliveryCount == 0 ? "Choose delivered bottle count" : "Bottles delivered: \(deliveryCount)", value: $deliveryCount, in: 0...100)
                                    .accessibilityIdentifier("bottle-inline-delivery-count")
                            } else {
                                Text("You can still record opening this bottle without logging a delivery.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Button(receiving ? "Save received bottles" : (previousBottleNotice != nil ? "Confirm another bottle" : "Confirm opening")) { save() }
                    .accessibilityIdentifier("bottle-entry-save")
                    .disabled(service.isBusy || source == nil || !validCounts || (!receiving && !available.isEmpty && receiptID == nil) || (!receiving && selectedStartingLevel == nil))
                if let error { Text(error).foregroundStyle(.secondary) }
            }.disabled(service.isBusy)
                .navigationTitle(receiving ? "Received bottles" : "Start a bottle")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(service.isBusy) } }
                .task {
                    do { source = try SessionRepository.shared.loadSupply(); receiptID = available.first?.id }
                    catch { self.error = "Supply could not be read. Close and retry; nothing was saved." }
                }
                .sheet(isPresented: $showingFixLastDate, onDismiss: { dismiss() }) {
                    if let active = source?.activeBottleStart {
                        CorrectOpeningDateSheet(bottle: active).nightModePresentation()
                    }
                }
        }.interactiveDismissDisabled(service.isBusy)
            .onChange(of: occurredAt) { _ in newAttempt() }
            .onChange(of: whenChoice) { _ in newAttempt() }
            .onChange(of: isFullBottle) { _ in newAttempt() }
            .onChange(of: previousBottleState) { _ in newAttempt() }
            .onChange(of: partialChoice) { _ in newAttempt() }
            .onChange(of: exactGramsText) { _ in newAttempt() }
            .onChange(of: count) { _ in newAttempt() }
            .onChange(of: receiptID) { _ in newAttempt() }
            .onChange(of: includeDelivery) { _ in newAttempt() }
            .onChange(of: deliveryCount) { _ in newAttempt() }
    }
    private func newAttempt() { actionID = UUID(); deliveryID = UUID(); recordedAt = nil }
    private func save() {
        guard source != nil, validCounts, receiving || selectedStartingLevel != nil else { return }
        let id = actionID, captured = recordedAt ?? Date(), quantity = count
        let receipt = receiptID, expected = source?.activeBottleStart?.id
        let addDelivery = needsDeliveryCount
        let newDeliveryID = deliveryID, newDeliveryCount = deliveryCount
        let level = selectedStartingLevel ?? .notSure
        let prevState = previousBottleState
        let unknownDate = (whenChoice == .dontKnow)
        let occurred = receiving ? occurredAt : resolvedOpenedDate(now: captured)
        recordedAt = captured
        Task {
            let success = await service.change { value in
                if receiving {
                    let receivedDay = min(Calendar.current.startOfDay(for: occurred), captured)
                    try value.receiveBottles(id: id, count: quantity, receivedAt: receivedDay, recordedAt: captured, now: Date())
                } else {
                    guard value.activeBottleStart?.id == expected || value.activeBottleStart?.id == id else { throw SupplyTrackingError.conflictingIdentity }
                    var targetReceipt = receipt
                    if addDelivery {
                        let receivedDay = min(Calendar.current.startOfDay(for: occurred), captured)
                        try value.receiveBottles(id: newDeliveryID, count: newDeliveryCount, receivedAt: receivedDay, recordedAt: captured, now: Date())
                        targetReceipt = newDeliveryID
                    }
                    if level == .full && prevState == "empty" && !unknownDate && value.version < 4 {
                        try value.startFullXYWAVBottle(id: id, receiptID: targetReceipt, openedAt: occurred, recordedAt: captured, now: Date())
                    } else {
                        try value.startBottleV4(
                            id: id,
                            receiptID: targetReceipt,
                            openedAt: occurred,
                            recordedAt: captured,
                            startingLevel: level,
                            previousBottleState: prevState,
                            openingDateUnknown: unknownDate,
                            now: Date()
                        )
                    }
                }
            }
            if success {
                if !receiving { onSavedOpening?(id) }
                dismiss()
            } else { error = service.status }
        }
    }
}
