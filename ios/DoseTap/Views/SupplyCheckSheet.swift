import SwiftUI
import DoseCore

private enum OpenBottleChoice: String, CaseIterable, Identifiable {
    case unanswered, full, threeQuarters, half, quarter, exact, notSure, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .unanswered: return "Choose level"
        case .full: return "Full"
        case .threeQuarters: return "About ¾"
        case .half: return "½"
        case .quarter: return "¼"
        case .exact: return "Exact g"
        case .notSure: return "Not sure"
        case .none: return "None"
        }
    }
}

struct SupplyPlanDraft {
    var first = ""
    var second = ""
    var singleDose = false

    var isDeferred: Bool { first.isEmpty && second.isEmpty && !singleDose }
    var amounts: (first: Int, second: Int)? {
        guard let d1 = parseGramsToMg(first), (250...9_000).contains(d1) else { return nil }
        if singleDose { return (d1, 0) }
        guard let d2 = parseGramsToMg(second), (1...9_000).contains(d2) else { return nil }
        return (d1, d2)
    }
}

struct SupplyCheckSheet: View {
    var onSaved: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = SupplyReminderService.shared

    @State private var source: SupplyBackup?
    @State private var sealedCount: Int?
    @State private var sealedNotSure = false
    @State private var openChoice: OpenBottleChoice = .unanswered
    @State private var exactGramsText = ""
    @State private var includeOpenedDate = false
    @State private var openedDate = Date()
    @State private var prescription = SupplyPlanDraft()
    @State private var planEffectiveDate = Date()
    @State private var error: String?
    @State private var checkID = UUID()
    @State private var planID = UUID()

    private var openLevel: SupplyOpenBottleLevel? {
        switch openChoice {
        case .unanswered: return nil
        case .none: return SupplyOpenBottleLevel.none
        case .full: return .full
        case .threeQuarters: return .threeQuarters
        case .half: return .half
        case .quarter: return .quarter
        case .notSure: return .notSure
        case .exact:
            guard let mg = parseGramsToMg(exactGramsText) else { return nil }
            return .exact(mg: mg)
        }
    }

    private var canSave: Bool {
        source != nil && (sealedNotSure || (0...100).contains(sealedCount ?? -1)) && openLevel != nil &&
            (prescription.isDeferred || prescription.amounts != nil)
    }

    private var previewSummary: String {
        guard canSave else { return "Check the bottle counts, open level and prescribed amounts." }
        let count = sealedNotSure ? 0 : (sealedCount ?? 0)
        let sealedText = sealedNotSure ? "sealed not sure" : "\(count) sealed"
        let openMg = openLevel?.knownMg
        let openText: String
        switch openChoice {
        case .none: openText = "no open bottle"
        case .notSure: openText = "open amount not sure"
        default:
            openText = openMg.map { "about \(supplyGrams($0)) open" } ?? "enter exact grams"
        }
        let knownTotalMg = count * SupplyQuantity.xywavBottleMg + (openMg ?? 0)
        guard let amounts = prescription.amounts, knownTotalMg > 0 || (!sealedNotSure && openChoice != .notSure)
        else { return "\(sealedText) · \(openText)" }
        let nights = knownTotalMg / (amounts.first + amounts.second)
        let prefix = (sealedNotSure || openChoice == .notSure) ? "at least " : "about "
        return "\(sealedText) + \(openText) = \(prefix)\(supplyGrams(knownTotalMg)) · \(prefix)\(nights) nights"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Use only for XYWAV 0.5 g/mL in 180 mL bottles. Check your label. A full sealed bottle contains 90 g in total.")
                        .font(.footnote)
                        .accessibilityIdentifier("supply-check-product-scope")
                }
                Section("Sealed bottles you can count") {
                    Toggle("Not sure how many sealed", isOn: $sealedNotSure)
                        .accessibilityIdentifier("supply-check-sealed-not-sure")
                    if !sealedNotSure {
                        Picker("Sealed bottles", selection: $sealedCount) {
                            Text("Choose count").tag(nil as Int?)
                            ForEach(0...100, id: \.self) { Text("\($0)").tag(Optional($0)) }
                        }
                        .accessibilityIdentifier("supply-check-sealed-count")
                    }
                }

                Section("Open bottle") {
                    Picker("Open bottle amount", selection: $openChoice) {
                        ForEach(OpenBottleChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("supply-check-open-level")

                    if openChoice == .exact {
                        TextField("Grams in open bottle (0–90)", text: $exactGramsText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("supply-check-exact-grams")
                    }
                    if let mg = openLevel?.knownMg {
                        let ml = Double(mg) / Double(SupplyQuantity.xywavMgPerML)
                        Text("About \(supplyGrams(mg)) = \(ml.formatted(.number.precision(.fractionLength(0...1)))) mL")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if openChoice == .notSure {
                        Text("An unknown open amount is excluded from the estimate.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if openLevel?.hasOpenBottle == true {
                        Toggle("I know when it was opened (optional)", isOn: $includeOpenedDate)
                        if includeOpenedDate {
                            DatePicker("Opened on", selection: $openedDate, in: ...Date(), displayedComponents: .date)
                        }
                    }
                }

                Section("Your plan for the estimate") {
                    Text("Enter the amounts on your prescription. Leave both blank to save only the bottle check and keep any saved plan.")
                        .font(.footnote)
                    LabeledContent("Dose 1 (grams)") {
                        TextField("Dose 1 (grams)", text: $prescription.first, prompt: Text("Amount"))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("supply-check-dose1")
                    }

                    Toggle("Only one dose prescribed", isOn: $prescription.singleDose)
                        .accessibilityIdentifier("supply-check-single-dose")

                    if !prescription.singleDose {
                        LabeledContent("Dose 2 (grams)") {
                            TextField("Dose 2 (grams)", text: $prescription.second, prompt: Text("Amount"))
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("supply-check-dose2")
                        }
                    }

                    if let amounts = prescription.amounts {
                        DatePicker("Plan effective from", selection: $planEffectiveDate, in: ...Date(), displayedComponents: .date)
                        Text("Nightly total for this estimate only · \(supplyGrams(amounts.first + amounts.second))")
                            .font(.caption)
                    }
                }

                Section {
                    Text(previewSummary)
                        .font(.subheadline)
                        .accessibilityIdentifier("supply-check-preview")
                    Button("Save supply check") { save() }
                        .accessibilityIdentifier("supply-check-save")
                        .disabled(service.isBusy || !canSave)
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(service.isBusy)
            .navigationTitle("Your supply")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(service.isBusy)
                }
            }
            .task { loadInitial() }
        }
        .interactiveDismissDisabled(service.isBusy)
    }

    private func loadInitial() {
        do {
            let loaded = try SessionRepository.shared.loadSupply()
            source = loaded
            sealedCount = loaded.effectiveSealedBottleCount.flatMap { (0...100).contains($0) ? $0 : nil }
            if let plan = loaded.activeDosePlan(on: SupplyCivilDay.dayString(for: Date())) {
                prescription.first = String(Double(plan.dose1Mg) / 1000)
                prescription.singleDose = plan.dose2Mg == 0
                prescription.second = plan.dose2Mg == 0 ? "" : String(Double(plan.dose2Mg) / 1000)
            }
            sealedNotSure = loaded.latestShelfCheck != nil && loaded.latestShelfCheck?.sealedBottleCount == nil
            let latestQuantity = loaded.quantityEntries?.filter { $0.voidedAt == nil }.map(\.recordedAt).max()
            if let latest = loaded.latestShelfCheck, latest.recordedAt >= (loaded.activeBottleStart?.recordedAt ?? .distantPast),
               latest.recordedAt >= (latestQuantity ?? .distantPast) {
                switch latest.openBottle {
                case .none: openChoice = .none
                case .full: openChoice = .full
                case .threeQuarters: openChoice = .threeQuarters
                case .half: openChoice = .half
                case .quarter: openChoice = .quarter
                case .notSure: openChoice = .notSure
                case .exact(let mg):
                    openChoice = .exact
                    exactGramsText = String(Double(mg) / 1000.0)
                }
            } else if let active = loaded.activeBottleStart {
                if let mg = loaded.remainingBottleMg(active.id) {
                    switch mg {
                    case SupplyQuantity.xywavBottleMg: openChoice = .full
                    case 67_500: openChoice = .threeQuarters
                    case 45_000: openChoice = .half
                    case 22_500: openChoice = .quarter
                    default:
                        openChoice = .exact
                        exactGramsText = String(Double(mg) / 1000.0)
                    }
                } else {
                    openChoice = .notSure
                }
            }
        } catch {
            self.error = "Supply could not be read. Close and retry; nothing was saved."
        }
    }

    private func save() {
        guard canSave, let level = openLevel else { return }
        let now = Date()
        let day = SupplyCivilDay.dayString(for: now)
        let planDay = SupplyCivilDay.dayString(for: planEffectiveDate)
        let check = SupplyShelfCheck(
            id: checkID,
            checkedAt: now,
            checkedDay: day,
            recordedAt: now,
            sealedBottleCount: sealedNotSure ? nil : sealedCount,
            openBottle: level,
            openBottleOpenedAt: (includeOpenedDate && level.hasOpenBottle) ? min(openedDate, now) : nil
        )
        let plan = prescription.amounts.flatMap { amounts -> SupplyDosePlanEntry? in
            let saved = source?.activeDosePlan(on: planDay)
            if saved?.dose1Mg == amounts.first && saved?.dose2Mg == amounts.second { return nil }
            return SupplyDosePlanEntry(id: planID, dose1Mg: amounts.first, dose2Mg: amounts.second, effectiveDay: planDay, recordedAt: now)
        }
        Task {
            let ok = await service.change { value in
                guard value == source else { throw SupplyV4Error.conflict }
                try value.recordShelfCheck(check, plan: plan, now: now)
            }
            if ok {
                onSaved?()
                dismiss()
            } else {
                error = service.status
            }
        }
    }
}

struct SupplyLossSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = SupplyReminderService.shared

    @State private var kind: SupplyLossKind = .bottleSpill
    @State private var bottleCount = 0
    @State private var gramsText = ""
    @State private var selectedReason = "Spilled while measuring"
    @State private var occurredAt = Date()
    @State private var lossID = UUID()
    @State private var error: String?

    private let reasonChips: [String] = [
        "Dropped",
        "Damaged seal",
        "Spilled while measuring",
        "Expired (>24h)",
        "Other"
    ]

    private var parsedAmountMg: Int? {
        if kind == .damagedSealedBottle {
            guard bottleCount > 0 else { return nil }
            return bottleCount * SupplyQuantity.xywavBottleMg
        }
        guard let mg = parseGramsToMg(gramsText), mg > 0 else { return nil }
        return mg
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("What happened") {
                    Picker("Loss type", selection: $kind) {
                        ForEach(SupplyLossKind.allCases, id: \.self) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .accessibilityIdentifier("supply-loss-kind")

                    if kind == .damagedSealedBottle {
                        Stepper(bottleCount == 0 ? "Choose bottles lost" : "Sealed bottles lost: \(bottleCount)", value: $bottleCount, in: 0...100)
                            .accessibilityIdentifier("supply-loss-bottle-count")
                    } else {
                        TextField("Amount lost (grams)", text: $gramsText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("supply-loss-grams")
                    }
                }

                Section("Reason") {
                    Picker("Reason", selection: $selectedReason) {
                        ForEach(reasonChips, id: \.self) { chip in
                            Text(chip).tag(chip)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("supply-loss-reason")
                }

                Section {
                    DatePicker("When", selection: $occurredAt, in: ...Date())
                    Button("Save loss") { save() }
                        .accessibilityIdentifier("supply-loss-save")
                        .disabled(service.isBusy || parsedAmountMg == nil)
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(service.isBusy)
            .navigationTitle("Report a loss")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(service.isBusy)
                }
            }
        }
        .interactiveDismissDisabled(service.isBusy)
    }

    private func save() {
        guard let mg = parsedAmountMg else { return }
        let now = Date()
        let entry = SupplyLossEntry(
            id: lossID,
            kind: kind,
            bottleCount: kind == .damagedSealedBottle ? bottleCount : 0,
            amountMg: mg,
            bottleID: kind == .damagedSealedBottle ? nil : service.backup?.activeBottleStart?.id,
            reason: selectedReason,
            occurredAt: min(occurredAt, now),
            occurredDay: SupplyCivilDay.dayString(for: min(occurredAt, now)),
            recordedAt: now
        )
        Task {
            let ok = await service.change { value in
                try value.recordLoss(entry, now: now)
            }
            if ok { dismiss() } else { error = service.status }
        }
    }
}

struct CorrectOpeningDateSheet: View {
    let bottle: SupplyBottleStart
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var newDate: Date
    @State private var error: String?

    init(bottle: SupplyBottleStart) {
        self.bottle = bottle
        _newDate = State(initialValue: bottle.openedAt)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Original opening") {
                    Text(bottle.openedAt.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)
                }
                Section("Corrected opening date") {
                    DatePicker("Opened on", selection: $newDate, in: ...Date())
                        .accessibilityIdentifier("correct-opening-date-picker")
                    Button("Save corrected date") { save() }
                        .accessibilityIdentifier("correct-opening-date-save")
                        .disabled(service.isBusy || newDate == bottle.openedAt)
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(service.isBusy)
            .navigationTitle("Correct opening date")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(service.isBusy)
                }
            }
        }
        .interactiveDismissDisabled(service.isBusy)
    }

    private func save() {
        let now = Date()
        let target = min(newDate, now)
        Task {
            let ok = await service.change { value in
                try value.correctOpeningDate(bottleID: bottle.id, newOpenedAt: target, recordedAt: now, now: now)
            }
            if ok { dismiss() } else { error = service.status }
        }
    }
}

func parseGramsToMg(_ raw: String) -> Int? {
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
    guard !normalized.isEmpty,
          normalized.components(separatedBy: ".").dropFirst().allSatisfy({ (1...3).contains($0.count) }),
          normalized.allSatisfy({ "0123456789.".contains($0) }),
          normalized.filter({ $0 == "." }).count <= 1,
          let value = Decimal(string: normalized),
          value >= 0, value <= 90 else { return nil }
    let mg = NSDecimalNumber(decimal: value * 1000)
    guard mg == NSDecimalNumber(value: mg.intValue) else { return nil }
    return mg.intValue
}

func formatSupplyCivilDay(_ day: String) -> String {
    guard let parts = SupplyCivilDay.dateComponents(from: day) else { return day }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    guard let date = cal.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: 12)) else {
        return day
    }
    return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
}

struct SupplyExpectedDeliverySheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var expectedDate = Calendar.current.date(byAdding: .day, value: 3, to: Date()) ?? Date()
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("When is delivery expected?") {
                    DatePicker("Expected delivery", selection: $expectedDate, in: Date()..., displayedComponents: .date)
                        .accessibilityIdentifier("supply-expected-delivery-picker")
                    Text("A follow-up alert will fire the day after this date if delivery has not arrived.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Save expected delivery") {
                        let day = SupplyCivilDay.dayString(for: expectedDate)
                        Task {
                            let ok = await service.setExpectedDelivery(day: day)
                            if ok { dismiss() } else { error = service.status }
                        }
                    }
                    .accessibilityIdentifier("supply-expected-delivery-save")
                    .disabled(service.isBusy)
                    if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Delivery expected")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct SupplyDeliveryArrivedSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = SupplyReminderService.shared
    @State private var count = 0
    @State private var receivedAt = Date()
    @State private var updateReminder = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Delivery arrived") {
                    Stepper(count == 0 ? "Choose bottles received" : "Bottles received: \(count)", value: $count, in: 0...100)
                        .accessibilityIdentifier("supply-arrived-count")
                    DatePicker("Received on", selection: $receivedAt, in: ...Date(), displayedComponents: .date)
                    Toggle("Move call-by reminder to match new stock", isOn: $updateReminder)
                        .accessibilityIdentifier("supply-arrived-move-reminder")
                }
                Section {
                    Button("Confirm delivery arrived") {
                        guard count > 0 else { return }
                        Task {
                            let ok = await service.recordDeliveryArrived(
                                count: count,
                                receivedAt: receivedAt,
                                updateReminderToSuggested: updateReminder
                            )
                            if ok { dismiss() } else { error = service.status }
                        }
                    }
                    .accessibilityIdentifier("supply-arrived-save")
                    .disabled(service.isBusy || count == 0)
                    if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Delivery arrived")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
