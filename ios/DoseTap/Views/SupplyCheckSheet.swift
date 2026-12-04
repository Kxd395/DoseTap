import SwiftUI
import DoseCore

private enum OpenBottleChoice: String, CaseIterable, Identifiable {
    case full, threeQuarters, half, quarter, exact, notSure, none
    var id: String { rawValue }
    var title: String {
        switch self {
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

struct SupplyCheckSheet: View {
    var onSaved: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = SupplyReminderService.shared

    @State private var source: SupplyBackup?
    @State private var sealedCount = 2
    @State private var sealedNotSure = false
    @State private var openChoice: OpenBottleChoice = .half
    @State private var exactGramsText = ""
    @State private var includeOpenedDate = false
    @State private var openedDate = Date()
    @State private var dose1Mg = 4_500
    @State private var hasDose2 = true
    @State private var dose2Mg = 4_500
    @State private var planEffectiveDate = Date()
    @State private var error: String?
    @State private var checkID = UUID()
    @State private var planID = UUID()

    private let doseStepsMg: [Int] = stride(from: 250, through: 9_000, by: 250).map { $0 }

    private var openLevel: SupplyOpenBottleLevel? {
        switch openChoice {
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

    private var nightlyMg: Int {
        dose1Mg + (hasDose2 ? dose2Mg : 0)
    }

    private var previewSummary: String {
        let sealedText = sealedNotSure ? "sealed not sure" : "\(sealedCount) sealed"
        let openMg = openLevel?.knownMg
        let openText: String
        switch openChoice {
        case .none: openText = "no open bottle"
        case .notSure: openText = "open amount not sure"
        default:
            openText = openMg.map { "about \(supplyGrams($0)) open" } ?? "enter exact grams"
        }
        let knownTotalMg = (sealedNotSure ? 0 : sealedCount * SupplyQuantity.xywavBottleMg) + (openMg ?? 0)
        guard nightlyMg > 0 else { return "\(sealedText) · \(openText)" }
        let nights = knownTotalMg / nightlyMg
        let prefix = (sealedNotSure || openChoice == .notSure) ? "at least " : "about "
        return "\(sealedText) + \(openText) = \(prefix)\(supplyGrams(knownTotalMg)) · \(prefix)\(nights) nights"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Sealed bottles you can count") {
                    Toggle("Not sure how many sealed", isOn: $sealedNotSure)
                        .accessibilityIdentifier("supply-check-sealed-not-sure")
                    if !sealedNotSure {
                        Stepper("Sealed bottles: \(sealedCount)", value: $sealedCount, in: 0...100)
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
                        Text("Marked not sure: won't be counted toward your call-by date, so the estimate stays safe and says \"at least\".")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if openChoice != .none {
                        Toggle("I know when it was opened (optional)", isOn: $includeOpenedDate)
                        if includeOpenedDate {
                            DatePicker("Opened on", selection: $openedDate, in: ...Date(), displayedComponents: .date)
                        }
                    }
                }

                Section("Your plan for the estimate") {
                    Picker("Dose 1", selection: $dose1Mg) {
                        ForEach(doseStepsMg, id: \.self) { mg in
                            Text(supplyGrams(mg)).tag(mg)
                        }
                    }
                    .accessibilityIdentifier("supply-check-dose1")

                    Toggle("Second dose (Dose 2)", isOn: $hasDose2)
                        .accessibilityIdentifier("supply-check-has-dose2")

                    if hasDose2 {
                        Picker("Dose 2", selection: $dose2Mg) {
                            ForEach(doseStepsMg, id: \.self) { mg in
                                Text(supplyGrams(mg)).tag(mg)
                            }
                        }
                        .accessibilityIdentifier("supply-check-dose2")
                    }

                    DatePicker("Plan effective from", selection: $planEffectiveDate, in: ...Date(), displayedComponents: .date)
                    Text("Nightly total: \(supplyGrams(nightlyMg)). Estimates only — never changes your prescription or logs a dose.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Text(previewSummary)
                        .font(.subheadline)
                        .accessibilityIdentifier("supply-check-preview")
                    Button("Save supply check") { save() }
                        .accessibilityIdentifier("supply-check-save")
                        .disabled(service.isBusy || source == nil || openLevel == nil)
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
            if let sealed = loaded.effectiveSealedBottleCount {
                sealedCount = sealed
                sealedNotSure = false
            } else {
                sealedCount = 0
                sealedNotSure = false
            }
            if let plan = loaded.currentDosePlan {
                dose1Mg = plan.dose1Mg
                hasDose2 = plan.dose2Mg > 0
                dose2Mg = plan.dose2Mg > 0 ? plan.dose2Mg : 4_500
            }
            if let latest = loaded.latestShelfCheck {
                sealedNotSure = latest.sealedBottleCount == nil
                if let c = latest.sealedBottleCount { sealedCount = c }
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
            } else {
                openChoice = .none
            }
        } catch {
            self.error = "Supply could not be read. Close and retry; nothing was saved."
        }
    }

    private func save() {
        guard let level = openLevel else { return }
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
        let plan = SupplyDosePlanEntry(
            id: planID,
            dose1Mg: dose1Mg,
            dose2Mg: hasDose2 ? dose2Mg : 0,
            effectiveDay: planDay,
            recordedAt: now
        )
        Task {
            let ok = await service.change { value in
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
    @State private var bottleCount = 1
    @State private var gramsText = "4.5"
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
                        Stepper("Sealed bottles lost: \(bottleCount)", value: $bottleCount, in: 1...100)
                            .accessibilityIdentifier("supply-loss-bottle-count")
                    } else {
                        TextField("Amount lost (grams)", text: $gramsText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("supply-loss-grams")
                        HStack(spacing: 8) {
                            ForEach(["2.25", "3", "4.5", "9"], id: \.self) { preset in
                                Button("\(preset) g") { gramsText = preset }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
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
    @State private var count = 3
    @State private var receivedAt = Date()
    @State private var updateReminder = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Delivery arrived") {
                    Stepper("Bottles received: \(count)", value: $count, in: 1...100)
                        .accessibilityIdentifier("supply-arrived-count")
                    DatePicker("Received on", selection: $receivedAt, in: ...Date(), displayedComponents: .date)
                    Toggle("Move call-by reminder to match new stock", isOn: $updateReminder)
                        .accessibilityIdentifier("supply-arrived-move-reminder")
                }
                Section {
                    Button("Confirm delivery arrived") {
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
                    .disabled(service.isBusy)
                    if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Delivery arrived")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
