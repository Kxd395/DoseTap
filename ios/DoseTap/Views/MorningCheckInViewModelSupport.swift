import Foundation
import DoseCore

@MainActor
extension MorningCheckInViewModel {
    var shiftForCheckIn: MorningWorkPlan? {
        guard nightType == .workNight || nightType == .transitionIntoWorkBlock,
              let shift = morningWorkPlan?.selectingShift(entering: nightType == .transitionIntoWorkBlock) else { return nil }
        return oneTimeShiftHours.flatMap { shift.withShiftHours($0) } ?? shift
    }

    var displayedWorkPlan: MorningWorkPlan? {
        shiftForCheckIn ?? morningWorkPlan
    }

    var usingWorkPlan: Bool {
        matchesPlannedDay && !didOverrideWorkPlan
    }

    private var matchesPlannedDay: Bool {
        guard let plan = morningWorkPlan else { return false }
        return nightType == NightType(phase: plan.phase) && firstNightOffAfterWorkBlock == (plan.phase == .after)
    }

    var workPlanCaption: String {
        guard let plan = morningWorkPlan, matchesPlannedDay, !didOverrideDemand, oneTimeShiftHours == nil else {
            return "For this check-in only"
        }
        if didOverrideWorkPlan { return "Confirmed for this check-in" }
        return plan.usesException ? "Based on your dated work schedule" : "From Weekly Schedule"
    }

    func applyWorkPlan() {
        guard let plan = morningWorkPlan else { return }
        oneTimeShiftHours = nil
        didOverrideWorkPlan = false
        didOverrideDemand = false
        nightType = NightType(phase: plan.phase)
        firstNightOffAfterWorkBlock = plan.phase == .after
        nextDayDemand = NextDayDemand(plan: plan)
        // Seed only the hidden time pickers. They stay off until explicitly selected.
        if !trackShiftWindow, let interval = plan.shiftInterval {
            shiftStartAt = interval.start
            shiftEndAt = interval.end
        }
    }

    func selectDayType(_ type: NightType) {
        let hadShift = shiftForCheckIn != nil
        didOverrideWorkPlan = true
        nightType = type
        firstNightOffAfterWorkBlock = type == .transitionOutOfWorkBlock
        guard let plan = morningWorkPlan else { return }
        if let shift = shiftForCheckIn {
            if !didOverrideDemand { nextDayDemand = NextDayDemand(plan: shift) }
            if !trackShiftWindow, let interval = shift.shiftInterval {
                shiftStartAt = interval.start
                shiftEndAt = interval.end
            }
            return
        }
        oneTimeShiftHours = nil
        if !didOverrideDemand { nextDayDemand = type == NightType(phase: plan.phase) ? NextDayDemand(plan: plan) : .unsure }
        if hadShift && !trackShiftWindow {
            shiftStartAt = Date()
            shiftEndAt = shiftStartAt
        }
    }

    func changePlannedHours(_ hours: PlannedShiftHours) {
        guard let changed = shiftForCheckIn?.withShiftHours(hours),
              let interval = changed.shiftInterval else { return }
        oneTimeShiftHours = hours
        if !didOverrideDemand { nextDayDemand = NextDayDemand(plan: changed) }
        if !trackShiftWindow {
            shiftStartAt = interval.start
            shiftEndAt = interval.end
        }
    }

    func selectDemand(_ demand: NextDayDemand) {
        nextDayDemand = demand
        didOverrideDemand = true
    }

    func setFirstOff(_ first: Bool) {
        if !first && nightType == .transitionOutOfWorkBlock {
            selectDayType(.offNight)
        } else if first && nightType == .offNight {
            selectDayType(.transitionOutOfWorkBlock)
        } else {
            firstNightOffAfterWorkBlock = first
        }
    }

    func clearWorkChoice() {
        selectDayType(.unsure)
        selectDemand(.unsure)
    }

    func restoreWorkPlan(from timing: [String: Any]) {
        guard let raw = timing["checkInWorkPlan"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: raw),
              let plan = try? JSONDecoder().decode(MorningWorkPlan.self, from: data),
              plan.belongs(to: sessionDate) else { return }
        morningWorkPlan = plan
        applyWorkPlan()
        if let raw = timing["nightType"] as? String, let selection = NightType(rawValue: raw) {
            selectDayType(selection)
        }
        if let raw = timing["oneTimeShiftHours"] as? [String: Int],
           let start = raw["startMinutes"], let end = raw["endMinutes"] {
            changePlannedHours(.init(startMinutes: start, endMinutes: end))
        }
        didOverrideDemand = timing["nextDayDemand"] != nil
    }

    /// Keep schedule-derived fields out of explicitly reported answers and shift evidence.
    /// The archived plan stays visible when the user reopens this particular morning.
    func storeWorkPlan(in timing: inout [String: Any]) {
        if let plan = morningWorkPlan, nightType == NightType(phase: plan.phase) || shiftForCheckIn != nil,
           let data = try? JSONEncoder().encode(plan),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            timing["checkInWorkPlan"] = object
            timing["oneTimeShiftHours"] = oneTimeShiftHours.map {
                ["startMinutes": $0.startMinutes, "endMinutes": $0.endMinutes]
            }
            // A deliberate choice can confirm the suggested type. Keep the plan for
            // its hours, but only the explicit choice can enter the reported filter.
            timing["nightType"] = usingWorkPlan ? nil : nightType.rawValue
            timing["firstNightOffAfterWorkBlock"] = usingWorkPlan ? nil : firstNightOffAfterWorkBlock
            if !didOverrideDemand && nextDayDemand == NextDayDemand(plan: displayedWorkPlan ?? plan) {
                timing["nextDayDemand"] = nil
            } else {
                timing["nextDayDemand"] = nextDayDemand.rawValue
            }
        } else if morningWorkPlan != nil || didOverrideWorkPlan {
            timing["checkInWorkPlan"] = nil
            timing["oneTimeShiftHours"] = nil
            timing["nightType"] = nightType == .unsure && !firstNightOffAfterWorkBlock ? nil : nightType.rawValue
            timing["firstNightOffAfterWorkBlock"] = nightType == .unsure && !firstNightOffAfterWorkBlock
                ? nil : firstNightOffAfterWorkBlock
            timing["nextDayDemand"] = nextDayDemand == .unsure ? nil : nextDayDemand.rawValue
        }
    }

    func upsertPainEntries(_ entries: [PreSleepLogAnswers.PainEntry], replacingEntryKey: String?) {
        if let replacingEntryKey {
            painEntries.removeAll { $0.entryKey == replacingEntryKey }
        }
        for entry in entries {
            if let idx = painEntries.firstIndex(where: { $0.entryKey == entry.entryKey }) {
                painEntries[idx] = entry
            } else {
                painEntries.append(entry)
            }
        }
        syncLegacyPainSummary()
    }

    func removePainEntry(_ entryKey: String) {
        painEntries.removeAll { $0.entryKey == entryKey }
        syncLegacyPainSummary()
    }

    func syncLegacyPainSummary() {
        painEntries.sort { $0.entryKey < $1.entryKey }
        guard !painEntries.isEmpty else {
            painLocations = []
            painSeverity = 0
            painType = .aching
            return
        }

        painLocations = Set(painEntries.compactMap { bodyPart(for: $0.area) })
        painSeverity = painEntries.map(\.intensity).max() ?? 0
        if let first = painEntries.first?.sensations.first {
            painType = legacyPainType(for: first)
        }
    }

    func bodyPart(for area: PreSleepLogAnswers.PainArea) -> BodyPart? {
        switch area {
        case .headFace: return .head
        case .neck: return .neck
        case .upperBack: return .upperBack
        case .midBack, .lowerBack: return .lowerBack
        case .shoulder: return .shoulders
        case .armElbow: return .arms
        case .wristHand: return .hands
        case .chestRibs: return .chest
        case .abdomen: return .abdomen
        case .hipGlute: return .hips
        case .knee: return .knees
        case .ankleFoot: return .feet
        case .other: return nil
        }
    }

    func legacyPainType(for sensation: PreSleepLogAnswers.PainSensation) -> PainType {
        switch sensation {
        case .aching: return .aching
        case .sharp, .shooting, .stabbing: return .sharp
        case .burning: return .burning
        case .throbbing: return .throbbing
        case .cramping, .tightness: return .cramping
        case .radiating, .pinsNeedles, .numbness, .other: return .aching
        }
    }

    func configureDoseReconciliationState(using repository: SessionRepository? = nil) {
        let sessionRepo = repository ?? .shared
        if let previousRepo = doseReviewRepository, previousRepo !== sessionRepo, !hasEditedDose2ReasonDraft {
            hasResolvedOriginalDose2Reasons = false
        }
        doseReviewRepository = sessionRepo
        let review = try? sessionRepo.morningMedicationSnapshot(sessionID: sessionId, sessionDate: sessionDate)
        doseReviewUnavailable = review == nil
        doseOrderReview = review
        let doseEvents = review?.events ?? []
        func event(_ type: CanonicalDoseEventType) -> DoseCore.StoredDoseEvent? {
            doseEvents.first { CanonicalDoseEventType(canonicalizing: $0.eventType) == type }
        }
        let first = event(.dose1)
        let second = event(.dose2)
        loggedDose1Time = first?.timestamp
        loggedDose2Time = second?.timestamp
        loggedDose1Approximate = first?.hasApproximateOccurrence == true
        loggedDose2Approximate = second?.hasApproximateOccurrence == true
        loggedDose1UnknownTime = first?.hasUnknownOccurrenceTime == true
        loggedDose2UnknownTime = second?.hasUnknownOccurrenceTime == true
        loggedDose1Skipped = event(.dose1Skipped) != nil
        loggedDose2Skipped = event(.dose2Skipped) != nil
        let recordedDose1 = Self.parseDoseAmount(from: doseEvents, eventType: "dose1")
        let recordedDose2 = Self.parseDoseAmount(from: doseEvents, eventType: "dose2")

        // Missing evidence is not consent to create an administration.
        dose1Reconciliation = .leaveAsIs
        reconcileDose1Taken = false
        reconcileDose1Time = nil
        reconcileDose2Time = nil
        hasUnconfirmedDose1Draft = false
        hasUnconfirmedDose2Draft = false
        dose1AmountEntry = DoseAmountEntry(amountMg: recordedDose1, confirmed: false)
        dose2AmountEntry = DoseAmountEntry(amountMg: recordedDose2, confirmed: false)
        dose2Reconciliation = .leaveAsIs
        resolveOriginalDose2ReasonStateIfNeeded()
    }

    var isDose1AmountEditorActive: Bool {
        !isHistory && !doseReviewUnavailable && !hasCommittedDoseReconciliation
            && loggedDose1Time == nil && !loggedDose1Skipped
            && (dose1Reconciliation == .taken || dose1Reconciliation == .takenUnknownTime)
    }

    var isDose2AmountEditorActive: Bool {
        !isHistory && !doseReviewUnavailable && !hasCommittedDoseReconciliation
            && !loggedDose1Skipped && dose1Reconciliation != .skipped
            && loggedDose2Time == nil && !loggedDose2Skipped
            && (dose2Reconciliation == .taken || dose2Reconciliation == .takenUnknownTime)
    }

    func retryDoseReview(using repository: SessionRepository? = nil) {
        let wasSuppressed = suppressEditTracking
        suppressEditTracking = true
        defer { suppressEditTracking = wasSuppressed }
        configureDoseReconciliationState(using: repository)
        if !doseReviewUnavailable { submissionErrorMessage = nil }
    }

    /// Reloads dose state after an out-of-band dose editor save without falsely marking
    /// the morning questionnaire answers dirty.
    func reloadAfterDoseEditorSave(result: DoseActionCoordinator.ActionResult, using sessionRepo: SessionRepository? = nil) {
        retryDoseReview(using: sessionRepo)
        doseOrderFeedback = DoseActionResultPresentation(result: result).feedback
    }

    /// Nil means no medication action was selected, not a fabricated commit receipt.
    func applyDoseReconciliation(using sessionRepo: SessionRepository? = nil) -> MedicationMutationResult? {
        let sessionRepo = sessionRepo ?? .shared
        guard !doseReviewUnavailable else {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: "Retry the medication review before saving. Your morning answers are still here."))
        }
        if hasUnconfirmedDose1Draft || hasUnconfirmedDose2Draft {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: "Tap “Use this estimate” to keep the dose time you picked, or tap “Cancel estimate” to leave it unrecorded."))
        }
        let now = sessionRepo.clock()
        let bounds = sessionRepo.treatmentNightEstimateBounds(for: sessionDate, now: now)
        let first = loggedDose1Time == nil && !loggedDose1Skipped && dose1Reconciliation == .taken ? reconcileDose1Time : nil
        let firstUnknown = loggedDose1Time == nil && !loggedDose1Skipped && dose1Reconciliation == .takenUnknownTime
        let firstSkipped = loggedDose1Time == nil && !loggedDose1Skipped && dose1Reconciliation == .skipped
        let second = !firstSkipped && !loggedDose1Skipped && loggedDose2Time == nil && !loggedDose2Skipped && dose2Reconciliation == .taken ? reconcileDose2Time : nil
        let secondUnknown = !firstSkipped && !loggedDose1Skipped && loggedDose2Time == nil && !loggedDose2Skipped && dose2Reconciliation == .takenUnknownTime
        if (isDose1AmountEditorActive && dose1AmountEntry.hasInvalidText)
            || (isDose2AmountEditorActive && dose2AmountEntry.hasInvalidText) {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: DoseAmountEntry.correction))
        }
        let availableFirst = loggedDose1Time ?? first
        if [first, second].compactMap({ $0 }).contains(where: { !$0.timeIntervalSince1970.isFinite || $0 > now }) {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: "Choose an estimated time that has already passed."))
        }
        // M2: Bound morning estimates to the target treatment night.
        if [first, second].compactMap({ $0 }).contains(where: { !bounds.contains($0) }) {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: "Choose an estimated time within treatment night \(sessionDate). Use History for another night."))
        }
        let firstTimeUnknown = firstUnknown || (loggedDose1Time != nil && loggedDose1UnknownTime)
        if let second, !firstTimeUnknown, availableFirst.map({ $0 < second }) != true {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: doseOrderReview?.firstDoseToMove != nil ? "Dose 2 must follow Dose 1. If the saved entry was your second dose, choose “This was Dose 2” at the top of this form." : "Dose 2 needs a recorded or estimated Dose 1 time before it. You can clear the estimate to save only your morning answers."))
        }
        if let first, let loggedDose2Time, !loggedDose2UnknownTime, first >= loggedDose2Time {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: "The estimated Dose 1 time must be before the recorded Dose 2 time."))
        }
        if second != nil, needsOutsideWindowEstimateConfirmation, !outsideWindowEstimateConfirmed {
            return .failed(.init(operation: .reconcileDoseState, code: .precondition, stage: .preflight,
                                 detail: "Confirm the estimate outside the Dose 2 window or clear it to save only your morning answers."))
        }

        // M4: Only persist amount_mg if the user explicitly confirmed/entered an amount.
        let confirmedDose1Amount = dose1AmountEntry.confirmedAmountMg
        let confirmedDose2Amount = dose2AmountEntry.confirmedAmountMg

        var lastMutation: MedicationMutationResult?
        if firstSkipped {
            let result = sessionRepo.reconcileDose1Skipped(
                sessionDate: sessionDate,
                missingForSessionId: sessionId
            )
            guard result.isCommitted else { return result }
            loggedDose1Skipped = true
            return result
        }

        if let first {
            let result = sessionRepo.reconcileDose1(
                sessionDate: sessionDate,
                takenAt: first,
                amountMg: confirmedDose1Amount,
                estimatedForSessionId: sessionId
            )
            guard result.isCommitted else { return result }
            loggedDose1Time = first
            loggedDose1Approximate = true
            lastMutation = result
        } else if firstUnknown {
            let result = sessionRepo.reconcileDose1UnknownTime(
                sessionDate: sessionDate,
                amountMg: confirmedDose1Amount,
                missingForSessionId: sessionId,
                before: second ?? (loggedDose2UnknownTime ? nil : loggedDose2Time)
            )
            guard result.isCommitted else { return result }
            loggedDose1Time = result.receipt?.timestamp
            loggedDose1UnknownTime = true
            lastMutation = result
        }

        let hasFirstForDose2 = loggedDose1Time != nil
        if let second {
            let result = sessionRepo.reconcileDose2(
                sessionDate: sessionDate,
                takenAt: second,
                amountMg: confirmedDose2Amount,
                reason: selectedDose2TakenReasonRawValue,
                reasonNotes: selectedDose2ReasonNotes,
                estimatedForSessionId: sessionId,
                expectedDose1Time: loggedDose1Time,
                expectedDose1UnknownTime: firstTimeUnknown
            )
            guard result.isCommitted else { return result }
            lastMutation = result
        } else if secondUnknown, hasFirstForDose2 {
            let result = sessionRepo.reconcileDose2UnknownTime(
                sessionDate: sessionDate,
                amountMg: confirmedDose2Amount,
                reason: selectedDose2TakenReasonRawValue,
                reasonNotes: selectedDose2ReasonNotes,
                missingForSessionId: sessionId,
                expectedDose1Time: loggedDose1Time
            )
            guard result.isCommitted else { return result }
            loggedDose2Time = result.receipt?.timestamp
            loggedDose2UnknownTime = true
            lastMutation = result
        } else if !loggedDose1Skipped, loggedDose2Time == nil, !loggedDose2Skipped, dose2Reconciliation == .skipped {
            let result = sessionRepo.reconcileDose2Skipped(
                sessionDate: sessionDate,
                reason: selectedDose2SkippedReasonRawValue,
                reasonNotes: selectedDose2ReasonNotes,
                missingForSessionId: sessionId
            )
            guard result.isCommitted else { return result }
            lastMutation = result
        }

        // Morning reasons are questionnaire answers. Existing ledger annotations
        // are edited through History, never overwritten by form defaults.
        return lastMutation
    }

    static func parseDoseAmount(from events: [DoseCore.StoredDoseEvent], eventType: String) -> Int? {
        let targetType = CanonicalDoseEventType(canonicalizing: eventType)
        guard let event = events.first(where: {
            if let targetType {
                return CanonicalDoseEventType(canonicalizing: $0.eventType) == targetType
            }
            return $0.eventType == eventType
        }),
        let amount = DosePatternPresentation.recordedAmountMg(event) else {
            return nil
        }
        return Int(exactly: amount)
    }

    var normalizedDose2ReasonNotes: String? {
        let trimmed = dose2ReasonNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var selectedDose2TakenReasonRawValue: String? {
        showsDose2TakenReason ? dose2TakenReason?.rawValue : nil
    }

    var selectedDose2ReasonNotes: String? {
        showsDose2TakenReason || showsDose2SkippedReason ? normalizedDose2ReasonNotes : nil
    }

    var selectedDose2SkippedReasonRawValue: String? {
        showsDose2SkippedReason ? dose2SkippedReason?.rawValue : nil
    }
}
