//
//  MorningCheckInView.swift
//  DoseTap
//
//  Morning questionnaire with progressive disclosure:
//  - Quick Mode: 5 core questions (30 seconds)
//  - Deep Dive: Conditional expansion for symptoms
//

import SwiftUI
import DoseCore

public struct MorningCheckInView: View {
    @StateObject private var viewModel: MorningCheckInViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    private let missingDoseMessage = "A dose wasn't logged. Review it here or save and review it later in History."
    @State private var showPainEntryEditor = false
    @State private var usingSavedPainPattern = false
    @State private var editingPainEntry: PreSleepLogAnswers.PainEntry?
    /// Set after the first change the user makes, so Cancel and swipe-down
    /// cannot silently discard answers (DOSETAP-92).
    @State private var hasUnsavedEdits = false
    @State private var editTrackingArmed = false
    @State private var showDiscardConfirmation = false

    @State private var showingSections = false
    @State private var selectedSection: SectionLink?

    private enum SectionLink: String, CaseIterable {
        case doses = "Dose review"
        case sleep = "Sleep quality"
        case night = "Day/night context"
        case functioning = "Morning functioning"
        case symptoms = "Symptoms"
        case notes = "Notes"
    }

    let onComplete: () -> Void

    init(closedNight: ClosedNightReview, repository: SessionRepository, onComplete: @escaping () -> Void) {
        _viewModel = StateObject(wrappedValue: MorningCheckInViewModel(closedNight: closedNight, repository: repository))
        self.onComplete = onComplete
    }

    init(history: HistoryQuestionnaireSnapshot, existing: StoredMorningCheckIn?, referenceTime: Date,
         onReview: @escaping (SQLiteStoredMorningCheckIn) -> Void) {
        let plan = SessionRepository.shared.plannedSleepingSetup(sessionID: history.history.sessionId, sessionDate: history.history.sessionDate)
        let model = existing.map { MorningCheckInViewModel(sessionId: history.history.sessionId, sessionDate: history.history.sessionDate, existing: $0, plannedSetup: plan) }
            ?? MorningCheckInViewModel(sessionId: history.history.sessionId, sessionDate: history.history.sessionDate, loadRememberedSettings: false, plannedSetup: plan)
        model.historyReview = onReview
        if existing == nil { model.shiftStartAt = referenceTime; model.shiftEndAt = referenceTime; model.nextRequiredWakeAt = referenceTime }
        _viewModel = StateObject(wrappedValue: model)
        self.onComplete = {}
    }

    public init(sessionId: String, sessionDate: String, loadRememberedSettings: Bool = true,
                onComplete: @escaping () -> Void = {}) {
        _viewModel = StateObject(wrappedValue: MorningCheckInViewModel(sessionId: sessionId, sessionDate: sessionDate,
            loadRememberedSettings: loadRememberedSettings,
            plannedSetup: SessionRepository.shared.plannedSleepingSetup(sessionID: sessionId, sessionDate: sessionDate)))
        self.onComplete = onComplete
    }

    public init(sessionId: String, sessionDate: String, existingCheckIn: StoredMorningCheckIn, onComplete: @escaping () -> Void = {}) {
        _viewModel = StateObject(wrappedValue: MorningCheckInViewModel(sessionId: sessionId, sessionDate: sessionDate, existing: existingCheckIn,
            plannedSetup: SessionRepository.shared.plannedSleepingSetup(sessionID: sessionId, sessionDate: sessionDate)))
        self.onComplete = onComplete
    }

    public var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                questionnaire
                .background(Color(.systemGroupedBackground))
                .navigationTitle("Morning Check-In")
                .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .large)
                // A compact pop-up can clip the final destinations at large
                // accessibility sizes. Keep all links in a scrollable list.
                .sheet(isPresented: $showingSections, onDismiss: {
                    guard let destination = selectedSection else { return }
                    selectedSection = nil
                    scroll.scrollTo(destination, anchor: .top)
                }) {
                    NavigationStack {
                        List {
                            sectionButtons {
                                selectedSection = $0
                                showingSections = false
                            }
                        }
                        .accessibilityIdentifier("morning-section-list")
                        .navigationTitle("Go to section")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showingSections = false }
                            }
                        }
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if typeSize.isAccessibilitySize {
                            Button { showingSections = true } label: {
                                Label("Go to section", systemImage: "list.bullet")
                            }
                            .accessibilityIdentifier("morning-section-menu")
                        } else {
                            Menu {
                                sectionButtons { scroll.scrollTo($0, anchor: .top) }
                            } label: {
                                Label("Go to section", systemImage: "list.bullet")
                            }
                            .accessibilityIdentifier("morning-section-menu")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        // "Cancel", not "Close check-in": closing never completes
                        // the check-in or the night, and the old name read as if it did.
                        Button("Cancel") {
                            if hasUnsavedEdits {
                                showDiscardConfirmation = true
                            } else {
                                dismiss()
                                onComplete()
                            }
                        }
                        .foregroundColor(.secondary)
                        .accessibilityIdentifier("morning-check-in-cancel")
                    }
                }
            }
            .confirmationDialog("Discard your check-in answers?", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
                Button("Discard Answers", role: .destructive) {
                    dismiss()
                    onComplete()
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("Your answers are not saved until you tap Complete Check-In.")
            }
            .onReceive(viewModel.objectWillChange) { _ in
                if editTrackingArmed && !viewModel.isSubmitting && !viewModel.suppressEditTracking { hasUnsavedEdits = true }
            }
            .task {
                // Initial loading publishes changes too; only later changes are edits.
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                editTrackingArmed = true
            }
            .sheet(isPresented: $showPainEntryEditor) {
                GranularPainEntryEditorView(initialEntry: editingPainEntry,
                                           replacesInitialEntry: !usingSavedPainPattern,
                                           isMorningPatternReview: usingSavedPainPattern,
                                           existingMorningEntries: viewModel.painEntries) { result in
                    viewModel.upsertPainEntries(result.entries, replacingEntryKey: result.replacedEntryKey)
                }
                // The sheet can be created before its bound entry arrives. Reset the
                // editor state when the entry or review mode changes.
                .id("\(editingPainEntry?.entryKey ?? "new")-\(usingSavedPainPattern)")
                .nightModePresentation()
            }
        }
        // Applied to the outer navigation container so the sheet honors it.
        .interactiveDismissDisabled(hasUnsavedEdits)
    }

    private var questionnaire: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    headerSection
                    if typeSize.isAccessibilitySize && viewModel.hasUntouchedMissingDose {
                        Text(missingDoseMessage)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !viewModel.isHistory && viewModel.prioritizesDoseReview {
                        MorningDoseHistoryReviewSection(viewModel: viewModel)
                            .id(SectionLink.doses)
                    }
                    MorningCheckInQuickModeSection(viewModel: viewModel)
                        .id(SectionLink.sleep)
                    MorningSleepingSetupSection(viewModel: viewModel)
                    if !viewModel.isHistory && !viewModel.prioritizesDoseReview {
                        MorningDoseHistoryReviewSection(viewModel: viewModel)
                            .id(SectionLink.doses)
                    } else if viewModel.isHistory {
                        Text("Treatment night: \(viewModel.sessionDate). These answers do not add doses or close tonight's session. Use Add / Correct Records for medication changes.").font(.footnote)
                    }
                    MorningCheckInNightContextSection(viewModel: viewModel)
                        .id(SectionLink.night)
                    MorningCheckInMorningFunctioningSection(viewModel: viewModel)
                        .id(SectionLink.functioning)
                    MorningCheckInWorkSafetySection(viewModel: viewModel)
                    MorningCheckInClinicalContextSection(viewModel: viewModel)
                    MorningCheckInSymptomTogglesSection(viewModel: viewModel)
                        .id(SectionLink.symptoms)
                    if viewModel.hasPhysicalSymptoms {
                        MorningCheckInPhysicalSymptomsSection(
                            viewModel: viewModel,
                            showPainEntryEditor: $showPainEntryEditor,
                            editingPainEntry: $editingPainEntry,
                            usingSavedPainPattern: $usingSavedPainPattern
                        )
                    }
                    if viewModel.hasRespiratorySymptoms {
                        MorningCheckInRespiratorySymptomsSection(viewModel: viewModel)
                    }
                    MorningCheckInSleepEnvironmentSection(viewModel: viewModel)
                    MorningCheckInSleepTherapySection(viewModel: viewModel)
                    MorningCheckInNarcolepsySection(viewModel: viewModel)
                    MorningCheckInNotesSection(viewModel: viewModel)
                        .id(SectionLink.notes)
                    if !viewModel.isHistory { MorningCheckInRememberSettingsSection(viewModel: viewModel) }
                }
                .padding()
                .frame(width: geometry.size.width)
            }
            .accessibilityIdentifier("morning-check-in-scroll")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 4) {
                    if viewModel.hasUntouchedMissingDose {
                        Label(typeSize.isAccessibilitySize ? "Dose unlogged" : missingDoseMessage,
                              systemImage: "exclamationmark.circle.fill")
                            .accessibilityLabel(missingDoseMessage)
                            .font(.caption.weight(.medium))
                            .foregroundColor(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                            .accessibilityIdentifier("morning-missing-dose-reminder")
                    }
                    MorningCheckInSubmitSection(
                        viewModel: viewModel,
                        dismissAction: { dismiss() },
                        onComplete: onComplete,
                        statusMaximumHeight: geometry.size.height / 4
                    )
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
                .background(.bar)
            }
        }
    }

    private func sectionButtons(_ navigate: @escaping (SectionLink) -> Void) -> some View {
        ForEach(SectionLink.allCases, id: \.self) { section in
            if section != .doses || !viewModel.isHistory {
                Button(section.rawValue) { navigate(section) }
            }
        }
    }

    private var headerSection: some View {
        VStack(spacing: 8) {
            Image(systemName: "sunrise.fill")
                .font(.system(size: 48))
                .foregroundStyle(.orange.gradient)
            Text(viewModel.isHistory ? "Review a Past Morning" : "Good Morning!")
                .font(.title2.bold())
            Text(viewModel.isHistory ? "Answer for treatment night \(viewModel.sessionDate)" : "Quick check-in about your sleep")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .padding(.bottom, 8)
    }
}

#Preview { MorningCheckInView(sessionId: "preview-session", sessionDate: "2025-01-01") }
