//
//  PreSleepLogView.swift
//  DoseTap
//
//  Pre-Sleep Log: 3-card quick check-in before session
//  Designed to complete in <30 seconds with one hand
//

import DoseCore
import Foundation
import SwiftUI

/// Keep incomplete input out of persisted answers and separate from actual intake.
struct PrescribedAmountsDraft: Equatable {
    var first: String
    var second: String

    init(_ answers: PreSleepLogAnswers) {
        first = answers.plannedDose1Mg.map(String.init) ?? ""
        second = answers.plannedDose2Mg.map(String.init) ?? ""
    }

    private func amount(_ text: String) -> Int? {
        guard text.utf8.allSatisfy({ (48...57).contains($0) }),
              let mg = Int(text), (1...20_000).contains(mg) else { return nil }
        return mg
    }

    var isValid: Bool {
        [first, second].allSatisfy { $0.isEmpty || amount($0) != nil }
    }

    var needsVerification: Bool {
        [first, second].contains { (amount($0) ?? 0) > 4_500 }
    }

    func applying(to answers: PreSleepLogAnswers) -> PreSleepLogAnswers? {
        // Even a ratio-only legacy record survives an unrelated edit unchanged.
        guard self != Self(answers) else { return answers }
        guard isValid else { return nil }
        var result = answers
        result.plannedDose1Mg = amount(first)
        result.plannedDose2Mg = amount(second)
        result.plannedTotalNightlyMg = nil
        result.plannedDoseSplitRatio = nil
        return result
    }

    static let invalidMessage = "Check the prescribed amounts on the second page. Enter positive whole milligrams or leave the fields blank."
}

// MARK: - Pre-Sleep Log View (Main Container)
struct PreSleepLogView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var currentCard = 0
    @State private var answers: PreSleepLogAnswers
    @State private var prescription: PrescribedAmountsDraft
    @State private var showMoreDetails = false
    @State private var roomSetupMessage: String?
    @State private var roomSetupReveal = 0
    @State private var rememberLastSettings: Bool
    @State private var didApplyRememberedSettings = false
    @State private var showSaveError = false
    @State private var saveErrorMessage = ""
    @State private var overrideEnabled = false
    @State private var overrideWake = Date()
    /// Answers as the sheet opened. Cancel, Skip and swipe-down ask before
    /// discarding anything the user changed (DOSETAP-92).
    @State private var initialAnswersSnapshot: Data?
    @State private var showDiscardConfirmation = false
    @State private var pendingDiscardIsSkip = false
    @State private var didCaptureOpeningAnswers = false
    @ObservedObject private var sessionRepo = SessionRepository.shared
    @ObservedObject private var sleepPlanStore = SleepPlanStore.shared
    @ObservedObject private var settings = UserSettingsManager.shared
    
    let existingLog: StoredPreSleepLog?
    let historyNight: String?
    let historyReferenceTime: Date?
    let onComplete: (PreSleepLogAnswers) throws -> Void
    let onSkip: () throws -> Void
    
    private let totalCards = 3
    private static let rememberLastSettingsKey = "preSleepLog.rememberLastSettings"

    private var pageAnimation: Animation? {
        settings.reducedMotion || systemReduceMotion ? nil : .easeInOut(duration: 0.3)
    }
    
    init(
        existingLog: StoredPreSleepLog? = nil,
        historyNight: String? = nil,
        historyReferenceTime: Date? = nil,
        onComplete: @escaping (PreSleepLogAnswers) throws -> Void,
        onSkip: @escaping () throws -> Void
    ) {
        self.existingLog = existingLog
        self.historyNight = historyNight
        self.historyReferenceTime = historyReferenceTime
        self.onComplete = onComplete
        self.onSkip = onSkip
        let initialAnswers = UsualSleepingSetupStore.preparing(existingLog?.answers ?? PreSleepLogAnswers(),
            isNew: existingLog == nil && historyNight == nil)
        _answers = State(initialValue: initialAnswers)
        _prescription = State(initialValue: PrescribedAmountsDraft(initialAnswers))
        _initialAnswersSnapshot = State(initialValue: Self.snapshot(of: initialAnswers))
        _showMoreDetails = State(initialValue: Self.shouldExpandOptionalDetails(for: initialAnswers))
        _rememberLastSettings = State(initialValue: Self.rememberLastSettingsDefault())
    }
    
    private var hasUnsavedChanges: Bool {
        Self.snapshot(of: answers) != initialAnswersSnapshot || prescription != PrescribedAmountsDraft(answers)
    }

    private static func snapshot(of answers: PreSleepLogAnswers) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(answers)
    }

    private func skipForTonight() {
        do {
            try onSkip()
            dismiss()
        } catch {
            saveErrorMessage = error.localizedDescription
            showSaveError = true
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Progress indicator
                ProgressBar(current: currentCard + 1, total: totalCards)
                    .padding(.horizontal)
                    .padding(.top, 8)
                
                // Card content
                TabView(selection: $currentCard) {
                    // Card 1: Timing + Stress
                    Card1TimingStress(answers: $answers, isHistoryMode: historyNight != nil) {
                        if historyNight == nil && !sleepPlanStore.scheduleLoadFailed {
                            if let plan = planSummary { PlanInlineHint(plan: plan) }
                            SleepPlanOverrideCard(
                                overrideEnabled: $overrideEnabled,
                                overrideWake: $overrideWake,
                                onUpdate: { date in
                                    sleepPlanStore.setTonightOverride(sessionKey: planSessionKey, wakeBy: date)
                                },
                                onClear: {
                                    sleepPlanStore.setTonightOverride(sessionKey: planSessionKey, wakeBy: nil)
                                },
                                baselineWake: sleepPlanStore.scheduledWakeByDate(for: planSessionKey)
                            ).environment(\.timeZone, sleepPlanStore.scheduleTimeZone ?? .current)
                        }
                        if historyNight == nil { rememberLastSettingsSection }
                        else { Text("Treatment night: \(historyNight ?? "") · Review remembered answers. This does not change tonight's plan.").font(.footnote) }
                    }
                        .tag(0)
                    
                    // Card 2: Body + Substances
                    Card2BodySubstances(
                        answers: $answers,
                        prescription: $prescription,
                        medicationSessionKey: medicationSessionKey,
                        historyReferenceTime: historyReferenceTime
                    )
                        .tag(1)
                    
                    // Card 3: Activity + Naps
                    Card3ActivityNaps(
                        answers: $answers,
                        showMoreDetails: $showMoreDetails,
                        referenceTime: historyReferenceTime,
                        setupMessage: roomSetupMessage,
                        allowRememberedSetup: historyNight == nil
                    )
                    .id(roomSetupReveal)
                    .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(pageAnimation, value: currentCard)
                
                // Navigation buttons
                HStack(spacing: 16) {
                    // Back button (hidden on first card)
                    if currentCard > 0 {
                        Button {
                            withAnimation(pageAnimation) { currentCard -= 1 }
                        } label: {
                            HStack {
                                Image(systemName: "chevron.left")
                                if !dynamicTypeSize.isAccessibilitySize { Text("Back") }
                            }
                            .font(.headline)
                            .foregroundColor(.secondary)
                        }
                        .accessibilityLabel("Back")
                        .accessibilityIdentifier("pre-sleep-back")
                    } else {
                        Spacer()
                    }
                    
                    Spacer()
                    
                    // Next/Done button
                    if currentCard < totalCards - 1 {
                        Button {
                            withAnimation(pageAnimation) { currentCard += 1 }
                        } label: {
                            HStack {
                                Text("Next")
                                Image(systemName: "chevron.right")
                            }
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.blue)
                            .cornerRadius(12)
                        }
                        .accessibilityIdentifier("pre-sleep-next")
                    } else {
                        Button {
                            saveAndComplete()
                        } label: {
                            HStack {
                                if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "checkmark") }
                                Text(historyNight != nil ? "Review" : (existingLog == nil ? "Done" : "Save"))
                            }
                            .font(.headline)
                            // White on system green is about 2.2:1; black passes contrast.
                            .foregroundColor(.black)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.green)
                            .cornerRadius(12)
                        }
                    }
                }
                .padding()
                .background(Color(.systemBackground))
            }
            .confirmationDialog(pendingDiscardIsSkip ? "Skip and discard your answers?" : "Discard your changes?",
                                isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
                Button(pendingDiscardIsSkip ? "Skip and Discard" : "Discard Changes", role: .destructive) {
                    if pendingDiscardIsSkip { skipForTonight() } else { dismiss() }
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Answers are saved only when you tap \(existingLog == nil ? "Done" : "Save").")
            }
            .navigationTitle(existingLog == nil ? "Pre-Sleep Check" : "Edit Pre-Sleep")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if existingLog == nil && historyNight == nil {
                        Button("Skip") {
                            if hasUnsavedChanges {
                                pendingDiscardIsSkip = true
                                showDiscardConfirmation = true
                            } else {
                                skipForTonight()
                            }
                        }
                        .accessibilityLabel("Skip for tonight")
                        .font(.subheadline)
                    } else {
                        Button("Cancel") {
                            if hasUnsavedChanges {
                                pendingDiscardIsSkip = false
                                showDiscardConfirmation = true
                            } else {
                                dismiss()
                            }
                        }
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    }
                }
                
                ToolbarItem(placement: .navigationBarTrailing) {
                    if historyNight == nil {
                        Button {
                            roomSetupMessage = loadLastAnswers()
                            showMoreDetails = true
                            roomSetupReveal += 1
                            currentCard = 2
                        } label: {
                            Label("Use room setup", systemImage: "bed.double")
                                .labelStyle(.iconOnly)
                        }
                        .accessibilityHint("Load your previous room settings")
                    }
                }
            }
        }
        // Applied to the outer navigation container so the sheet honors it.
        .interactiveDismissDisabled(hasUnsavedChanges)
        .alert("Pre-Sleep Save Failed", isPresented: $showSaveError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(saveErrorMessage)
        }
        .onAppear {
            if historyNight == nil {
                applyRememberedSettingsIfNeeded()
                syncWakeOverride()
                // Remembered settings filled on open are the starting point, not user edits.
                if !didCaptureOpeningAnswers {
                    didCaptureOpeningAnswers = true
                    initialAnswersSnapshot = Self.snapshot(of: answers)
                }
            }
        }
        .onChange(of: planSessionKey) { _ in if historyNight == nil { syncWakeOverride() } }
    }
    
    private func saveAndComplete() {
        if let pain = answers.bodyPain, pain != .none, (answers.painEntries ?? []).isEmpty {
            saveErrorMessage = "Add at least one pain entry with area, side, intensity, and sensation."
            showSaveError = true
            return
        }
        if let error = answers.caffeineAmounts?.validationError {
            saveErrorMessage = error
            showSaveError = true
            return
        }
        if (answers.alcohol ?? PreSleepLogAnswers.AlcoholLevel.none) != .none &&
            (answers.alcoholLastDrinkAt == nil || answers.alcoholLastAmountDrinks == nil || answers.alcoholDailyTotalDrinks == nil) {
            saveErrorMessage = "Add alcohol last time, last amount, and daily total."
            showSaveError = true
            return
        }
        if (answers.alcohol ?? PreSleepLogAnswers.AlcoholLevel.none) != .none {
            let last = answers.alcoholLastAmountDrinks ?? 0
            let total = answers.alcoholDailyTotalDrinks ?? 0
            if last <= 0 {
                saveErrorMessage = "Alcohol last amount must be greater than 0 drinks."
                showSaveError = true
                return
            }
            if total < last {
                saveErrorMessage = "Alcohol daily total must be at least the last amount."
                showSaveError = true
                return
            }
        }
        if (answers.exercise ?? PreSleepLogAnswers.ExerciseLevel.none) != .none &&
            (answers.exerciseType == nil || answers.exerciseLastAt == nil || answers.exerciseDurationMinutes == nil) {
            saveErrorMessage = "Add exercise type, last time, and duration."
            showSaveError = true
            return
        }
        if (answers.exercise ?? PreSleepLogAnswers.ExerciseLevel.none) != .none && (answers.exerciseDurationMinutes ?? 0) < 5 {
            saveErrorMessage = "Exercise duration must be at least 5 minutes."
            showSaveError = true
            return
        }
        if (answers.napToday ?? PreSleepLogAnswers.NapDuration.none) != .none &&
            (answers.napCount == nil || answers.napTotalMinutes == nil || answers.napLastEndAt == nil) {
            saveErrorMessage = "Add nap count, total minutes, and last nap end time."
            showSaveError = true
            return
        }
        if (answers.napToday ?? PreSleepLogAnswers.NapDuration.none) != .none && ((answers.napCount ?? 0) < 1 || (answers.napTotalMinutes ?? 0) < 5) {
            saveErrorMessage = "Nap count must be at least 1 and total nap time at least 5 minutes."
            showSaveError = true
            return
        }
        if (answers.screensInBed ?? PreSleepLogAnswers.ScreensInBed.none) != .none && answers.screensLastUsedAt == nil {
            saveErrorMessage = "Add when you last used a screen in bed."
            showSaveError = true
            return
        }
        do {
            try answers.lastFood?.validate(at: historyReferenceTime ?? Date())
            if historyNight == nil { UserDefaults.standard.set(rememberLastSettings, forKey: Self.rememberLastSettingsKey) }
            guard let submission = prescription.applying(to: answers) else {
                currentCard = 1
                saveErrorMessage = PrescribedAmountsDraft.invalidMessage
                showSaveError = true
                return
            }
            try onComplete(submission)
            if historyNight == nil && rememberLastSettings { UsualRoomSetupStore.remember(answers) }
            dismiss()
        } catch {
            saveErrorMessage = error.localizedDescription
            showSaveError = true
        }
    }
    
    @discardableResult private func loadLastAnswers() -> String {
        if let lastAnswers = UsualRoomSetupStore.load() ?? sessionRepo.fetchMostRecentCompletedPreSleepLog()?.answers {
            answers = answers.applyingRememberedRoomSetup(from: lastAnswers)
            showMoreDetails = showMoreDetails || Self.shouldExpandOptionalDetails(for: answers)
            return "Saved room settings fill only unanswered fields under Add more details. The sleeping-setup checkbox below controls reuse of people, pets and bed/location."
        }
        return "No previous room settings to apply. Choose your sleeping arrangement below."
    }

    private func applyRememberedSettingsIfNeeded() {
        guard existingLog == nil else { return }
        guard rememberLastSettings else { return }
        guard !didApplyRememberedSettings else { return }
        didApplyRememberedSettings = true
        loadLastAnswers()
    }

    private func toggleRememberLastSettings() {
        withAnimation(pageAnimation) {
            rememberLastSettings.toggle()
        }
        UserDefaults.standard.set(rememberLastSettings, forKey: Self.rememberLastSettingsKey)
        if rememberLastSettings {
            applyRememberedSettingsIfNeeded()
        }
    }

    static func rememberLastSettingsDefault(userDefaults: UserDefaults = .standard) -> Bool {
        if let stored = userDefaults.object(forKey: rememberLastSettingsKey) as? Bool {
            return stored
        }
        return true
    }

    private var planSessionKey: String { sessionRepo.preSleepDisplaySessionKey(for: Date()) }

    private func syncWakeOverride() {
        let saved = sleepPlanStore.overrideForSession(planSessionKey)
        overrideEnabled = saved != nil
        overrideWake = saved ?? sleepPlanStore.wakeEditorDate(for: planSessionKey) ?? Date()
    }

    private var planSummary: (wakeBy: Date, inBed: Date, windDown: Date, expectedSleep: Double)? {
        guard let plan = sleepPlanStore.plan(for: planSessionKey, now: Date(), tz: TimeZone.current) else { return nil }
        return (plan.wakeBy, plan.recommendedInBed, plan.windDown, plan.expectedSleepMinutes)
    }

    private var medicationSessionKey: String {
        if let historyNight { return historyNight }
        let referenceDate: Date
        if let timestamp = existingLog.flatMap({ AppFormatters.iso8601Fractional.date(from: $0.createdAtUtc) }) {
            referenceDate = timestamp
        } else {
            referenceDate = Date()
        }
        return sessionRepo.preSleepSessionDateKey(for: referenceDate)
    }

    private static func shouldExpandOptionalDetails(for answers: PreSleepLogAnswers) -> Bool {
        (answers.lateMeal ?? .none) != .none ||
        answers.lateMealEndedAt != nil ||
        (answers.screensInBed ?? .none) != .none ||
        answers.screensLastUsedAt != nil ||
        answers.roomTemp != nil ||
        answers.noiseLevel != nil ||
        answers.hasSleepAids ||
        !(answers.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var rememberLastSettingsSection: some View {
        Button { toggleRememberLastSettings() } label: {
            HStack {
                Image(systemName: rememberLastSettings ? "checkmark.square.fill" : "square")
                    .foregroundColor(rememberLastSettings ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remember room setup")
                        .font(.subheadline)
                    Text("Save room temperature, noise and sleep aids after completing this check-in; reuse them in new drafts. Bed, people and pets have their own checkbox on page 3. Daily answers stay fresh.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(12)
        }
        .buttonStyle(.plain).accessibilityIdentifier("pre-remember-room")
        .accessibilityValue(rememberLastSettings ? "On" : "Off")
        .accessibilityAddTraits(rememberLastSettings ? .isSelected : [])
    }
}

extension PreSleepLogAnswers {
    func carriedForwardForNewNight(referenceDate _: Date, calendar _: Calendar = .current) -> PreSleepLogAnswers {
        // Allowlist reusable setup. New questionnaire fields are never copied by default.
        PreSleepLogAnswers().applyingRememberedRoomSetup(from: self)
    }

    func applyingRememberedRoomSetup(from previous: PreSleepLogAnswers) -> PreSleepLogAnswers {
        var updated = self
        if updated.roomTemp == nil { updated.roomTemp = previous.roomTemp }
        if updated.noiseLevel == nil { updated.noiseLevel = previous.noiseLevel }
        if updated.sleepAids == nil && updated.sleepAidSelections == nil {
            updated.sleepAids = previous.sleepAids
            updated.sleepAidSelections = previous.sleepAidSelections
        }
        return updated
    }
}

// MARK: - Preview
#Preview {
    PreSleepLogView(
        onComplete: { _ in },
        onSkip: {}
    )
}
