import Foundation
import Combine
import DoseCore

@MainActor
class MorningCheckInViewModel: ObservableObject {
    let sessionId: String
    let sessionDate: String
    /// When editing, reuse the original check-in ID so INSERT OR REPLACE updates in place.
    let existingCheckInId: String?
    private let newCheckInId = UUID().uuidString
    var historyReview: ((SQLiteStoredMorningCheckIn) -> Void)?
    private var closedNight: ClosedNightReview?
    var isHistory: Bool { historyReview != nil }
    private let originalPhysicalSymptoms: [String: Any]
    private let originalRespiratorySymptoms: [String: Any]
    private let originalSleepTherapy: [String: Any]
    private let originalSleepEnvironment: [String: Any]
    private let originalStressContext: [String: Any]
    private let originalTimingContext: [String: Any]

    static let trackedDefaultedQuestionIDs: [String] = [
        "sleep.quality",
        "sleep.rested",
        "sleep.grogginess",
        "sleep.inertia_duration",
        "sleep.dream_recall",
        "overall.mood",
        "overall.anxiety",
        "overall.energy",
        "mental.clarity"
    ]

    /// Core morning question IDs explicitly touched or confirmed by the user (DOSETAP-127).
    @Published private(set) var explicitlyAnsweredFields: Set<String> = []
    /// False for legacy morning check-ins loaded without explicit-field metadata so re-saving
    /// them preserves unknown provenance rather than fabricating explicit confirmation (P1-04).
    private var tracksExplicitAnswerProvenance: Bool = true

    @Published var sleepQuality: Double = 3 {
        didSet { recordExplicitAnswer("sleep.quality") }
    }
    @Published var feelRested: RestedLevel = .moderate {
        didSet { recordExplicitAnswer("sleep.rested") }
    }
    @Published var grogginess: GrogginessLevel = .mild {
        didSet { recordExplicitAnswer("sleep.grogginess") }
    }
    @Published var sleepInertiaDuration: SleepInertiaDuration = .fiveToFifteen {
        didSet { recordExplicitAnswer("sleep.inertia_duration") }
    }
    @Published var mentalClarity: Int = 5 {
        didSet { recordExplicitAnswer("mental.clarity") }
    }
    @Published var mood: MoodLevel = .neutral {
        didSet { recordExplicitAnswer("overall.mood") }
    }
    @Published var stressLevel: Int?
    @Published var stressDrivers: [PreSleepLogAnswers.StressDriver] = []
    @Published var stressProgression: PreSleepLogAnswers.StressProgression?
    @Published var stressNotes: String = ""
    @Published var readinessForDay: Int = 3 {
        didSet { recordExplicitAnswer("overall.energy") }
    }
    /// A frozen suggestion for this draft, independent of the manually reviewed work roster.
    @Published var morningWorkPlan: MorningWorkPlan?
    @Published var oneTimeShiftHours: PlannedShiftHours?
    @Published var workPlanUnavailable = false
    @Published var didOverrideWorkPlan = false
    @Published var didOverrideDemand = false
    @Published var nightType: NightType = .unsure
    @Published var firstNightOffAfterWorkBlock: Bool = false
    @Published var wakeType: WakeType = .unsure
    @Published var nextDayDemand: NextDayDemand = .unsure
    @Published var dose2WakeMethod: Dose2WakeMethod = .unsure
    @Published var backToSleepDuration: BackToSleepDuration = .unsure
    @Published var dose2TakenReason: Dose2TakenReason? {
        didSet { if !suppressEditTracking { hasEditedDose2ReasonDraft = true } }
    }
    @Published var reminderCancellationWarning: String?
    @Published var dose2SkippedReason: Dose2SkippedReason? {
        didSet { if !suppressEditTracking { hasEditedDose2ReasonDraft = true } }
    }
    // A draft for a skip must never become an explanation for a recorded dose.
    @Published private var skippedDose2Notes = ""
    @Published private var takenDose2Notes = ""
    var dose2ReasonNotes: String {
        get { showsDose2SkippedReason ? skippedDose2Notes : takenDose2Notes }
        set {
            if !suppressEditTracking { hasEditedDose2ReasonDraft = true }
            if showsDose2SkippedReason { skippedDose2Notes = newValue }
            else { takenDose2Notes = newValue }
        }
    }
    var hasResolvedOriginalDose2Reasons = false
    var hasEditedDose2ReasonDraft = false
    weak var doseReviewRepository: SessionRepository?
    private var preservedAmbiguousDose2ReasonNotes: String?
    private var preservedAmbiguousDose2ReasonOutcome: String?
    @Published var hasWorkSafetyContext: Bool = false
    @Published var hasClinicalContext: Bool = false
    @Published var wakeRequirement: WakeRequirement = .unsure
    @Published var trackShiftWindow: Bool = false
    @Published var shiftStartAt: Date = Date()
    @Published var shiftEndAt: Date = Date()
    @Published var trackNextRequiredWake: Bool = false
    @Published var nextRequiredWakeAt: Date = Date()
    @Published var commuteMinutes: Int = 0
    @Published var drivingConfidence: Int = 3
    @Published var daytimeSleepiness: Int = 3
    @Published var cataplexyBurden: CataplexyBurden = .unsure
    @Published var sleepDisorders: [SleepDisorder] = []
    @Published var sleepDisorderNotes: String = ""
    @Published var coMedicationNotes: String = ""
    @Published var pharmacogenomicFastMetabolizer: Bool = false
    @Published var pharmacogenomicClinicianReviewed: Bool = false
    @Published var pharmacogenomicNotes: String = ""

    @Published var hasPhysicalSymptoms: Bool = false
    @Published var hasRespiratorySymptoms: Bool = false
    @Published var painEntries: [PreSleepLogAnswers.PainEntry] = []
    @Published var painLocations: Set<BodyPart> = []
    @Published var painSeverity: Int = 0
    @Published var painType: PainType = .aching
    @Published var hasHeadache: Bool = false
    @Published var headacheSeverity: HeadacheSeverity = .mild
    @Published var headacheLocation: HeadacheLocation = .forehead
    @Published var isMigraine: Bool = false
    @Published var refluxBurden: SymptomBurden = .unsure
    @Published var restlessLegsBurden: SymptomBurden = .unsure
    @Published var bathroomUrgencyBurden: SymptomBurden = .unsure
    @Published var muscleStiffness: StiffnessLevel = .none
    @Published var muscleSoreness: SorenessLevel = .none
    @Published var painNotes: String = ""
    @Published var congestion: CongestionType = .none
    @Published var throatCondition: ThroatCondition = .normal
    @Published var coughType: CoughType = .none
    @Published var sinusPressure: SinusPressureLevel = .none
    @Published var feelingFeverish: Bool = false
    @Published var sicknessLevel: SicknessLevel = .no
    @Published var respiratoryNotes: String = ""
    @Published var usedSleepTherapy: Bool = false
    @Published var sleepTherapyDevice: SleepTherapyDevice = .none
    @Published var sleepTherapyCompliance: Int = 100
    @Published var sleepTherapyNotes: String = ""
    @Published var hasSleepEnvironment: Bool = false
    @Published var sleepEnvironmentRoomTemp: PreSleepLogAnswers.RoomTemp = .comfortable
    @Published var sleepEnvironmentNoiseLevel: PreSleepLogAnswers.NoiseLevel = .quiet
    @Published var sleepEnvironmentSleepAid: PreSleepLogAnswers.SleepAid = .none
    @Published var sleepEnvironmentNotes: String = ""
    @Published var sleepingContext = MorningSleepingContext()
    @Published var hadSleepParalysis: Bool = false
    @Published var hadHallucinations: Bool = false
    @Published var hadAutomaticBehavior: Bool = false
    @Published var fellOutOfBed: Bool = false
    @Published var hadConfusionOnWaking: Bool = false
    @Published var dreamRecall: DreamRecallType = .none {
        didSet { recordExplicitAnswer("sleep.dream_recall") }
    }
    @Published var anxietyLevel: AnxietyLevel = .none {
        didSet { recordExplicitAnswer("overall.anxiety") }
    }
    @Published var notes: String = ""
    @Published var rememberSettings: Bool = false
    @Published var showDeepDive: Bool = false
    @Published var isSubmitting: Bool = false
    @Published var submissionErrorMessage: String?
    @Published private(set) var hasCommittedDoseReconciliation = false
    @Published var showNarcolepsySection: Bool = false
    @Published var showSleepTherapySection: Bool = false
    @Published var showSleepEnvironmentSection: Bool = false
    @Published var doseReviewUnavailable = false
    @Published var doseOrderReview: HistoryRecordSnapshot?
    @Published var doseOrderFeedback: DoseActionFeedback?
    @Published var hasUnconfirmedDose1Draft = false
    @Published var hasUnconfirmedDose2Draft = false
    var suppressEditTracking = false
    @Published var loggedDose1Time: Date?
    @Published var loggedDose2Time: Date?
    @Published var loggedDose1Skipped = false
    @Published var loggedDose2Skipped = false
    @Published var loggedDose1Approximate = false
    @Published var loggedDose2Approximate = false
    @Published var loggedDose1UnknownTime = false
    @Published var loggedDose2UnknownTime = false
    @Published var dose1Reconciliation: Dose1ReconciliationChoice = .leaveAsIs {
        didSet {
            let taken = dose1Reconciliation == .taken
            if reconcileDose1Taken != taken { reconcileDose1Taken = taken }
            if dose1Reconciliation != .taken { reconcileDose1Time = nil }
            if dose1Reconciliation == .skipped {
                dose2Reconciliation = .leaveAsIs
                reconcileDose2Time = nil
            }
        }
    }
    @Published var reconcileDose1Taken = false {
        didSet {
            if reconcileDose1Taken && dose1Reconciliation != .taken {
                dose1Reconciliation = .taken
            } else if !reconcileDose1Taken && dose1Reconciliation == .taken {
                dose1Reconciliation = .leaveAsIs
            }
        }
    }
    @Published var reconcileDose1Time: Date? {
        didSet { if reconcileDose1Time != oldValue { outsideWindowEstimateConfirmed = false } }
    }
    @Published var dose1AmountEntry = DoseAmountEntry()
    var reconcileDose1AmountMg: Int? {
        get { dose1AmountEntry.amountMg }
        set { dose1AmountEntry = DoseAmountEntry(amountMg: newValue) }
    }
    var didConfirmDose1Amount: Bool {
        get { dose1AmountEntry.enabled }
        set { dose1AmountEntry.setEnabled(newValue) }
    }
    @Published var dose2Reconciliation: Dose2ReconciliationChoice = .leaveAsIs
    @Published var reconcileDose2Time: Date? {
        didSet { if reconcileDose2Time != oldValue { outsideWindowEstimateConfirmed = false } }
    }
    @Published var outsideWindowEstimateConfirmed = false
    @Published var dose2AmountEntry = DoseAmountEntry()
    var reconcileDose2AmountMg: Int? {
        get { dose2AmountEntry.amountMg }
        set { dose2AmountEntry = DoseAmountEntry(amountMg: newValue) }
    }
    var didConfirmDose2Amount: Bool {
        get { dose2AmountEntry.enabled }
        set { dose2AmountEntry.setEnabled(newValue) }
    }

    private static let rememberSettingsKey = "morningCheckIn.rememberSettings"
    private static let savedSettingsKey = "morningCheckIn.savedSettings"
    static let maxDoseAmountMg = 20_000
    private static let doseWarningThresholdMg = 9_000

    private static func normalizedSleepQuality(_ rawValue: Double) -> Double {
        min(5, max(1, (rawValue * 4).rounded() / 4))
    }

    convenience init(closedNight: ClosedNightReview, repository: SessionRepository) {
        let id = closedNight.id, date = closedNight.sessionDate
        let setup = repository.plannedSleepingSetup(sessionID: id, sessionDate: date)
        if let existing = closedNight.checkIn {
            self.init(sessionId: id, sessionDate: date, existing: existing, plannedSetup: setup, repository: repository)
        } else {
            self.init(sessionId: id, sessionDate: date, plannedSetup: setup, repository: repository)
        }
        self.closedNight = closedNight
    }

    init(sessionId: String, sessionDate: String, loadRememberedSettings: Bool = true, plannedSetup: SleepingSetup? = nil, repository: SessionRepository? = nil) {
        self.sessionId = sessionId
        self.sessionDate = sessionDate
        self.existingCheckInId = nil
        self.originalPhysicalSymptoms = [:]
        self.originalRespiratorySymptoms = [:]
        self.originalSleepTherapy = [:]
        self.originalSleepEnvironment = [:]
        self.originalStressContext = [:]
        self.originalTimingContext = [:]
        sleepingContext.plan = plannedSetup
        if loadRememberedSettings {
            loadSavedSettings(using: repository)
            do {
                morningWorkPlan = try (repository ?? .shared).workWakeSchedule().morningPlan(for: sessionDate)
                applyWorkPlan()
            } catch {
                workPlanUnavailable = true
            }
        }
        configureDoseReconciliationState(using: repository)
    }

    init(sessionId: String, sessionDate: String, existing: StoredMorningCheckIn, plannedSetup: SleepingSetup? = nil, repository: SessionRepository? = nil) {
        self.sessionId = sessionId
        self.sessionDate = sessionDate
        self.existingCheckInId = existing.id
        self.originalPhysicalSymptoms = Self.jsonDictionary(from: existing.physicalSymptomsJson)
        self.originalRespiratorySymptoms = Self.jsonDictionary(from: existing.respiratorySymptomsJson)
        self.originalSleepTherapy = Self.jsonDictionary(from: existing.sleepTherapyJson)
        self.originalSleepEnvironment = Self.jsonDictionary(from: existing.sleepEnvironmentJson)
        self.originalStressContext = Self.jsonDictionary(from: existing.stressContextJson)
        self.originalTimingContext = Self.jsonDictionary(from: existing.timingContextJson)
        self.sleepQuality = Self.normalizedSleepQuality(existing.sleepQuality)
        self.feelRested = RestedLevel(rawValue: existing.feelRested) ?? .moderate
        self.grogginess = GrogginessLevel(rawValue: existing.grogginess) ?? .mild
        self.sleepInertiaDuration = SleepInertiaDuration(rawValue: existing.sleepInertiaDuration) ?? .fiveToFifteen
        self.dreamRecall = DreamRecallType(rawValue: existing.dreamRecall) ?? .none
        self.mentalClarity = existing.mentalClarity
        self.mood = MoodLevel(rawValue: existing.mood) ?? .neutral
        self.anxietyLevel = AnxietyLevel(rawValue: existing.anxietyLevel) ?? .none
        self.stressLevel = existing.stressLevel
        self.readinessForDay = existing.readinessForDay
        self.hasPhysicalSymptoms = existing.hasPhysicalSymptoms
        self.hasRespiratorySymptoms = existing.hasRespiratorySymptoms
        self.hadSleepParalysis = existing.hadSleepParalysis
        self.hadHallucinations = existing.hadHallucinations
        self.hadAutomaticBehavior = existing.hadAutomaticBehavior
        self.fellOutOfBed = existing.fellOutOfBed
        self.hadConfusionOnWaking = existing.hadConfusionOnWaking
        self.usedSleepTherapy = existing.usedSleepTherapy
        self.hasSleepEnvironment = existing.hasSleepEnvironment
        self.notes = existing.notes ?? ""
        hydratePhysicalState(from: originalPhysicalSymptoms)
        hydrateRespiratoryState(from: originalRespiratorySymptoms)
        hydrateSleepTherapyState(from: originalSleepTherapy)
        hydrateSleepEnvironmentState(from: originalSleepEnvironment)
        if let raw = originalSleepEnvironment["sleepingContext"],
           let data = try? JSONSerialization.data(withJSONObject: raw),
           let context = try? JSONDecoder().decode(MorningSleepingContext.self, from: data) {
            sleepingContext = context
        } else { sleepingContext.plan = plannedSetup }
        hydrateStressState(from: originalStressContext)
        // Editing a saved check-in must never reapply today's weekly schedule.
        restoreWorkPlan(from: originalTimingContext)
        hydrateTimingContextState(from: originalTimingContext)
        configureDoseReconciliationState(using: repository)
        if let savedExplicit = originalTimingContext["explicitlyAnsweredFields"] as? [String] {
            self.explicitlyAnsweredFields = Set(savedExplicit)
            self.tracksExplicitAnswerProvenance = true
        } else {
            self.explicitlyAnsweredFields = []
            self.tracksExplicitAnswerProvenance = false
        }
        if existing.usedSleepTherapy {
            self.showSleepTherapySection = true
        }
        if existing.hasSleepEnvironment {
            self.showSleepEnvironmentSection = true
        }
        if existing.hadSleepParalysis || existing.hadHallucinations || existing.hadAutomaticBehavior || existing.fellOutOfBed || existing.hadConfusionOnWaking {
            self.showNarcolepsySection = true
        }
    }

    private func loadSavedSettings(using repository: SessionRepository? = nil) {
        rememberSettings = Self.rememberSettingsDefault()
        if rememberSettings, let data = DiaryPreferences.store().data(forKey: Self.savedSettingsKey),
           let saved = try? JSONDecoder().decode(SavedCheckInSettings.self, from: data) {
            applySavedSettings(saved)
        } else if rememberSettings,
                  let latest = (repository ?? .shared).fetchMostRecentMorningCheckIn(excluding: sessionDate) {
            applyCarryForward(from: latest)
        }
    }

    static func rememberSettingsDefault(userDefaults: UserDefaults = .standard) -> Bool {
        if let stored = userDefaults.object(forKey: rememberSettingsKey) as? Bool {
            return stored
        }
        return true
    }

    private func recordExplicitAnswer(_ questionID: String) {
        guard !suppressEditTracking else { return }
        explicitlyAnsweredFields.insert(questionID)
    }

    func markQuestionAnswered(_ questionID: String) {
        explicitlyAnsweredFields.insert(questionID)
    }

    func saveSettingsForNextTime() {
        UserDefaults.standard.set(rememberSettings, forKey: Self.rememberSettingsKey)
        if rememberSettings {
            let settings = SavedCheckInSettings(
                sleepTherapyDevice: sleepTherapyDevice,
                sleepEnvironmentRoomTemp: sleepEnvironmentRoomTemp.rawValue,
                sleepEnvironmentNoiseLevel: sleepEnvironmentNoiseLevel.rawValue,
                sleepEnvironmentSleepAid: sleepEnvironmentSleepAid.rawValue
            )
            if let data = try? JSONEncoder().encode(settings) {
                DiaryPreferences.store().set(data, forKey: Self.savedSettingsKey)
            }
        } else {
            DiaryPreferences.store().removeObject(forKey: Self.savedSettingsKey)
        }
    }

    func setRememberSettingsEnabled(_ enabled: Bool) {
        rememberSettings = enabled
        UserDefaults.standard.set(enabled, forKey: Self.rememberSettingsKey)
        if !enabled {
            DiaryPreferences.store().removeObject(forKey: Self.savedSettingsKey)
        }
    }

    var reconcileDose1NeedsWarning: Bool {
        (reconcileDose1AmountMg ?? 0) > Self.doseWarningThresholdMg
    }

    var reconcileDose2NeedsWarning: Bool {
        (reconcileDose2AmountMg ?? 0) > Self.doseWarningThresholdMg
    }

    var effectiveDose2Status: Dose2ReconciliationChoice? {
        if loggedDose2Time != nil {
            return loggedDose2UnknownTime ? .takenUnknownTime : .taken
        }
        if loggedDose2Skipped {
            return .skipped
        }
        if dose2Reconciliation == .taken && reconcileDose2Time == nil { return nil }
        return dose2Reconciliation == .leaveAsIs ? nil : dose2Reconciliation
    }

    var prioritizesDoseReview: Bool {
        doseReviewUnavailable || needsMorningDoseAudit || showsDose2SkippedReason || doseOrderFeedback != nil
    }

    var needsMorningDoseAudit: Bool {
        if isHistory || doseReviewUnavailable { return false }
        let dose1Missing = loggedDose1Time == nil && !loggedDose1Skipped
        let dose2Missing = !loggedDose1Skipped && loggedDose2Time == nil && !loggedDose2Skipped
        let flaggedTiming = dose2Timing == .early || dose2Timing == .late
        let flaggedPrecision = loggedDose1Approximate || loggedDose2Approximate || loggedDose1UnknownTime || loggedDose2UnknownTime
        return dose1Missing || dose2Missing || flaggedTiming || flaggedPrecision
    }

    var hasUntouchedMissingDose: Bool {
        guard !isHistory, !hasCommittedDoseReconciliation, !doseReviewUnavailable else { return false }
        if loggedDose1Time == nil && !loggedDose1Skipped && dose1Reconciliation == .leaveAsIs {
            return true
        }
        let hasDose1 = loggedDose1Time != nil || dose1Reconciliation == .taken || dose1Reconciliation == .takenUnknownTime
        if hasDose1 && loggedDose2Time == nil && !loggedDose2Skipped && dose2Reconciliation == .leaveAsIs {
            return true
        }
        return false
    }

    var treatmentNightEstimateRange: ClosedRange<Date> {
        SessionRepository.shared.treatmentNightEstimateBounds(for: sessionDate)
    }

    var showsDose2TakenReason: Bool {
        dose2Timing == .early || dose2Timing == .late
    }

    var needsOutsideWindowEstimateConfirmation: Bool {
        loggedDose2Time == nil && showsDose2TakenReason
    }

    var isDose2EstimateBeforeDose1: Bool {
        guard !loggedDose1UnknownTime, let second = reconcileDose2Time,
              let first = loggedDose1Time ?? (reconcileDose1Taken ? reconcileDose1Time : nil) else { return false }
        return second <= first
    }

    var dose2Timing: MedicationTiming? {
        guard effectiveDose2Status == .taken,
              !loggedDose1UnknownTime, !loggedDose2UnknownTime,
              let first = loggedDose1Time ?? (reconcileDose1Taken ? reconcileDose1Time : nil),
              let second = loggedDose2Time ?? reconcileDose2Time else { return nil }
        return MedicationTiming.classify(dose1: first, dose2: second)
    }

    var recordedDoseIntervalText: String? {
        guard !loggedDose1UnknownTime, !loggedDose2UnknownTime,
              let first = loggedDose1Time, let second = loggedDose2Time, dose2Timing == .inWindow else { return nil }
        let minutes = Int(second.timeIntervalSince(first) / 60)
        let label = loggedDose1Approximate || loggedDose2Approximate ? "Approximate interval" : "Interval"
        return "\(label): \(minutes / 60)h \(minutes % 60)m · Within the app's dosing window"
    }

    var showsDose2SkippedReason: Bool {
        effectiveDose2Status == .skipped
    }

    var derivedPainBurden: SymptomBurden {
        guard hasPhysicalSymptoms else { return .none }
        let highestPainIntensity = painEntries.map(\.intensity).max() ?? painSeverity
        if hasHeadache && (isMigraine || headacheSeverity == .migraine) {
            return .extreme
        }
        switch highestPainIntensity {
        case 9...:
            return .extreme
        case 7...8:
            return .severe
        case 4...6:
            return .moderate
        case 1...3:
            return .mild
        default:
            if hasHeadache || muscleStiffness != .none || muscleSoreness != .none {
                return .mild
            }
            return .none
        }
    }

    func toStoredCheckIn() -> SQLiteStoredMorningCheckIn {
        syncLegacyPainSummary()

        var physicalJson: String? = nil
        if hasPhysicalSymptoms {
            var dict = originalPhysicalSymptoms
            let painPayload = painEntries.map { entry -> [String: Any] in
                var item: [String: Any] = [
                    "entry_key": entry.entryKey,
                    "area": entry.area.rawValue,
                    "side": entry.side.rawValue,
                    "intensity": entry.intensity,
                    "sensations": entry.sensations.map(\.rawValue)
                ]
                if let pattern = entry.pattern {
                    item["pattern"] = pattern.rawValue
                }
                if let notes = entry.notes, !notes.isEmpty {
                    item["notes"] = notes
                }
                return item
            }

            dict["painEntries"] = painPayload
            dict["painLocations"] = painLocations.map(\.rawValue)
            if painEntries.isEmpty {
                dict.removeValue(forKey: "painSeverity")
                dict.removeValue(forKey: "painType")
            } else {
                dict["painSeverity"] = painSeverity
                dict["painType"] = painType.rawValue
            }
            dict["hasHeadache"] = hasHeadache
            if hasHeadache {
                dict["headacheSeverity"] = headacheSeverity.rawValue
                dict["headacheLocation"] = headacheLocation.rawValue
                dict["isMigraine"] = isMigraine
            } else {
                for key in ["headacheSeverity", "headacheLocation", "isMigraine"] {
                    dict.removeValue(forKey: key)
                }
            }
            dict["painBurden"] = derivedPainBurden.rawValue
            dict["refluxBurden"] = refluxBurden.rawValue
            dict["restlessLegsBurden"] = restlessLegsBurden.rawValue
            dict["bathroomUrgencyBurden"] = bathroomUrgencyBurden.rawValue
            dict["muscleStiffness"] = muscleStiffness.rawValue
            dict["muscleSoreness"] = muscleSoreness.rawValue
            if painNotes.isEmpty {
                dict.removeValue(forKey: "notes")
            } else {
                dict["notes"] = painNotes
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict) {
                physicalJson = String(data: data, encoding: .utf8)
            }
        }

        var respiratoryJson: String? = nil
        if hasRespiratorySymptoms {
            var dict = originalRespiratorySymptoms
            dict["congestion"] = congestion.rawValue
            dict["throatCondition"] = throatCondition.rawValue
            dict["coughType"] = coughType.rawValue
            dict["sinusPressure"] = sinusPressure.rawValue
            dict["feelingFeverish"] = feelingFeverish
            dict["sicknessLevel"] = sicknessLevel.rawValue
            if respiratoryNotes.isEmpty {
                dict.removeValue(forKey: "notes")
            } else {
                dict["notes"] = respiratoryNotes
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict) {
                respiratoryJson = String(data: data, encoding: .utf8)
            }
        }

        var sleepTherapyJson: String? = nil
        if usedSleepTherapy && sleepTherapyDevice != .none {
            var dict = originalSleepTherapy
            dict["device"] = sleepTherapyDevice.rawValue
            dict["compliance"] = sleepTherapyCompliance
            if sleepTherapyNotes.isEmpty {
                dict.removeValue(forKey: "notes")
            } else {
                dict["notes"] = sleepTherapyNotes
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict) {
                sleepTherapyJson = String(data: data, encoding: .utf8)
            }
        }

        var sleepEnvironmentJson: String? = nil
        var environment = hasSleepEnvironment ? originalSleepEnvironment : [:]
        if hasSleepEnvironment {
            var dict = environment
            dict["roomTemp"] = sleepEnvironmentRoomTemp.rawValue
            dict["noiseLevel"] = sleepEnvironmentNoiseLevel.rawValue
            dict["sleepAids"] = sleepEnvironmentSleepAid.rawValue
            if sleepEnvironmentNotes.isEmpty {
                dict.removeValue(forKey: "notes")
            } else {
                dict["notes"] = sleepEnvironmentNotes
            }
            environment = dict
        }
        environment.removeValue(forKey: "sleepingContext")
        if !sleepingContext.isEmpty,
           let data = try? JSONEncoder().encode(sleepingContext.normalized),
           let object = try? JSONSerialization.jsonObject(with: data) {
            environment["sleepingContext"] = object
        }
        if !environment.isEmpty, let data = try? JSONSerialization.data(withJSONObject: environment) {
            sleepEnvironmentJson = String(data: data, encoding: .utf8)
        }

        let trimmedStressNotes = stressNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedStressLevel = stressLevel.map { max(1, min(5, $0)) }
        let normalizedStressDrivers = PreSleepLogAnswers.sanitizedStressDrivers(stressDrivers)
        var stressContextJson: String? = nil
        if normalizedStressLevel != nil || !normalizedStressDrivers.isEmpty || stressProgression != nil || !trimmedStressNotes.isEmpty {
            var dict = originalStressContext
            if normalizedStressDrivers.isEmpty {
                dict.removeValue(forKey: "drivers")
            } else {
                dict["drivers"] = normalizedStressDrivers.map(\.rawValue)
            }
            if let stressProgression {
                dict["progression"] = stressProgression.rawValue
            } else {
                dict.removeValue(forKey: "progression")
            }
            if trimmedStressNotes.isEmpty {
                dict.removeValue(forKey: "notes")
            } else {
                dict["notes"] = trimmedStressNotes
            }
            if !dict.isEmpty, let data = try? JSONSerialization.data(withJSONObject: dict) {
                stressContextJson = String(data: data, encoding: .utf8)
            }
        }

        var timingContextJson: String? = nil
        var dict = originalTimingContext
        // History has no live medication form. Keep original annotations verbatim,
        // even when an older file contains a selection we do not recognize.
        if !isHistory && !doseReviewUnavailable {
            dict["dose2TakenReason"] = selectedDose2TakenReasonRawValue
            dict["dose2SkippedReason"] = selectedDose2SkippedReasonRawValue
            if let notes = selectedDose2ReasonNotes {
                dict["dose2ReasonNotes"] = notes
                dict["dose2ReasonOutcome"] = showsDose2SkippedReason ? "skipped" : "taken"
            } else if let ambiguousNotes = preservedAmbiguousDose2ReasonNotes {
                dict["dose2ReasonNotes"] = ambiguousNotes
                dict["dose2ReasonOutcome"] = preservedAmbiguousDose2ReasonOutcome ?? "ambiguous"
            } else {
                dict["dose2ReasonNotes"] = nil
                dict["dose2ReasonOutcome"] = nil
            }
        }
        if tracksExplicitAnswerProvenance {
            dict["explicitlyAnsweredFields"] = Array(explicitlyAnsweredFields).sorted()
        } else {
            dict.removeValue(forKey: "explicitlyAnsweredFields")
        }
        let hasExtraTimingContext = (!usingWorkPlan && (nightType != .unsure || firstNightOffAfterWorkBlock))
            || wakeType != .unsure
            || ((!usingWorkPlan || didOverrideDemand) && nextDayDemand != .unsure)
            || dose2WakeMethod != .unsure
            || backToSleepDuration != .unsure
            || dict["dose2TakenReason"] != nil
            || dict["dose2SkippedReason"] != nil
            || hasWorkSafetyContext
            || hasClinicalContext
            || dict["dose2ReasonNotes"] != nil
        if hasExtraTimingContext {
            dict["nightType"] = nightType.rawValue
            dict["firstNightOffAfterWorkBlock"] = firstNightOffAfterWorkBlock
            dict["wakeType"] = wakeType.rawValue
            dict["nextDayDemand"] = nextDayDemand.rawValue
            dict["dose2WakeMethod"] = dose2WakeMethod.rawValue
            dict["backToSleepDuration"] = backToSleepDuration.rawValue
            dict["hasWorkSafetyContext"] = hasWorkSafetyContext
            dict["hasClinicalContext"] = hasClinicalContext
            if hasWorkSafetyContext {
                dict["wakeRequirement"] = wakeRequirement.rawValue
                dict["commuteMinutes"] = commuteMinutes
                dict["drivingConfidence"] = drivingConfidence
                dict["daytimeSleepiness"] = daytimeSleepiness
                dict["cataplexyBurden"] = cataplexyBurden.rawValue
                if trackShiftWindow {
                    dict["shiftStartAtUTC"] = Self.isoFormatter.string(from: shiftStartAt)
                    dict["shiftEndAtUTC"] = Self.isoFormatter.string(from: shiftEndAt)
                } else {
                    dict.removeValue(forKey: "shiftStartAtUTC")
                    dict.removeValue(forKey: "shiftEndAtUTC")
                }
                if trackNextRequiredWake {
                    dict["nextRequiredWakeAtUTC"] = Self.isoFormatter.string(from: nextRequiredWakeAt)
                } else {
                    dict.removeValue(forKey: "nextRequiredWakeAtUTC")
                }
            } else {
                [
                    "wakeRequirement",
                    "commuteMinutes",
                    "drivingConfidence",
                    "daytimeSleepiness",
                    "cataplexyBurden",
                    "shiftStartAtUTC",
                    "shiftEndAtUTC",
                    "nextRequiredWakeAtUTC"
                ].forEach { dict.removeValue(forKey: $0) }
            }
            if hasClinicalContext {
                dict["sleepDisorders"] = sleepDisorders.map(\.rawValue)
                if sleepDisorderNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dict.removeValue(forKey: "sleepDisorderNotes")
                } else {
                    dict["sleepDisorderNotes"] = sleepDisorderNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if coMedicationNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dict.removeValue(forKey: "coMedicationNotes")
                } else {
                    dict["coMedicationNotes"] = coMedicationNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                dict["pharmacogenomicFastMetabolizer"] = pharmacogenomicFastMetabolizer
                dict["pharmacogenomicClinicianReviewed"] = pharmacogenomicClinicianReviewed
                if pharmacogenomicNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dict.removeValue(forKey: "pharmacogenomicNotes")
                } else {
                    dict["pharmacogenomicNotes"] = pharmacogenomicNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else {
                [
                    "sleepDisorders",
                    "sleepDisorderNotes",
                    "coMedicationNotes",
                    "pharmacogenomicFastMetabolizer",
                    "pharmacogenomicClinicianReviewed",
                    "pharmacogenomicNotes"
                ].forEach { dict.removeValue(forKey: $0) }
            }
        }
        storeWorkPlan(in: &dict)
        if !dict.isEmpty, let data = try? JSONSerialization.data(withJSONObject: dict) {
            timingContextJson = String(data: data, encoding: .utf8)
        }

        return SQLiteStoredMorningCheckIn(
            id: existingCheckInId ?? newCheckInId,
            sessionId: sessionId,
            timestamp: Date(),
            sessionDate: sessionDate,
            sleepQuality: Self.normalizedSleepQuality(sleepQuality),
            feelRested: feelRested.rawValue,
            grogginess: grogginess.rawValue,
            sleepInertiaDuration: sleepInertiaDuration.rawValue,
            dreamRecall: dreamRecall.rawValue,
            hasPhysicalSymptoms: hasPhysicalSymptoms,
            physicalSymptomsJson: physicalJson,
            hasRespiratorySymptoms: hasRespiratorySymptoms,
            respiratorySymptomsJson: respiratoryJson,
            mentalClarity: mentalClarity,
            mood: mood.rawValue,
            anxietyLevel: anxietyLevel.rawValue,
            stressLevel: normalizedStressLevel,
            stressContextJson: stressContextJson,
            readinessForDay: readinessForDay,
            hadSleepParalysis: hadSleepParalysis,
            hadHallucinations: hadHallucinations,
            hadAutomaticBehavior: hadAutomaticBehavior,
            fellOutOfBed: fellOutOfBed,
            hadConfusionOnWaking: hadConfusionOnWaking,
            usedSleepTherapy: usedSleepTherapy,
            sleepTherapyJson: sleepTherapyJson,
            hasSleepEnvironment: hasSleepEnvironment,
            sleepEnvironmentJson: sleepEnvironmentJson,
            timingContextJson: timingContextJson,
            notes: notes.isEmpty ? nil : notes
        )
    }

    @discardableResult
    func submit(using repository: SessionRepository? = nil, alarmService: AlarmService? = nil) async -> Bool {
        let repository = repository ?? .shared
        let alarmService = alarmService ?? .shared
        if let historyReview {
            historyReview(toStoredCheckIn())
            return true // Returns a draft for confirmation; no storage or live-session effects.
        }
        isSubmitting = true
        submissionErrorMessage = nil
        defer { isSubmitting = false }

        if let closedNight {
            guard let current = repository.closedNightReview(), closedNight.matches(current) else {
                submissionErrorMessage = "This night changed. Review the original night in History before saving your answers."
                return false
            }
        }
        let checkIn = toStoredCheckIn()
        if !hasCommittedDoseReconciliation {
            let reconciliationResult = applyDoseReconciliation(using: repository)
            if let reconciliationResult, !reconciliationResult.isCommitted {
                submissionErrorMessage = reconciliationResult.failure?.userMessage
                    ?? "The dose reconciliation was not saved. Retry before completing the check-in."
                return false
            }
            hasCommittedDoseReconciliation = true
            if let receipt = reconciliationResult?.receipt,
               repository.dose2Time != nil || repository.dose2Skipped {
                let result = await alarmService.completeDose2Reminders(
                    sessionId: receipt.sessionId, activeSessionId: { repository.activeSessionId })
                if let warning = result.warning {
                    let outcome = repository.dose2Skipped ? "Dose 2 skipped (not taken)." : "Dose 2 recorded."
                    reminderCancellationWarning = "\(outcome) \(warning)"
                } else { reminderCancellationWarning = nil }
            }
        }

        guard repository.saveMorningCheckIn(checkIn, sessionDateOverride: sessionDate, closedNight: closedNight) else {
            submissionErrorMessage = "Your morning answers were not saved. They are still here; try Complete Check-In again. Any dose corrections already saved remain recorded."
            return false
        }
        saveSettingsForNextTime()
        return true
    }

    private func hydratePhysicalState(from physical: [String: Any]) {
        if let entries = physical["painEntries"] as? [[String: Any]] {
            painEntries = entries.compactMap(Self.parsePainEntry(from:))
        }
        if painEntries.isEmpty {
            painEntries = Self.legacyPainEntries(from: physical)
        }
        if let value = physical["hasHeadache"] as? Bool {
            hasHeadache = value
        }
        if let value = physical["headacheSeverity"] as? String {
            headacheSeverity = HeadacheSeverity(rawValue: value) ?? headacheSeverity
        }
        if let value = physical["headacheLocation"] as? String {
            headacheLocation = HeadacheLocation(rawValue: value) ?? headacheLocation
        }
        if let value = physical["isMigraine"] as? Bool {
            isMigraine = value
        }
        if let value = physical["refluxBurden"] as? String {
            refluxBurden = SymptomBurden(rawValue: value) ?? refluxBurden
        }
        if let value = physical["restlessLegsBurden"] as? String {
            restlessLegsBurden = SymptomBurden(rawValue: value) ?? restlessLegsBurden
        }
        if let value = physical["bathroomUrgencyBurden"] as? String {
            bathroomUrgencyBurden = SymptomBurden(rawValue: value) ?? bathroomUrgencyBurden
        }
        if let value = physical["muscleStiffness"] as? String {
            muscleStiffness = StiffnessLevel(rawValue: value) ?? muscleStiffness
        }
        if let value = physical["muscleSoreness"] as? String {
            muscleSoreness = SorenessLevel(rawValue: value) ?? muscleSoreness
        }
        if let value = physical["notes"] as? String {
            painNotes = value
        }
        syncLegacyPainSummary()
        if painEntries.isEmpty {
            if let locations = physical["painLocations"] as? [String] {
                painLocations = Set(locations.compactMap(Self.bodyPart(fromLegacyPainLocation:)))
            }
            if let value = Self.intValue(from: physical["painSeverity"]) {
                painSeverity = value
            }
            if let value = physical["painType"] as? String {
                painType = PainType(rawValue: value) ?? painType
            }
        }
    }

    private func hydrateRespiratoryState(from respiratory: [String: Any]) {
        if let value = respiratory["congestion"] as? String {
            congestion = CongestionType(rawValue: value) ?? congestion
        }
        if let value = respiratory["throatCondition"] as? String {
            throatCondition = ThroatCondition(rawValue: value) ?? throatCondition
        }
        if let value = respiratory["coughType"] as? String {
            coughType = CoughType(rawValue: value) ?? coughType
        }
        if let value = respiratory["sinusPressure"] as? String {
            sinusPressure = SinusPressureLevel(rawValue: value) ?? sinusPressure
        }
        if let value = respiratory["feelingFeverish"] as? Bool {
            feelingFeverish = value
        }
        if let value = respiratory["sicknessLevel"] as? String {
            sicknessLevel = SicknessLevel(rawValue: value) ?? sicknessLevel
        }
        if let value = respiratory["notes"] as? String {
            respiratoryNotes = value
        }
    }

    private func hydrateSleepTherapyState(from therapy: [String: Any]) {
        if let value = therapy["device"] as? String {
            sleepTherapyDevice = SleepTherapyDevice(rawValue: value) ?? sleepTherapyDevice
        }
        if let value = Self.intValue(from: therapy["compliance"]) {
            sleepTherapyCompliance = value
        }
        if let value = therapy["notes"] as? String {
            sleepTherapyNotes = value
        }
    }

    private func hydrateSleepEnvironmentState(from environment: [String: Any]) {
        if let value = environment["roomTemp"] as? String {
            sleepEnvironmentRoomTemp = PreSleepLogAnswers.RoomTemp(rawValue: value) ?? sleepEnvironmentRoomTemp
        }
        if let value = environment["noiseLevel"] as? String {
            sleepEnvironmentNoiseLevel = PreSleepLogAnswers.NoiseLevel(rawValue: value) ?? sleepEnvironmentNoiseLevel
        }
        if let value = environment["sleepAids"] as? String {
            sleepEnvironmentSleepAid = PreSleepLogAnswers.SleepAid(rawValue: value) ?? sleepEnvironmentSleepAid
        }
        if let value = environment["notes"] as? String {
            sleepEnvironmentNotes = value
        }
    }

    private func hydrateStressState(from stress: [String: Any]) {
        if let values = stress["drivers"] as? [String] {
            stressDrivers = PreSleepLogAnswers.sanitizedStressDrivers(values.compactMap(PreSleepLogAnswers.StressDriver.init(rawValue:)))
        }
        if let value = stress["progression"] as? String {
            stressProgression = PreSleepLogAnswers.StressProgression(rawValue: value)
        }
        if let value = stress["notes"] as? String {
            stressNotes = value
        }
    }

    private func hydrateTimingContextState(from timing: [String: Any]) {
        if let value = timing["nightType"] as? String {
            nightType = NightType(rawValue: value) ?? .unsure
        }
        if let value = timing["firstNightOffAfterWorkBlock"] as? Bool {
            firstNightOffAfterWorkBlock = value
        }
        if let value = timing["wakeType"] as? String {
            wakeType = WakeType(rawValue: value) ?? .unsure
        }
        if let value = timing["nextDayDemand"] as? String {
            nextDayDemand = NextDayDemand(rawValue: value) ?? .unsure
        }
        if let value = timing["dose2WakeMethod"] as? String {
            dose2WakeMethod = Dose2WakeMethod(rawValue: value) ?? .unsure
        }
        if let value = timing["backToSleepDuration"] as? String {
            backToSleepDuration = BackToSleepDuration(rawValue: value) ?? .unsure
        }
        if let value = timing["hasWorkSafetyContext"] as? Bool {
            hasWorkSafetyContext = value
        }
        if let value = timing["hasClinicalContext"] as? Bool {
            hasClinicalContext = value
        }
        if let value = timing["wakeRequirement"] as? String {
            wakeRequirement = WakeRequirement(rawValue: value) ?? .unsure
        }
        if let value = Self.intValue(from: timing["commuteMinutes"]) {
            commuteMinutes = max(0, min(240, value))
        }
        if let value = Self.intValue(from: timing["drivingConfidence"]) {
            drivingConfidence = max(1, min(5, value))
            hasWorkSafetyContext = true
        }
        if let value = Self.intValue(from: timing["daytimeSleepiness"]) {
            daytimeSleepiness = max(1, min(5, value))
            hasWorkSafetyContext = true
        }
        if let value = timing["cataplexyBurden"] as? String {
            cataplexyBurden = CataplexyBurden(rawValue: value) ?? .unsure
            hasWorkSafetyContext = true
        }
        if let value = Self.dateValue(from: timing["shiftStartAtUTC"]) {
            shiftStartAt = value
            trackShiftWindow = true
            hasWorkSafetyContext = true
        }
        if let value = Self.dateValue(from: timing["shiftEndAtUTC"]) {
            shiftEndAt = value
            trackShiftWindow = true
            hasWorkSafetyContext = true
        }
        if let value = Self.dateValue(from: timing["nextRequiredWakeAtUTC"]) {
            nextRequiredWakeAt = value
            trackNextRequiredWake = true
            hasWorkSafetyContext = true
        }
        if let values = timing["sleepDisorders"] as? [String] {
            sleepDisorders = values.compactMap(SleepDisorder.init(rawValue:))
            hasClinicalContext = hasClinicalContext || !sleepDisorders.isEmpty
        }
        if let value = timing["sleepDisorderNotes"] as? String {
            sleepDisorderNotes = value
            hasClinicalContext = true
        }
        if let value = timing["coMedicationNotes"] as? String {
            coMedicationNotes = value
            hasClinicalContext = true
        }
        if let value = timing["pharmacogenomicFastMetabolizer"] as? Bool {
            pharmacogenomicFastMetabolizer = value
            hasClinicalContext = hasClinicalContext || value
        }
        if let value = timing["pharmacogenomicClinicianReviewed"] as? Bool {
            pharmacogenomicClinicianReviewed = value
            hasClinicalContext = hasClinicalContext || value
        }
        if let value = timing["pharmacogenomicNotes"] as? String {
            pharmacogenomicNotes = value
            hasClinicalContext = true
        }
    }

    func resolveOriginalDose2ReasonStateIfNeeded() {
        guard existingCheckInId != nil, !hasResolvedOriginalDose2Reasons, !hasEditedDose2ReasonDraft else { return }
        let wasSuppressed = suppressEditTracking
        suppressEditTracking = true
        defer { suppressEditTracking = wasSuppressed }

        func trimmed(_ key: String) -> String? {
            guard let raw = originalTimingContext[key] as? String else { return nil }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        let rawOutcome = trimmed("dose2ReasonOutcome")
        let rawTaken = trimmed("dose2TakenReason")
        let rawSkipped = trimmed("dose2SkippedReason")
        let rawNotes = (originalTimingContext["dose2ReasonNotes"] as? String).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        let parsedTaken = rawTaken.flatMap(Dose2TakenReason.init(rawValue:))
        let parsedSkipped = rawSkipped.flatMap(Dose2SkippedReason.init(rawValue:))

        dose2TakenReason = nil
        dose2SkippedReason = nil
        takenDose2Notes = ""
        skippedDose2Notes = ""
        preservedAmbiguousDose2ReasonNotes = nil
        preservedAmbiguousDose2ReasonOutcome = nil

        // 1. Honor explicit outcome tags first.
        if rawOutcome == "taken" {
            dose2TakenReason = parsedTaken; takenDose2Notes = rawNotes ?? ""
        } else if rawOutcome == "skipped" {
            dose2SkippedReason = parsedSkipped; skippedDose2Notes = rawNotes ?? ""
        } else if let rawOutcome {
            dose2TakenReason = parsedTaken; dose2SkippedReason = parsedSkipped
            preservedAmbiguousDose2ReasonNotes = rawNotes
            preservedAmbiguousDose2ReasonOutcome = rawNotes != nil ? rawOutcome : nil
        } else {
            // 2. Untagged legacy records: distinguish explicit categories from legacy default "unsure".
            let hasTaken = rawTaken != nil
            let hasSpecificSkip = rawSkipped != nil && rawSkipped != Dose2SkippedReason.unsure.rawValue
            if hasTaken && hasSpecificSkip {
                dose2TakenReason = parsedTaken; dose2SkippedReason = parsedSkipped
                preservedAmbiguousDose2ReasonNotes = rawNotes
                preservedAmbiguousDose2ReasonOutcome = rawNotes != nil ? "ambiguous" : nil
            } else if hasTaken {
                dose2TakenReason = parsedTaken; takenDose2Notes = rawNotes ?? ""
            } else if hasSpecificSkip {
                dose2SkippedReason = parsedSkipped; skippedDose2Notes = rawNotes ?? ""
            } else if doseReviewUnavailable {
                return // Retry will resolve once the verified medication snapshot loads.
            } else if !loggedDose1Skipped && loggedDose2Skipped {
                dose2SkippedReason = parsedSkipped; skippedDose2Notes = rawNotes ?? ""
            } else if let first = loggedDose1Time, let second = loggedDose2Time,
                      !loggedDose1UnknownTime, !loggedDose2UnknownTime, !loggedDose1Skipped {
                switch MedicationTiming.classify(dose1: first, dose2: second) {
                case .early, .late:
                    takenDose2Notes = rawNotes ?? ""
                case .inWindow:
                    break
                case .invalid:
                    preservedAmbiguousDose2ReasonNotes = rawNotes
                    preservedAmbiguousDose2ReasonOutcome = rawNotes != nil ? "ambiguous" : nil
                }
            } else {
                preservedAmbiguousDose2ReasonNotes = rawNotes
                preservedAmbiguousDose2ReasonOutcome = rawNotes != nil ? "ambiguous" : nil
            }
        }
        hasResolvedOriginalDose2Reasons = true
    }

    private func applySavedSettings(_ saved: SavedCheckInSettings) {
        // Setup is a reusable choice, not evidence of use or an outcome this morning.
        if let device = saved.sleepTherapyDevice {
            sleepTherapyDevice = device
        }
        if let value = saved.sleepEnvironmentRoomTemp,
           let roomTemp = PreSleepLogAnswers.RoomTemp(rawValue: value) {
            sleepEnvironmentRoomTemp = roomTemp
        }
        if let value = saved.sleepEnvironmentNoiseLevel,
           let noiseLevel = PreSleepLogAnswers.NoiseLevel(rawValue: value) {
            sleepEnvironmentNoiseLevel = noiseLevel
        }
        if let value = saved.sleepEnvironmentSleepAid,
           let sleepAid = PreSleepLogAnswers.SleepAid(rawValue: value) {
            sleepEnvironmentSleepAid = sleepAid
        }
    }

    private func applyCarryForward(from checkIn: StoredMorningCheckIn) {
        let therapy = Self.jsonDictionary(from: checkIn.sleepTherapyJson)
        let room = Self.jsonDictionary(from: checkIn.sleepEnvironmentJson)
        applySavedSettings(SavedCheckInSettings(
            sleepTherapyDevice: (therapy["device"] as? String).flatMap(SleepTherapyDevice.init(rawValue:)),
            sleepEnvironmentRoomTemp: room["roomTemp"] as? String,
            sleepEnvironmentNoiseLevel: room["noiseLevel"] as? String,
            sleepEnvironmentSleepAid: room["sleepAids"] as? String
        ))
    }

    private static func jsonDictionary(from json: String?) -> [String: Any] {
        guard
            let json,
            let data = json.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data),
            let dict = object as? [String: Any]
        else {
            return [:]
        }
        return dict
    }

    private static func parsePainEntry(from item: [String: Any]) -> PreSleepLogAnswers.PainEntry? {
        guard
            let areaValue = item["area"] as? String,
            let area = PreSleepLogAnswers.PainArea(rawValue: areaValue)
        else {
            return nil
        }

        let sideValue = item["side"] as? String ?? PreSleepLogAnswers.PainSide.na.rawValue
        let side = PreSleepLogAnswers.PainSide(rawValue: sideValue) ?? .na
        let intensity = intValue(from: item["intensity"]) ?? 0
        let sensations = (item["sensations"] as? [String] ?? [])
            .compactMap(PreSleepLogAnswers.PainSensation.init(rawValue:))
        let pattern = (item["pattern"] as? String).flatMap(PreSleepLogAnswers.PainPattern.init(rawValue:))
        let notes = item["notes"] as? String

        return PreSleepLogAnswers.PainEntry(
            area: area,
            side: side,
            intensity: intensity,
            sensations: sensations.isEmpty ? [.aching] : sensations,
            pattern: pattern,
            notes: notes
        )
    }

    private static func legacyPainEntries(from physical: [String: Any]) -> [PreSleepLogAnswers.PainEntry] {
        guard let locations = physical["painLocations"] as? [String], !locations.isEmpty else {
            return []
        }

        let intensity = max(1, intValue(from: physical["painSeverity"]) ?? 1)
        let sensation = painSensation(fromLegacyPainType: physical["painType"] as? String)

        return locations.compactMap { location in
            guard let area = painArea(fromLegacyLocation: location) else { return nil }
            return PreSleepLogAnswers.PainEntry(
                area: area,
                side: .na,
                intensity: intensity,
                sensations: [sensation]
            )
        }
    }

    private static func painArea(fromLegacyLocation value: String) -> PreSleepLogAnswers.PainArea? {
        if let exact = PreSleepLogAnswers.PainArea(rawValue: value) {
            return exact
        }

        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "head": return .headFace
        case "neck": return .neck
        case "shoulders": return .shoulder
        case "upper back": return .upperBack
        case "lower back": return .lowerBack
        case "hips": return .hipGlute
        case "legs", "feet": return .ankleFoot
        case "knees": return .knee
        case "hands": return .wristHand
        case "arms": return .armElbow
        case "chest": return .chestRibs
        case "abdomen": return .abdomen
        default: return .other
        }
    }

    private static func bodyPart(fromLegacyPainLocation value: String) -> BodyPart? {
        BodyPart.allCases.first { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame }
    }

    private static func painSensation(fromLegacyPainType value: String?) -> PreSleepLogAnswers.PainSensation {
        switch value {
        case PainType.sharp.rawValue: return .sharp
        case PainType.burning.rawValue: return .burning
        case PainType.throbbing.rawValue: return .throbbing
        case PainType.cramping.rawValue, PainType.stiff.rawValue: return .tightness
        default: return .aching
        }
    }

    static func intValue(from value: Any?) -> Int? {
        switch value {
        case let int as Int:
            return int
        case let double as Double:
            return Int(double)
        case let string as String:
            return Int(string)
        default:
            return nil
        }
    }

    private static func dateValue(from value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        return isoFormatter.date(from: string)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
