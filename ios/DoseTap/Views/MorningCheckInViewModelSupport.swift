import Foundation
import DoseCore

@MainActor
extension MorningCheckInViewModel {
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

    func configureDoseReconciliationState(using sessionRepo: SessionRepository = .shared) {
        let doseLog = sessionRepo.fetchDoseLog(forSession: sessionDate)
        let doseEvents = sessionRepo.fetchDoseEvents(forSessionDate: sessionDate)
        let preSleepAnswers = sessionRepo.fetchMostRecentPreSleepLog(sessionId: sessionId)?.answers

        let plannedDose1 = Self.normalizedDoseAmount(
            Self.parseDoseAmount(from: doseEvents, eventType: "dose1")
                ?? Self.plannedDoseAmount(from: preSleepAnswers, eventType: "dose1")
                ?? Self.defaultDoseAmountMg()
        )
        let plannedDose2 = Self.normalizedDoseAmount(
            Self.parseDoseAmount(from: doseEvents, eventType: "dose2")
                ?? Self.plannedDoseAmount(from: preSleepAnswers, eventType: "dose2")
                ?? Self.defaultDoseAmountMg()
        )

        loggedDose1Time = doseLog?.dose1Time
        loggedDose2Time = doseLog?.dose2Time
        loggedDose1Approximate = doseEvents.contains { $0.eventType == "dose1" && $0.hasApproximateOccurrence }
        loggedDose2Approximate = doseEvents.contains { $0.eventType == "dose2" && $0.hasApproximateOccurrence }
        loggedDose1UnknownTime = doseEvents.contains { $0.eventType == "dose1" && $0.hasUnknownOccurrenceTime }
        loggedDose2UnknownTime = doseEvents.contains { $0.eventType == "dose2" && $0.hasUnknownOccurrenceTime }
        loggedDose1Skipped = doseEvents.contains { CanonicalDoseEventType(canonicalizing: $0.eventType) == .dose1Skipped }
        loggedDose2Skipped = doseLog?.dose2Skipped ?? doseEvents.contains(where: { $0.eventType == "dose2_skipped" })

        let review = try? sessionRepo.historySnapshot(sessionDate: sessionDate)
        doseOrderReview = review?.sessionId == sessionId || sessionId == sessionDate ? review : nil

        // Missing evidence is not consent to create an administration.
        dose1Reconciliation = .leaveAsIs
        reconcileDose1Taken = false
        reconcileDose1Time = nil
        reconcileDose2Time = nil
        hasUnconfirmedDose1Draft = false
        hasUnconfirmedDose2Draft = false
        reconcileDose1AmountMg = plannedDose1
        reconcileDose2AmountMg = plannedDose2
        didConfirmDose1Amount = false
        didConfirmDose2Amount = false
        dose2Reconciliation = .leaveAsIs
    }

    /// Reloads dose state after an out-of-band dose editor save without falsely marking
    /// the morning questionnaire answers dirty.
    func reloadAfterDoseEditorSave(feedback: String, using sessionRepo: SessionRepository = .shared) {
        suppressEditTracking = true
        defer { suppressEditTracking = false }
        configureDoseReconciliationState(using: sessionRepo)
        doseOrderFeedback = feedback
    }

    /// Nil means no medication action was selected, not a fabricated commit receipt.
    func applyDoseReconciliation(using sessionRepo: SessionRepository? = nil) -> MedicationMutationResult? {
        let sessionRepo = sessionRepo ?? .shared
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

        // M4: Only persist amount_mg if the user explicitly confirmed/edited the amount.
        let confirmedDose1Amount = didConfirmDose1Amount ? Self.normalizedDoseAmount(reconcileDose1AmountMg) : nil
        let confirmedDose2Amount = didConfirmDose2Amount ? Self.normalizedDoseAmount(reconcileDose2AmountMg) : nil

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
        guard
            let metadata = events.first(where: { $0.eventType == eventType })?.metadata,
            let data = metadata.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return intValue(from: object["amount_mg"])
    }

    static func plannedDoseAmount(from answers: PreSleepLogAnswers?, eventType: String) -> Int? {
        guard let answers else { return nil }
        if eventType == "dose1", let explicit = answers.plannedDose1Mg {
            return explicit
        }
        if eventType == "dose2", let explicit = answers.plannedDose2Mg {
            return explicit
        }
        guard let total = answers.resolvedPlannedTotalNightlyMg else { return nil }
        let ratioIndex = eventType == "dose1" ? 0 : 1
        return Int((Double(total) * answers.resolvedPlannedDoseSplitRatio[ratioIndex]).rounded())
    }

    static func defaultDoseAmountMg() -> Int {
        DoseCore.MedicationConfig.nightMedications.first(where: { $0.id != "lumryz" })?.defaultDoseMg
            ?? DoseCore.MedicationConfig.nightMedications.first?.defaultDoseMg
            ?? 4500
    }

    static func normalizedDoseAmount(_ value: Int) -> Int {
        max(250, min(maxDoseAmountMg, value))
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
        showsDose2SkippedReason && dose2SkippedReason != .unsure ? dose2SkippedReason.rawValue : nil
    }
}
