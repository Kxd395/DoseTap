import Foundation
import DoseCore

/// Event record for compatibility with legacy code
public struct EventRecord: Identifiable {
    public let id: UUID
    public let type: String
    public let timestamp: Date
    public let metadata: String?
    
    public init(type: String, timestamp: Date, metadata: String? = nil) {
        self.id = UUID()
        self.type = type
        self.timestamp = timestamp
        self.metadata = metadata
    }
}

// MARK: - Storage Data Models

/// Stored medication entry model for EventStorage
public typealias StoredMedicationEntry = SQLiteStoredMedicationEntry

/// Stored medication inventory snapshot for EventStorage.
public struct StoredInventorySnapshot: Codable, Identifiable, Equatable {
    public let id: String
    public let asOfUTC: Date
    public let medicationName: String
    public let bottlesRemaining: Int
    public let dosesRemaining: Int
    public let estimatedDaysLeft: Int?
    public let nextRefillDate: Date?
    public let notes: String?

    public init(
        id: String = UUID().uuidString,
        asOfUTC: Date = Date(),
        medicationName: String,
        bottlesRemaining: Int,
        dosesRemaining: Int,
        estimatedDaysLeft: Int? = nil,
        nextRefillDate: Date? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.asOfUTC = asOfUTC
        self.medicationName = medicationName
        self.bottlesRemaining = bottlesRemaining
        self.dosesRemaining = dosesRemaining
        self.estimatedDaysLeft = estimatedDaysLeft
        self.nextRefillDate = nextRefillDate
        self.notes = notes
    }
}

/// Stored pre-sleep log model for EventStorage
public struct StoredPreSleepLog: Identifiable {
    public let id: String
    public let sessionId: String?
    public let createdAtUtc: String
    public let localOffsetMinutes: Int
    public let completionState: String
    public let answers: PreSleepLogAnswers?
    
    public init(id: String, sessionId: String?, createdAtUtc: String, localOffsetMinutes: Int, completionState: String, answers: PreSleepLogAnswers?) {
        self.id = id
        self.sessionId = sessionId
        self.createdAtUtc = createdAtUtc
        self.localOffsetMinutes = localOffsetMinutes
        self.completionState = completionState
        self.answers = answers
    }
}

/// Stored normalized questionnaire submission for pre-night and morning check-ins.
public struct StoredCheckInSubmission: Identifiable {
    public let id: String
    public let sourceRecordId: String
    public let sessionId: String?
    public let sessionDate: String
    public let checkInType: EventStorage.CheckInType
    public let questionnaireVersion: String
    public let userId: String
    public let submittedAtUTC: Date
    public let localOffsetMinutes: Int
    public let responsesJson: String

    public init(
        id: String,
        sourceRecordId: String,
        sessionId: String?,
        sessionDate: String,
        checkInType: EventStorage.CheckInType,
        questionnaireVersion: String,
        userId: String,
        submittedAtUTC: Date,
        localOffsetMinutes: Int,
        responsesJson: String
    ) {
        self.id = id
        self.sourceRecordId = sourceRecordId
        self.sessionId = sessionId
        self.sessionDate = sessionDate
        self.checkInType = checkInType
        self.questionnaireVersion = questionnaireVersion
        self.userId = userId
        self.submittedAtUTC = submittedAtUTC
        self.localOffsetMinutes = localOffsetMinutes
        self.responsesJson = responsesJson
    }
}

public enum SymptomCheckInPhase: String, Codable, CaseIterable {
    case preSleep = "pre_sleep"
    case nightLog = "night_log"
    case morningReview = "morning_review"
}

public enum SymptomEventSource: String, Codable, CaseIterable {
    case preSleep = "pre_sleep"
    case nightQuickLog = "night_quick_log"
    case morningReview = "morning_review"
    case bodyMap = "body_map"
    case migration = "migration"
    case repair = "repair"
}

public enum SymptomKind: String, Codable, CaseIterable {
    case pain
    case numbness
    case tingling
    case burning
    case pinsNeedles = "pins_needles"
    case spasm
    case tightness
    case pressure
    case stiffness
    case weakness
    case electric
    case coldSensation = "cold_sensation"
    case throbbing
}

public enum SymptomBodySide: String, Codable, CaseIterable {
    case left
    case right
    case both
    case center
    case unknown
}

public enum SymptomAnatomyLayer: String, Codable, CaseIterable {
    case surface
    case muscle
    case nerveLike = "nerve_like"
    case joint
    case bone
    case unsure
}

public enum SymptomLocationPrecision: String, Codable, CaseIterable {
    case region
    case point
    case distribution
}

public enum SymptomLocationConfidence: String, Codable, CaseIterable {
    case exact
    case approximate
    case unsure
}

public enum SymptomBodyView: String, Codable, CaseIterable {
    case front
    case back
    case palm
    case dorsalHand = "dorsal_hand"
    case forearmPalm = "forearm_palm"
    case forearmDorsal = "forearm_dorsal"
}

public enum SymptomStorageError: Error, Equatable {
    case invalidSeverity
    case missingLocation
    case invalidNormalizedPoint
    case commandAlreadyProcessed
    case eventNotFound
    case sourceRecordMismatch
}

public struct StoredBodyMapPoint: Identifiable, Codable, Equatable {
    public let id: String
    public let mapId: String
    public let normalizedX: Double
    public let normalizedY: Double
    public let zoomLevel: Double
    public let bodyView: SymptomBodyView

    public init(
        id: String = UUID().uuidString,
        mapId: String,
        normalizedX: Double,
        normalizedY: Double,
        zoomLevel: Double = 1.0,
        bodyView: SymptomBodyView
    ) throws {
        guard (0...1).contains(normalizedX), (0...1).contains(normalizedY) else {
            throw SymptomStorageError.invalidNormalizedPoint
        }
        self.id = id
        self.mapId = mapId
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.zoomLevel = zoomLevel
        self.bodyView = bodyView
    }
}

public struct StoredSymptomLocation: Identifiable, Codable, Equatable {
    public let id: String
    public let bodySide: SymptomBodySide
    public let bodyRegionId: String
    public let anatomyLayer: SymptomAnatomyLayer
    public let precision: SymptomLocationPrecision
    public let confidence: SymptomLocationConfidence
    public let points: [StoredBodyMapPoint]

    public init(
        id: String = UUID().uuidString,
        bodySide: SymptomBodySide,
        bodyRegionId: String,
        anatomyLayer: SymptomAnatomyLayer,
        precision: SymptomLocationPrecision,
        confidence: SymptomLocationConfidence,
        points: [StoredBodyMapPoint] = []
    ) {
        self.id = id
        self.bodySide = bodySide
        self.bodyRegionId = bodyRegionId
        self.anatomyLayer = anatomyLayer
        self.precision = precision
        self.confidence = confidence
        self.points = points
    }
}

public struct StoredSymptomSummary: Codable, Equatable {
    public let sessionDate: String
    public let sessionId: String?
    public let symptomCount: Int
    public let highestSeverity: Int?
    public let sleepDisruptionCount: Int
    public let stillPresentCount: Int
    public let summaryHash: String
    public let rebuiltAt: Date
}

public struct StoredSymptomEvent: Identifiable, Codable, Equatable {
    public let id: String
    public let sessionId: String?
    public let sessionDate: String
    public let phase: SymptomCheckInPhase
    public let source: SymptomEventSource
    public let sourceRecordId: String?
    public let sourceEntryKey: String?
    public let kind: SymptomKind
    public let noticedAt: Date
    public let severity0to10: Int?
    public let sleepDisruption: Bool
    public let stillPresent: Bool
    public let functionalImpact: String?
    public let note: String?
    public let schemaVersion: Int
    public let appVersion: String
    public let createdAt: Date
    public let locations: [StoredSymptomLocation]

    public init(
        id: String = UUID().uuidString,
        sessionId: String?,
        sessionDate: String,
        phase: SymptomCheckInPhase,
        source: SymptomEventSource,
        sourceRecordId: String? = nil,
        sourceEntryKey: String? = nil,
        kind: SymptomKind,
        noticedAt: Date = Date(),
        severity0to10: Int? = nil,
        sleepDisruption: Bool = false,
        stillPresent: Bool = false,
        functionalImpact: String? = nil,
        note: String? = nil,
        schemaVersion: Int = 1,
        appVersion: String,
        createdAt: Date = Date(),
        locations: [StoredSymptomLocation]
    ) throws {
        if let severity0to10, !(0...10).contains(severity0to10) {
            throw SymptomStorageError.invalidSeverity
        }
        guard !locations.isEmpty else {
            throw SymptomStorageError.missingLocation
        }
        self.id = id
        self.sessionId = sessionId
        self.sessionDate = sessionDate
        self.phase = phase
        self.source = source
        self.sourceRecordId = sourceRecordId
        self.sourceEntryKey = sourceEntryKey
        self.kind = kind
        self.noticedAt = noticedAt
        self.severity0to10 = severity0to10
        self.sleepDisruption = sleepDisruption
        self.stillPresent = stillPresent
        self.functionalImpact = functionalImpact
        self.note = note
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.createdAt = createdAt
        self.locations = locations
    }
}

/// Pre-sleep log model for creating new logs (input model)
public struct PreSleepLog: Identifiable {
    public let id: String
    public let sessionId: String?
    public let answers: PreSleepLogAnswers
    public let completionState: String
    public let createdAt: Date
    
    public init(answers: PreSleepLogAnswers, completionState: String = "complete", sessionId: String? = nil) {
        self.id = UUID().uuidString
        self.sessionId = sessionId
        self.answers = answers
        self.completionState = completionState
        self.createdAt = Date()
    }
}

/// Pending outbound CloudKit delete marker.
public struct CloudKitTombstone: Identifiable {
    public let key: String
    public let recordType: String
    public let recordName: String
    public let createdAt: Date

    public var id: String { key }

    public init(key: String, recordType: String, recordName: String, createdAt: Date) {
        self.key = key
        self.recordType = recordType
        self.recordName = recordName
        self.createdAt = createdAt
    }
}

/// Stored sleep event model for EventStorage
public struct StoredSleepEvent: Identifiable {
    public let id: String
    public let eventType: String
    public let timestamp: Date
    public let sessionDate: String
    public let colorHex: String?
    public let notes: String?
    
    public init(id: String, eventType: String, timestamp: Date, sessionDate: String, colorHex: String? = nil, notes: String? = nil) {
        self.id = id
        self.eventType = eventType
        self.timestamp = timestamp
        self.sessionDate = sessionDate
        self.colorHex = colorHex
        self.notes = notes
    }
}

/// Stored dose log model - represents a complete session's dose data
public struct StoredDoseLog: Identifiable {
    public let id: String
    public let sessionDate: String
    public let dose1Time: Date
    public let dose2Time: Date?
    public let dose2Skipped: Bool
    public let snoozeCount: Int
    
    public init(id: String, sessionDate: String, dose1Time: Date, dose2Time: Date? = nil, dose2Skipped: Bool = false, snoozeCount: Int = 0) {
        self.id = id
        self.sessionDate = sessionDate
        self.dose1Time = dose1Time
        self.dose2Time = dose2Time
        self.dose2Skipped = dose2Skipped
        self.snoozeCount = snoozeCount
    }
    
    public var intervalMinutes: Int? {
        guard let dose2Time else { return nil }
        return TimeIntervalMath.minutesBetween(start: dose1Time, end: dose2Time)
    }
    
    public var skipped: Bool { dose2Skipped }
}

/// Session summary for history views
public struct SessionSummary: Identifiable {
    public let id: String
    public let sessionDate: String
    public let dose1Time: Date?
    public let dose2Time: Date?
    public let dose1Skipped: Bool
    public let dose2Skipped: Bool
    public let dose1UnknownTime: Bool
    public let dose2UnknownTime: Bool
    public let dose1ApproximateTime: Bool
    public let dose2ApproximateTime: Bool
    public let snoozeCount: Int
    public let intervalMinutes: Int?
    public let sleepEvents: [StoredSleepEvent]
    public let eventCount: Int
    
    // Retain the recorded slots for administration counts. Use exact endpoints for measurements.
    var exactDose1Time: Date? { dose1UnknownTime || dose1ApproximateTime ? nil : dose1Time }
    var exactDose2Time: Date? { dose2UnknownTime || dose2ApproximateTime ? nil : dose2Time }

    public var skipped: Bool { dose2Skipped || dose1Skipped }
    
    public init(
        sessionDate: String,
        dose1Time: Date? = nil,
        dose2Time: Date? = nil,
        dose1Skipped: Bool = false,
        dose2Skipped: Bool = false,
        dose1UnknownTime: Bool = false,
        dose2UnknownTime: Bool = false,
        dose1ApproximateTime: Bool = false,
        dose2ApproximateTime: Bool = false,
        snoozeCount: Int = 0,
        sleepEvents: [StoredSleepEvent] = [],
        eventCount: Int? = nil
    ) {
        self.id = sessionDate
        self.sessionDate = sessionDate
        self.dose1Time = dose1Time
        self.dose2Time = dose2Time
        self.dose1Skipped = dose1Skipped
        self.dose2Skipped = dose2Skipped
        self.dose1UnknownTime = dose1UnknownTime
        self.dose2UnknownTime = dose2UnknownTime
        self.dose1ApproximateTime = dose1ApproximateTime
        self.dose2ApproximateTime = dose2ApproximateTime
        self.snoozeCount = snoozeCount
        self.sleepEvents = sleepEvents
        self.eventCount = eventCount ?? sleepEvents.count
        
        if let dose1Time, let dose2Time, !dose1UnknownTime, !dose2UnknownTime,
           !dose1ApproximateTime, !dose2ApproximateTime, dose2Time > dose1Time {
            self.intervalMinutes = TimeIntervalMath.minutesBetween(start: dose1Time, end: dose2Time)
        } else {
            self.intervalMinutes = nil
        }
    }
}

/// Stored morning check-in model for EventStorage
public struct StoredMorningCheckIn: Identifiable {
    public let id: String
    public let sessionId: String
    public let timestamp: Date
    public let sessionDate: String
    public let sleepQuality: Double
    public let feelRested: String
    public let grogginess: String
    public let sleepInertiaDuration: String
    public let dreamRecall: String
    public let hasPhysicalSymptoms: Bool
    public let physicalSymptomsJson: String?
    public let hasRespiratorySymptoms: Bool
    public let respiratorySymptomsJson: String?
    public let mentalClarity: Int
    public let mood: String
    public let anxietyLevel: String
    public let stressLevel: Int?
    public let stressContextJson: String?
    public let readinessForDay: Int
    public let hadSleepParalysis: Bool
    public let hadHallucinations: Bool
    public let hadAutomaticBehavior: Bool
    public let fellOutOfBed: Bool
    public let hadConfusionOnWaking: Bool
    public let usedSleepTherapy: Bool
    public let sleepTherapyJson: String?
    public let hasSleepEnvironment: Bool
    public let sleepEnvironmentJson: String?
    public let timingContextJson: String?
    public let notes: String?
    
    public var hasNarcolepsySymptoms: Bool {
        hadSleepParalysis || hadHallucinations || hadAutomaticBehavior || fellOutOfBed || hadConfusionOnWaking
    }
    
    public init(
        id: String,
        sessionId: String,
        timestamp: Date,
        sessionDate: String,
        sleepQuality: Double = 3,
        feelRested: String = "moderate",
        grogginess: String = "mild",
        sleepInertiaDuration: String = "fiveToFifteen",
        dreamRecall: String = "none",
        hasPhysicalSymptoms: Bool = false,
        physicalSymptomsJson: String? = nil,
        hasRespiratorySymptoms: Bool = false,
        respiratorySymptomsJson: String? = nil,
        mentalClarity: Int = 5,
        mood: String = "neutral",
        anxietyLevel: String = "none",
        stressLevel: Int? = nil,
        stressContextJson: String? = nil,
        readinessForDay: Int = 3,
        hadSleepParalysis: Bool = false,
        hadHallucinations: Bool = false,
        hadAutomaticBehavior: Bool = false,
        fellOutOfBed: Bool = false,
        hadConfusionOnWaking: Bool = false,
        usedSleepTherapy: Bool = false,
        sleepTherapyJson: String? = nil,
        hasSleepEnvironment: Bool = false,
        sleepEnvironmentJson: String? = nil,
        timingContextJson: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.sessionId = sessionId
        self.timestamp = timestamp
        self.sessionDate = sessionDate
        self.sleepQuality = sleepQuality
        self.feelRested = feelRested
        self.grogginess = grogginess
        self.sleepInertiaDuration = sleepInertiaDuration
        self.dreamRecall = dreamRecall
        self.hasPhysicalSymptoms = hasPhysicalSymptoms
        self.physicalSymptomsJson = physicalSymptomsJson
        self.hasRespiratorySymptoms = hasRespiratorySymptoms
        self.respiratorySymptomsJson = respiratorySymptomsJson
        self.mentalClarity = mentalClarity
        self.mood = mood
        self.anxietyLevel = anxietyLevel
        self.stressLevel = stressLevel
        self.stressContextJson = stressContextJson
        self.readinessForDay = readinessForDay
        self.hadSleepParalysis = hadSleepParalysis
        self.hadHallucinations = hadHallucinations
        self.hadAutomaticBehavior = hadAutomaticBehavior
        self.fellOutOfBed = fellOutOfBed
        self.hadConfusionOnWaking = hadConfusionOnWaking
        self.usedSleepTherapy = usedSleepTherapy
        self.sleepTherapyJson = sleepTherapyJson
        self.hasSleepEnvironment = hasSleepEnvironment
        self.sleepEnvironmentJson = sleepEnvironmentJson
        self.timingContextJson = timingContextJson
        self.notes = notes
    }
}

public struct MorningStressContext: Equatable {
    public let drivers: [CommonStressDriver]
    public let progression: CommonStressProgression?
    public let notes: String?

    public var primaryDriver: CommonStressDriver? {
        drivers.first
    }
}

public struct MorningTimingContext: Equatable {
    public let hasWorkSafetyContext: Bool
    public let hasClinicalContext: Bool
    public let nightType: String?
    public let firstNightOffAfterWorkBlock: Bool
    public let wakeType: String?
    public let nextDayDemand: String?
    public let dose2WakeMethod: String?
    public let backToSleepDuration: String?
    public let dose2TakenReason: String?
    public let dose2SkippedReason: String?
    public let dose2ReasonNotes: String?
    public let dose2ReasonOutcome: String?
    public let wakeRequirement: String?
    public let shiftStartAtUTC: Date?
    public let shiftEndAtUTC: Date?
    public let nextRequiredWakeAtUTC: Date?
    public let commuteMinutes: Int?
    public let drivingConfidence: Int?
    public let daytimeSleepiness: Int?
    public let cataplexyBurden: String?
    public let sleepDisorders: [String]
    public let sleepDisorderNotes: String?
    public let coMedicationNotes: String?
    public let pharmacogenomicFastMetabolizer: Bool
    public let pharmacogenomicClinicianReviewed: Bool
    public let pharmacogenomicNotes: String?
}

public extension StoredMorningCheckIn {
    var resolvedStressContext: MorningStressContext? {
        guard let stressContextJson, let data = stressContextJson.data(using: .utf8) else {
            return nil
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let drivers = ((json["drivers"] as? [String]) ?? [])
            .compactMap(CommonStressDriver.init(rawValue:))
        let progression = (json["progression"] as? String)
            .flatMap(CommonStressProgression.init(rawValue:))
        let notes = (json["notes"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !drivers.isEmpty || progression != nil || !(notes?.isEmpty ?? true) else {
            return nil
        }

        return MorningStressContext(
            drivers: drivers,
            progression: progression,
            notes: notes?.isEmpty == true ? nil : notes
        )
    }

    var resolvedStressDrivers: [CommonStressDriver] {
        resolvedStressContext?.drivers ?? []
    }

    var primaryStressDriver: CommonStressDriver? {
        resolvedStressContext?.primaryDriver
    }

    var stressProgression: CommonStressProgression? {
        resolvedStressContext?.progression
    }

    var stressNotes: String? {
        resolvedStressContext?.notes
    }

    var resolvedTimingContext: MorningTimingContext? {
        guard let timingContextJson, let data = timingContextJson.data(using: .utf8) else {
            return nil
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let nightType = (json["nightType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstNightOffAfterWorkBlock = (json["firstNightOffAfterWorkBlock"] as? Bool) ?? false
        let wakeType = (json["wakeType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextDayDemand = (json["nextDayDemand"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dose2WakeMethod = (json["dose2WakeMethod"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let backToSleepDuration = (json["backToSleepDuration"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dose2TakenReason = (json["dose2TakenReason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dose2SkippedReason = (json["dose2SkippedReason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dose2ReasonNotes = (json["dose2ReasonNotes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let wakeRequirement = (json["wakeRequirement"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shiftStartAtUTC = Self.isoDate(from: json["shiftStartAtUTC"])
        let shiftEndAtUTC = Self.isoDate(from: json["shiftEndAtUTC"])
        let nextRequiredWakeAtUTC = Self.isoDate(from: json["nextRequiredWakeAtUTC"])
        let commuteMinutes = Self.intValue(from: json["commuteMinutes"])
        let drivingConfidence = Self.intValue(from: json["drivingConfidence"])
        let daytimeSleepiness = Self.intValue(from: json["daytimeSleepiness"])
        let cataplexyBurden = (json["cataplexyBurden"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sleepDisorders = ((json["sleepDisorders"] as? [String]) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let sleepDisorderNotes = (json["sleepDisorderNotes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let coMedicationNotes = (json["coMedicationNotes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let pharmacogenomicFastMetabolizer = (json["pharmacogenomicFastMetabolizer"] as? Bool) ?? false
        let pharmacogenomicClinicianReviewed = (json["pharmacogenomicClinicianReviewed"] as? Bool) ?? false
        let pharmacogenomicNotes = (json["pharmacogenomicNotes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasWorkSafetyContext = (json["hasWorkSafetyContext"] as? Bool) ?? false
        let hasClinicalContext = (json["hasClinicalContext"] as? Bool) ?? false

        let values = [nightType, wakeType, nextDayDemand, dose2WakeMethod, backToSleepDuration, dose2TakenReason, dose2SkippedReason, dose2ReasonNotes, wakeRequirement, cataplexyBurden, sleepDisorderNotes, coMedicationNotes, pharmacogenomicNotes]
        let hasAnyValue = values.contains(where: { !($0?.isEmpty ?? true) })
            || shiftStartAtUTC != nil
            || shiftEndAtUTC != nil
            || nextRequiredWakeAtUTC != nil
            || commuteMinutes != nil
            || drivingConfidence != nil
            || daytimeSleepiness != nil
            || !sleepDisorders.isEmpty
            || pharmacogenomicFastMetabolizer
            || pharmacogenomicClinicianReviewed
            || firstNightOffAfterWorkBlock
            || hasWorkSafetyContext
            || hasClinicalContext
        guard hasAnyValue else {
            return nil
        }

        return MorningTimingContext(
            hasWorkSafetyContext: hasWorkSafetyContext,
            hasClinicalContext: hasClinicalContext,
            nightType: nightType?.isEmpty == true ? nil : nightType,
            firstNightOffAfterWorkBlock: firstNightOffAfterWorkBlock,
            wakeType: wakeType?.isEmpty == true ? nil : wakeType,
            nextDayDemand: nextDayDemand?.isEmpty == true ? nil : nextDayDemand,
            dose2WakeMethod: dose2WakeMethod?.isEmpty == true ? nil : dose2WakeMethod,
            backToSleepDuration: backToSleepDuration?.isEmpty == true ? nil : backToSleepDuration,
            dose2TakenReason: dose2TakenReason?.isEmpty == true ? nil : dose2TakenReason,
            dose2SkippedReason: dose2SkippedReason?.isEmpty == true ? nil : dose2SkippedReason,
            dose2ReasonNotes: dose2ReasonNotes?.isEmpty == true ? nil : dose2ReasonNotes,
            dose2ReasonOutcome: json["dose2ReasonOutcome"] as? String,
            wakeRequirement: wakeRequirement?.isEmpty == true ? nil : wakeRequirement,
            shiftStartAtUTC: shiftStartAtUTC,
            shiftEndAtUTC: shiftEndAtUTC,
            nextRequiredWakeAtUTC: nextRequiredWakeAtUTC,
            commuteMinutes: commuteMinutes,
            drivingConfidence: drivingConfidence,
            daytimeSleepiness: daytimeSleepiness,
            cataplexyBurden: cataplexyBurden?.isEmpty == true ? nil : cataplexyBurden,
            sleepDisorders: sleepDisorders,
            sleepDisorderNotes: sleepDisorderNotes?.isEmpty == true ? nil : sleepDisorderNotes,
            coMedicationNotes: coMedicationNotes?.isEmpty == true ? nil : coMedicationNotes,
            pharmacogenomicFastMetabolizer: pharmacogenomicFastMetabolizer,
            pharmacogenomicClinicianReviewed: pharmacogenomicClinicianReviewed,
            pharmacogenomicNotes: pharmacogenomicNotes?.isEmpty == true ? nil : pharmacogenomicNotes
        )
    }

    private static func intValue(from value: Any?) -> Int? {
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

    private static func isoDate(from value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        return isoFormatter.date(from: string)
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

public enum CommonStressDriver: String, Codable, CaseIterable {
    case work = "work"
    case family = "family"
    case relationship = "relationship"
    case health = "health"
    case pain = "pain"
    case sleep = "sleep"
    case medication = "medication"
    case environment = "environment"
    case schedule = "schedule"
    case financial = "financial"
    case other = "other"

    public var displayText: String {
        switch self {
        case .work: return "Work"
        case .family: return "Family"
        case .relationship: return "Relationship"
        case .health: return "Health"
        case .pain: return "Pain"
        case .sleep: return "Sleep"
        case .medication: return "Medication"
        case .environment: return "Environment"
        case .schedule: return "Schedule"
        case .financial: return "Financial"
        case .other: return "Other"
        }
    }
}

public enum CommonStressProgression: String, Codable, CaseIterable {
    case muchBetter = "much_better"
    case better = "better"
    case same = "same"
    case worse = "worse"
    case muchWorse = "much_worse"

    public var displayText: String {
        switch self {
        case .muchBetter: return "Much Better"
        case .better: return "Better"
        case .same: return "About The Same"
        case .worse: return "Worse"
        case .muchWorse: return "Much Worse"
        }
    }
}
