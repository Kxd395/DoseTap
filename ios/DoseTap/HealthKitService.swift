import Foundation
import HealthKit
import DoseCore
import os.log

enum HealthReadPreparation: Equatable { case ready, unavailable, transientFailure }

private let healthKitLog = Logger(subsystem: "com.dosetap.app", category: "HealthKitService")

/// HealthKit service for reading sleep data and computing TTFW baselines
/// TTFW = Time to First Wake (minutes from "asleep" to first "awake" segment)
///
/// Conforms to `HealthKitProviding` protocol for dependency injection.
/// Tests should use `NoOpHealthKitProvider` instead to avoid HealthKit entitlements.
@MainActor
final class HealthKitService: ObservableObject, HealthKitProviding {
    
    static let shared = HealthKitService()
    
    private let healthStore = HKHealthStore()
    private let readTypes: Set<HKObjectType>
    private let authorizationTimeoutSeconds: UInt64 = 15
    
    // MARK: - Published State
    @Published var isAuthorized = false {
        didSet { if oldValue && !isAuthorized { DashboardProviderAccess.shared.invalidate(.health) } }
    }
    @Published var authorizationStatus: HKAuthorizationStatus = .notDetermined
    
    // MARK: - Initialization
    private init() {
        self.readTypes = Self.defaultReadTypes()
        if HKHealthStore.isHealthDataAvailable() {
            // Restore authorization status on init so state is consistent after app restart.
            checkAuthorizationStatus()
            #if DEBUG
            healthKitLog.debug("Init authorization status: \(self.authorizationStatus.rawValue, privacy: .public), isAuthorized: \(self.isAuthorized, privacy: .public)")
            #endif
        }
    }
    @Published var lastError: String?
    @Published var hasAdditionalPermissionsToRequest = false
    @Published var ttfwBaseline: Double?  // Average TTFW in minutes
    @Published var sleepHistory: [SleepNightSummary] = []

    enum SleepNightDerivationMode: Equatable {
        case primaryEpisode
        case overnightSplitAware
    }

    struct MetricDiagnostic: Identifiable, Equatable {
        enum Status: Equatable {
            case readable
            case noRecentSamples
            case unsupportedOS
            case queryError(String)
        }

        let id: String
        let name: String
        let detail: String
        let sampleCount: Int
        let latestReading: String?
        let status: Status
    }

    private enum AuthorizationError: Error {
        case timedOut
    }
    
    // MARK: - Data Types
    
    struct SleepNightSummary: Identifiable {
        var id: String {
            let start = recordedIntervals.map(\.start).min() ?? bedTime ?? sleepOnset ?? date
            let end = recordedIntervals.map(\.end).max() ?? observationEnd ?? finalWake ?? date
            return "apple-health:\(source.utf8.count):\(source):\(start.timeIntervalSince1970):\(end.timeIntervalSince1970)"
        }
        let date: Date          // Night start date
        let bedTime: Date?      // When user got in bed
        let sleepOnset: Date?   // When first fell asleep
        let firstWake: Date?    // First wake after sleep onset
        let finalWake: Date?    // Final wake up
        let ttfwMinutes: Double?  // Time to first wake
        let totalSleepMinutes: Double
        let wakeCount: Int      // Number of wake periods (WASO proxy)
        let source: String
        var recordedIntervals: [RecordedSleepInterval] = []
        var observationEnd: Date? = nil
        var finalWakeBasis: String? = nil
        var derivationVersion: String? = nil
        var coreSleepMinutes: Double? = nil
        var deepSleepMinutes: Double? = nil
        var remSleepMinutes: Double? = nil
        var unspecifiedSleepMinutes: Double? = nil
        var awakeMinutes: Double? = nil
        var inBedMinutes: Double? = nil
        var sleepEfficiency: Double? = nil
        var sleepEpisodeCount: Int = 1
        var biometrics: NightBiometricsSummary? = nil

        var hasStageBreakdown: Bool {
            (coreSleepMinutes ?? 0) > 0 || (deepSleepMinutes ?? 0) > 0 || (remSleepMinutes ?? 0) > 0
        }

        var isSplitSleepNight: Bool {
            sleepEpisodeCount > 1
        }
    }
    
    enum SleepStage: Equatable {
        case inBed
        case asleep
        case asleepCore
        case asleepDeep
        case asleepREM
        case awake
        case unknown(Int)
        
        static func from(hkValue: Int) -> SleepStage {
            switch hkValue {
            case HKCategoryValueSleepAnalysis.inBed.rawValue: return .inBed
            case HKCategoryValueSleepAnalysis.asleepCore.rawValue: return .asleepCore
            case HKCategoryValueSleepAnalysis.asleepDeep.rawValue: return .asleepDeep
            case HKCategoryValueSleepAnalysis.asleepREM.rawValue: return .asleepREM
            case HKCategoryValueSleepAnalysis.awake.rawValue: return .awake
            case HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue: return .asleep
            default: return .unknown(hkValue)
            }
        }
        
        var isAsleep: Bool {
            switch self {
            case .asleep, .asleepCore, .asleepDeep, .asleepREM: return true
            default: return false
            }
        }

        var categoryValue: Int {
            switch self {
            case .inBed: return HKCategoryValueSleepAnalysis.inBed.rawValue
            case .asleep: return HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
            case .asleepCore: return HKCategoryValueSleepAnalysis.asleepCore.rawValue
            case .asleepDeep: return HKCategoryValueSleepAnalysis.asleepDeep.rawValue
            case .asleepREM: return HKCategoryValueSleepAnalysis.asleepREM.rawValue
            case .awake: return HKCategoryValueSleepAnalysis.awake.rawValue
            case .unknown(let value): return value
            }
        }

        var evidenceStage: SleepEvidenceSample.Stage {
            switch self {
            case .inBed: return .inBed
            case .asleep: return .asleep
            case .asleepCore: return .core
            case .asleepDeep: return .deep
            case .asleepREM: return .rem
            case .awake: return .awake
            case .unknown: return .unknown
            }
        }
    }
    
    struct SleepSegment {
        let start: Date
        let end: Date
        let stage: SleepStage
        let source: String
        var evidence: SleepEvidenceSample? = nil
    }

    struct NightBiometricsSummary: Equatable {
        let averageHeartRate: Double?
        let respiratoryRate: Double?
        let hrvMs: Double?
        let restingHeartRate: Double?
        let minHeartRate: Double?
        let oxygenSaturationPercent: Double?
        let minOxygenSaturationPercent: Double?
        let sleepingWristTemperatureCelsius: Double?
        let breathingDisturbances: Double?

        /// Explicit alias clarifying Apple Health HRV uses SDNN (ms), distinct from WHOOP RMSSD.
        var hrvSDNNMs: Double? { hrvMs }

        init(
            averageHeartRate: Double? = nil,
            respiratoryRate: Double? = nil,
            hrvMs: Double? = nil,
            restingHeartRate: Double? = nil,
            minHeartRate: Double? = nil,
            oxygenSaturationPercent: Double? = nil,
            minOxygenSaturationPercent: Double? = nil,
            sleepingWristTemperatureCelsius: Double? = nil,
            breathingDisturbances: Double? = nil
        ) {
            self.averageHeartRate = averageHeartRate
            self.respiratoryRate = respiratoryRate
            self.hrvMs = hrvMs
            self.restingHeartRate = restingHeartRate
            self.minHeartRate = minHeartRate
            self.oxygenSaturationPercent = oxygenSaturationPercent
            self.minOxygenSaturationPercent = minOxygenSaturationPercent
            self.sleepingWristTemperatureCelsius = sleepingWristTemperatureCelsius
            self.breathingDisturbances = breathingDisturbances
        }

        var hasAnyMetric: Bool {
            averageHeartRate != nil
                || minHeartRate != nil
                || respiratoryRate != nil
                || hrvMs != nil
                || restingHeartRate != nil
                || oxygenSaturationPercent != nil
                || sleepingWristTemperatureCelsius != nil
                || breathingDisturbances != nil
        }
    }

    struct TimelineBiometrics {
        let heartRate: [HeartRateDataPoint]
        let respiratoryRate: [RespiratoryRateDataPoint]
        let hrv: [HRVDataPoint]
        let summary: NightBiometricsSummary

        var hasAnyData: Bool {
            !heartRate.isEmpty || !respiratoryRate.isEmpty || !hrv.isEmpty || summary.hasAnyMetric
        }
    }
    
    // MARK: - Authorization
    
    /// Check if HealthKit is available
    var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    private static func defaultReadTypes() -> Set<HKObjectType> {
        var types: Set<HKObjectType> = [HKCategoryType(.sleepAnalysis)]
        var additionalIdentifiers: [HKQuantityTypeIdentifier] = [
            .heartRate,
            .respiratoryRate,
            .heartRateVariabilitySDNN,
            .restingHeartRate,
            .oxygenSaturation
        ]

        if #available(iOS 16.0, *) {
            additionalIdentifiers.append(.appleSleepingWristTemperature)
        }
        if #available(iOS 18.0, *) {
            additionalIdentifiers.append(.appleSleepingBreathingDisturbances)
        }

        for identifier in additionalIdentifiers {
            if let quantityType = HKQuantityType.quantityType(forIdentifier: identifier) {
                types.insert(quantityType)
            }
        }

        return types
    }
    
    /// Request HealthKit authorization for sleep data
    func requestAuthorization() async -> Bool {
        guard isAvailable else {
            lastError = "HealthKit is not available on this device"
            return false
        }

        do {
            _ = try await withTimeout(seconds: authorizationTimeoutSeconds) {
                try await self.requestAuthorizationViaCallback()
            }
            let preparation = await refreshReadAuthorization()
            if preparation == .ready {
                lastError = nil
                healthKitLog.info("HealthKit read request completed; readable data remains query-dependent")
            } else {
                lastError = "HealthKit access could not be prepared"
                healthKitLog.warning("HealthKit read access is not ready")
            }
            return preparation == .ready
        } catch AuthorizationError.timedOut {
            lastError = "HealthKit authorization timed out. Open Health and try again."
            healthKitLog.warning("Authorization timed out")
            return false
        } catch {
            lastError = error.localizedDescription
            healthKitLog.error("Authorization failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
    
    /// Check current authorization status
    func checkAuthorizationStatus() {
        guard isAvailable else {
            authorizationStatus = .notDetermined
            isAuthorized = false
            lastError = "HealthKit is not available on this device"
            return
        }

        Task { @MainActor in
            await refreshReadAuthorization()
        }
    }

    /// Prepares a query; HealthKit intentionally does not disclose actual read permission.
    func syncAuthorizationState() async {
        _ = await prepareReadAuthorization()
    }

    func prepareReadAuthorization() async -> HealthReadPreparation {
        guard isAvailable else {
            authorizationStatus = .notDetermined
            applyReadPreparation(.unavailable)
            return .unavailable
        }
        return await refreshReadAuthorization()
    }

    @discardableResult
    private func refreshReadAuthorization() async -> HealthReadPreparation {
        // This synchronous XPC can stall while HealthKit starts; keep it off the UI actor.
        authorizationStatus = await Task.detached(priority: .utility) {
            HKHealthStore().authorizationStatus(for: HKCategoryType(.sleepAnalysis))
        }.value
        let result = await Self.prepareReadAccess(status: { try await self.requestStatusForCoreSleepRead() },
                                                probe: { try await self.probeSleepReadAccess() })
        guard !Task.isCancelled else { return .transientFailure }
        if result == .ready {
            let fullStatus = try? await requestStatusForRead()
            hasAdditionalPermissionsToRequest = (fullStatus == .shouldRequest)
        } else {
            hasAdditionalPermissionsToRequest = false
        }
        applyReadPreparation(result)
        return result
    }

    static func prepareReadAccess(status: () async throws -> HKAuthorizationRequestStatus,
                                  probe: () async throws -> Bool) async -> HealthReadPreparation {
        do {
            switch try await status() {
            case .unnecessary: return try await probe() ? .ready : .unavailable
            case .shouldRequest, .unknown: return .unavailable
            @unknown default: return .unavailable
            }
        } catch {
            return isAuthorizationDenied(error) ? .unavailable : .transientFailure
        }
    }

    func applyReadPreparation(_ result: HealthReadPreparation) {
        switch result {
        case .ready:
            isAuthorized = true; lastError = nil
        case .unavailable:
            isAuthorized = false; lastError = "Apple Health access is unavailable. Check access in Settings."
        case .transientFailure:
            // Keep last prepared state; this is not evidence that current read access is granted.
            lastError = "Apple Health access status could not refresh. Try again."
        }
    }

    private func requestStatusForCoreSleepRead() async throws -> HKAuthorizationRequestStatus {
        let coreTypes: Set<HKObjectType> = [HKCategoryType(.sleepAnalysis)]
        return try await withCheckedThrowingContinuation { continuation in
            healthStore.getRequestStatusForAuthorization(toShare: [], read: coreTypes) { status, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: status)
                }
            }
        }
    }

    private func requestStatusForRead() async throws -> HKAuthorizationRequestStatus {
        try await withCheckedThrowingContinuation { continuation in
            healthStore.getRequestStatusForAuthorization(toShare: [], read: readTypes) { status, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: status)
                }
            }
        }
    }

    private func probeSleepReadAccess() async throws -> Bool {
        let sleepType = HKCategoryType(.sleepAnalysis)
        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now.addingTimeInterval(-86_400)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: .strictStartDate)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: 1,
                sortDescriptors: nil
            ) { _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: true)
                }
            }
            healthStore.execute(query)
        }
    }

    static func isAuthorizationDenied(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == HKErrorDomain,
              let code = HKError.Code(rawValue: nsError.code) else {
            return false
        }
        return [.errorAuthorizationDenied, .errorHealthDataUnavailable, .errorHealthDataRestricted,
                .errorAuthorizationNotDetermined, .errorRequiredAuthorizationDenied].contains(code)
    }

    private func requestAuthorizationViaCallback() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            healthStore.requestAuthorization(toShare: [], read: readTypes) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: success)
                }
            }
        }
    }

    private func withTimeout<T>(
        seconds: UInt64,
        operation: @MainActor @Sendable @escaping () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                throw AuthorizationError.timedOut
            }
            guard let result = try await group.next() else {
                throw AuthorizationError.timedOut
            }
            group.cancelAll()
            return result
        }
    }
    
    // MARK: - Sleep Data Queries
    
    /// Fetch sleep segments for a date range
    static func sleepSamplePredicate(from start: Date, to end: Date, options: HKQueryOptions = .strictStartDate) -> NSPredicate {
        HKQuery.predicateForSamples(withStart: start, end: end, options: options)
    }

    private func fetchSleepSegments(from start: Date, to end: Date, options: HKQueryOptions = .strictStartDate,
                                    limit: Int = HKObjectQueryNoLimit) async throws -> [SleepSegment] {
        let sleepType = HKCategoryType(.sleepAnalysis)
        let predicate = Self.sleepSamplePredicate(from: start, to: end, options: options)
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: sleepType,
                predicate: predicate,
                limit: limit,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                let receivedAt = Date()
                let segments = (samples as? [HKCategorySample] ?? []).map {
                    Self.sleepSegment(from: $0, receivedAt: receivedAt)
                }
                continuation.resume(returning: segments)
            }
            healthStore.execute(query)
        }
    }

    /// Raw bounded reporting query; deliberately avoids the consensus resolver's
    /// per-boundary scan over a month of data. No new permission request or write.
    func dashboardSleepEvidence(endingAt end: Date, timeZone: TimeZone) async throws -> DashboardSleepEvidence {
        guard HKHealthStore.isHealthDataAvailable() else { throw DashboardSnapshotError.invalidMetadata }
        let start = end.addingTimeInterval(-DashboardSleepEvidence.maximumRange)
        let segments = try await fetchSleepSegments(from: start, to: end, options: [],
                                                    limit: DashboardSleepEvidence.maximumSamples + 1)
        try Task.checkCancellation()
        guard segments.count <= DashboardSleepEvidence.maximumSamples else { throw DashboardSnapshotError.invalidPayload }
        let samples = try segments.map { segment -> SleepEvidenceSample in
            guard let sample = segment.evidence else { throw DashboardSnapshotError.invalidPayload }
            return sample
        }
        let packet = DashboardSleepEvidence(queryStart: start, queryEnd: end, completedAt: Date(),
                                             timeZoneID: timeZone.identifier, samples: samples)
        try packet.validate(capturedAt: packet.completedAt)
        return packet
    }

    /// Opt-in coverage for explicit bounds. Does not select or persist a treatment night.
    /// Empty successful queries mean unavailable observations, not verified read permission.
    func fetchSleepCoverage(from start: Date, to end: Date) async throws -> SleepIntervalCoverage? {
        try await fetchSleepEvidence(from: start, to: end)?.coverage
    }

    /// Full query snapshot for future reviewed-night consumers. No persistence or HealthKit writes.
    func fetchSleepEvidence(from start: Date, to end: Date) async throws -> SleepEvidenceResolution? {
        guard SleepIntervalCoverage.calculate(start: start, end: end, intervals: []) != nil else { return nil }
        let segments = try await fetchSleepSegments(from: start, to: end, options: [])
        return Self.sleepEvidence(from: segments, start: start, end: end)
    }

    /// Snapshot origin before clipping or legacy stage normalization loses sample boundaries.
    nonisolated static func sleepSegment(from sample: HKCategorySample, receivedAt: Date) -> SleepSegment {
        let revision = sample.sourceRevision
        var origin = SleepEvidenceSample.Origin(sourceName: revision.source.name,
                                                 bundleIdentifier: revision.source.bundleIdentifier)
        origin.sourceVersion = revision.version
        origin.productType = revision.productType
        let os = revision.operatingSystemVersion
        origin.operatingSystemVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        origin.deviceName = sample.device?.name
        origin.deviceManufacturer = sample.device?.manufacturer
        origin.deviceModel = sample.device?.model
        origin.deviceHardwareVersion = sample.device?.hardwareVersion
        origin.deviceFirmwareVersion = sample.device?.firmwareVersion
        origin.deviceSoftwareVersion = sample.device?.softwareVersion
        origin.timeZoneID = sample.metadata?[HKMetadataKeyTimeZone] as? String
        origin.receivedAt = receivedAt
        let stage = SleepStage.from(hkValue: sample.value)
        let evidence = SleepEvidenceSample(sampleID: sample.uuid.uuidString, start: sample.startDate,
            end: sample.endDate, rawCategory: sample.value, stage: stage.evidenceStage, origin: origin)
        return .init(start: sample.startDate, end: sample.endDate, stage: stage,
                     source: revision.source.name, evidence: evidence)
    }

    static func sleepEvidence(from segments: [SleepSegment], start: Date, end: Date) -> SleepEvidenceResolution? {
        let samples = segments.map { segment in
            segment.evidence ?? SleepEvidenceSample(sampleID: nil, start: segment.start, end: segment.end,
                rawCategory: segment.stage.categoryValue, stage: segment.stage.evidenceStage,
                origin: .init(sourceName: segment.source, bundleIdentifier: nil))
        }
        return SleepEvidenceResolution.calculate(start: start, end: end, samples: samples)
    }

    /// Conflicts remain unmeasured; the richer snapshot retains their reasons and original samples.
    static func sleepCoverage(from segments: [SleepSegment], start: Date, end: Date) -> SleepIntervalCoverage? {
        sleepEvidence(from: segments, start: start, end: end)?.coverage
    }

    private func fetchQuantitySamples(
        type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date
    ) async throws -> [HKQuantitySample] {
        guard let quantityType = HKQuantityType.quantityType(forIdentifier: type) else {
            return []
        }

        let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let sortDescriptor = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)

        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: quantityType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [sortDescriptor]
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                continuation.resume(returning: samples as? [HKQuantitySample] ?? [])
            }
            healthStore.execute(query)
        }
    }

    private func averageQuantityValue(samples: [HKQuantitySample], unit: HKUnit) -> Double? {
        guard !samples.isEmpty else { return nil }
        let total = samples.reduce(0.0) { partial, sample in
            partial + sample.quantity.doubleValue(for: unit)
        }
        return total / Double(samples.count)
    }

    static func normalizedSleepSegments(_ segments: [SleepSegment]) -> [SleepSegment] {
        let validSegments = segments.filter { $0.end > $0.start }
        guard validSegments.count > 1 else { return validSegments }

        let boundaries = Array(Set(validSegments.flatMap { [$0.start, $0.end] })).sorted()
        guard boundaries.count > 1 else { return validSegments.sorted { $0.start < $1.start } }

        var normalized: [SleepSegment] = []
        for index in 0..<(boundaries.count - 1) {
            let sliceStart = boundaries[index]
            let sliceEnd = boundaries[index + 1]
            guard sliceEnd > sliceStart else { continue }

            let covering = validSegments.filter { $0.start < sliceEnd && $0.end > sliceStart }
            guard let dominant = dominantSleepSegment(
                in: covering,
                sliceStart: sliceStart,
                sliceEnd: sliceEnd
            ) else {
                continue
            }

            appendMergedSleepSegment(dominant, to: &normalized)
        }

        return normalized
    }

    static func primaryNightSegments(
        from segments: [SleepSegment],
        maxGap: TimeInterval = 90 * 60,
        maxLeadingAwake: TimeInterval = 25 * 60,
        maxTrailingAwake: TimeInterval = 30 * 60,
        minimumSleepDuration: TimeInterval = 20 * 60
    ) -> [SleepSegment] {
        let sorted = normalizedSleepSegments(segments).sorted { $0.start < $1.start }
        guard !sorted.isEmpty else { return [] }

        let sleepOnly = sorted.filter(\.stage.isAsleep)
        guard !sleepOnly.isEmpty else { return [] }

        var sleepClusters: [[SleepSegment]] = []
        var current: [SleepSegment] = [sleepOnly[0]]

        for segment in sleepOnly.dropFirst() {
            guard let last = current.last else {
                current = [segment]
                continue
            }

            let gap = segment.start.timeIntervalSince(last.end)
            if gap > maxGap {
                sleepClusters.append(current)
                current = [segment]
            } else {
                current.append(segment)
            }
        }
        sleepClusters.append(current)

        guard let bestCluster = sleepClusters.max(by: { lhs, rhs in
            let lhsSleep = totalAsleepDuration(lhs)
            let rhsSleep = totalAsleepDuration(rhs)
            if lhsSleep == rhsSleep {
                return coverageDuration(lhs) < coverageDuration(rhs)
            }
            return lhsSleep < rhsSleep
        }),
        totalAsleepDuration(bestCluster) >= minimumSleepDuration,
        let sleepStart = bestCluster.first?.start,
        let sleepEnd = bestCluster.last?.end else {
            return []
        }

        let primary = sorted.filter { segment in
            if segment.stage.isAsleep {
                return segment.end > sleepStart && segment.start < sleepEnd
            }
            if segment.end > sleepStart && segment.start < sleepEnd {
                return true
            }
            if segment.end <= sleepStart {
                return sleepStart.timeIntervalSince(segment.end) <= maxLeadingAwake
                    && segment.end.timeIntervalSince(segment.start) <= maxLeadingAwake
            }
            if segment.start >= sleepEnd {
                return segment.start.timeIntervalSince(sleepEnd) <= maxTrailingAwake
                    && segment.end.timeIntervalSince(segment.start) <= maxTrailingAwake
            }
            return false
        }
        .sorted { $0.start < $1.start }

        return totalAsleepDuration(primary) >= minimumSleepDuration ? primary : []
    }

    /// Split-sleep-aware overnight selection for twice-nightly dosing (e.g., XYWAV Dose 1 + Dose 2).
    /// Preserves both overnight sleep bouts when separated by an awake gap up to 3 hours,
    /// while excluding brief naps (<45m) and distant daytime sleep (>14h total overnight span).
    static func overnightNightSegments(
        from segments: [SleepSegment],
        maxClusterGap: TimeInterval = 90 * 60,
        maxSplitNightGap: TimeInterval = 180 * 60,
        minimumSplitBoutDuration: TimeInterval = 45 * 60,
        maximumOvernightSpan: TimeInterval = 14 * 3600,
        maxLeadingAwake: TimeInterval = 25 * 60,
        maxTrailingAwake: TimeInterval = 30 * 60,
        minimumSleepDuration: TimeInterval = 20 * 60
    ) -> (segments: [SleepSegment], episodeCount: Int) {
        let sorted = normalizedSleepSegments(segments).sorted { $0.start < $1.start }
        guard !sorted.isEmpty else { return ([], 0) }

        let sleepOnly = sorted.filter(\.stage.isAsleep)
        guard !sleepOnly.isEmpty else { return ([], 0) }

        var sleepClusters: [[SleepSegment]] = []
        var current: [SleepSegment] = [sleepOnly[0]]
        for segment in sleepOnly.dropFirst() {
            guard let last = current.last else {
                current = [segment]
                continue
            }
            let gap = segment.start.timeIntervalSince(last.end)
            if gap > maxClusterGap {
                sleepClusters.append(current)
                current = [segment]
            } else {
                current.append(segment)
            }
        }
        sleepClusters.append(current)

        guard let anchorIndex = sleepClusters.indices.max(by: { lhsIndex, rhsIndex in
            let lhs = sleepClusters[lhsIndex]
            let rhs = sleepClusters[rhsIndex]
            let lhsSleep = totalAsleepDuration(lhs)
            let rhsSleep = totalAsleepDuration(rhs)
            if lhsSleep == rhsSleep {
                return coverageDuration(lhs) < coverageDuration(rhs)
            }
            return lhsSleep < rhsSleep
        }),
        totalAsleepDuration(sleepClusters[anchorIndex]) >= minimumSleepDuration else {
            return ([], 0)
        }

        var lowerIndex = anchorIndex
        var upperIndex = anchorIndex

        while lowerIndex > 0 {
            let candidate = sleepClusters[lowerIndex - 1]
            guard let candidateStart = candidate.first?.start,
                  let candidateEnd = candidate.last?.end,
                  let spanStart = sleepClusters[lowerIndex].first?.start,
                  let spanEnd = sleepClusters[upperIndex].last?.end else { break }
            let gap = spanStart.timeIntervalSince(candidateEnd)
            let combinedSpan = spanEnd.timeIntervalSince(candidateStart)
            if totalAsleepDuration(candidate) >= minimumSplitBoutDuration,
               gap <= maxSplitNightGap,
               combinedSpan <= maximumOvernightSpan {
                lowerIndex -= 1
            } else {
                break
            }
        }

        while upperIndex + 1 < sleepClusters.count {
            let candidate = sleepClusters[upperIndex + 1]
            guard let candidateStart = candidate.first?.start,
                  let candidateEnd = candidate.last?.end,
                  let spanStart = sleepClusters[lowerIndex].first?.start,
                  let spanEnd = sleepClusters[upperIndex].last?.end else { break }
            let gap = candidateStart.timeIntervalSince(spanEnd)
            let combinedSpan = candidateEnd.timeIntervalSince(spanStart)
            if totalAsleepDuration(candidate) >= minimumSplitBoutDuration,
               gap <= maxSplitNightGap,
               combinedSpan <= maximumOvernightSpan {
                upperIndex += 1
            } else {
                break
            }
        }

        guard let sleepStart = sleepClusters[lowerIndex].first?.start,
              let sleepEnd = sleepClusters[upperIndex].last?.end else {
            return ([], 0)
        }

        let selected = sorted.filter { segment in
            if segment.stage.isAsleep {
                return segment.end > sleepStart && segment.start < sleepEnd
            }
            if segment.end > sleepStart && segment.start < sleepEnd {
                return true
            }
            if segment.end <= sleepStart {
                return sleepStart.timeIntervalSince(segment.end) <= maxLeadingAwake
                    && segment.end.timeIntervalSince(segment.start) <= maxLeadingAwake
            }
            if segment.start >= sleepEnd {
                return segment.start.timeIntervalSince(sleepEnd) <= maxTrailingAwake
                    && segment.end.timeIntervalSince(segment.start) <= maxTrailingAwake
            }
            return false
        }
        .sorted { $0.start < $1.start }

        guard totalAsleepDuration(selected) >= minimumSleepDuration else { return ([], 0) }
        return (selected, upperIndex - lowerIndex + 1)
    }

    static func sleepNightSummary(
        from segments: [SleepSegment],
        nightStart: Date,
        mode: SleepNightDerivationMode = .primaryEpisode
    ) -> SleepNightSummary? {
        let sorted: [SleepSegment]
        let episodeCount: Int
        switch mode {
        case .primaryEpisode:
            sorted = primaryNightSegments(from: segments)
            episodeCount = sorted.isEmpty ? 0 : 1
        case .overnightSplitAware:
            let selection = overnightNightSegments(from: segments)
            sorted = selection.segments
            episodeCount = selection.episodeCount
        }
        guard !sorted.isEmpty else { return nil }

        let sleepOnset = sorted.first { $0.stage.isAsleep }?.start
        let finalWake = sorted.last { $0.stage.isAsleep }?.end
        let observationEnd = sorted.map(\.end).max()

        // Compute in-bed span from raw .inBed intervals overlapping this sleep episode
        // without double-counting overlapping sources.
        let inBedWindowStart = (sleepOnset ?? nightStart).addingTimeInterval(-60 * 60)
        let inBedWindowEnd = (observationEnd ?? finalWake ?? nightStart).addingTimeInterval(60 * 60)
        let rawInBedIntervals = mergedIntervals(
            segments
                .filter { $0.stage == .inBed && $0.end > inBedWindowStart && $0.start < inBedWindowEnd }
                .map { ($0.start, $0.end) }
        )
        let rawInBedTotalMinutes = rawInBedIntervals.reduce(0.0) { $0 + $1.1.timeIntervalSince($1.0) / 60 }
        let inBedMinutes: Double? = rawInBedTotalMinutes > 0 ? rawInBedTotalMinutes : nil
        let bedTime = sorted.first { $0.stage == .inBed }?.start ?? rawInBedIntervals.first?.0

        var firstWake: Date?
        var foundSleep = false
        var wakeCount = 0
        for segment in sorted {
            if segment.stage.isAsleep {
                foundSleep = true
            } else if foundSleep && segment.stage == .awake {
                if firstWake == nil {
                    firstWake = segment.start
                }
                wakeCount += 1
            }
        }

        // A trailing awake sample ends observation, not sleep.
        let hasWakeTransition = finalWake.map { end in
            sorted.contains { $0.stage == .awake && $0.start == end }
        } ?? false
        let ttfwMinutes = (sleepOnset != nil && firstWake != nil)
            ? firstWake!.timeIntervalSince(sleepOnset!) / 60
            : nil
        let totalSleepMinutes = totalAsleepDuration(sorted) / 60

        let coreSeconds = sorted.filter { $0.stage == .asleepCore }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
        let deepSeconds = sorted.filter { $0.stage == .asleepDeep }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
        let remSeconds = sorted.filter { $0.stage == .asleepREM }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
        let unspecifiedSeconds = sorted.filter { $0.stage == .asleep }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
        let hasExplicitStages = coreSeconds > 0 || deepSeconds > 0 || remSeconds > 0
        let intraSleepAwakeSeconds = sorted.reduce(0.0) { partial, segment in
            guard segment.stage == .awake,
                  let onset = sleepOnset,
                  let wake = finalWake,
                  segment.start >= onset,
                  segment.end <= wake else {
                return partial
            }
            return partial + segment.end.timeIntervalSince(segment.start)
        }
        let awakeMinutes: Double? = (hasExplicitStages || wakeCount > 0 || intraSleepAwakeSeconds > 0)
            ? (intraSleepAwakeSeconds / 60)
            : nil
        let sleepEfficiency: Double? = {
            guard totalSleepMinutes > 0 else { return nil }
            if let inBedMinutes, inBedMinutes >= totalSleepMinutes, inBedMinutes > 0 {
                return min(100, (totalSleepMinutes / inBedMinutes) * 100)
            }
            if let awakeMinutes, (totalSleepMinutes + awakeMinutes) > 0 {
                return min(100, (totalSleepMinutes / (totalSleepMinutes + awakeMinutes)) * 100)
            }
            return nil
        }()

        let sourceNames = Array(Set(sorted.map(\.source))).sorted()
        let source = sourceNames.isEmpty ? "Unknown" : sourceNames.joined(separator: ", ")
        let derivationVersion = episodeCount > 1 ? "overnight_split_aware_v1" : "primary_episode_boundary_v2"

        return SleepNightSummary(
            date: nightStart,
            bedTime: bedTime,
            sleepOnset: sleepOnset,
            firstWake: firstWake,
            finalWake: finalWake,
            ttfwMinutes: ttfwMinutes,
            totalSleepMinutes: totalSleepMinutes,
            wakeCount: wakeCount,
            source: source,
            recordedIntervals: sorted.filter { $0.stage.isAsleep || $0.stage == .awake }.map {
                RecordedSleepInterval(start: $0.start, end: $0.end, asleep: $0.stage.isAsleep)
            },
            observationEnd: observationEnd,
            finalWakeBasis: hasWakeTransition ? "observed_sleep_to_awake" : "last_observed_sleep_end",
            derivationVersion: derivationVersion,
            coreSleepMinutes: hasExplicitStages ? coreSeconds / 60 : nil,
            deepSleepMinutes: hasExplicitStages ? deepSeconds / 60 : nil,
            remSleepMinutes: hasExplicitStages ? remSeconds / 60 : nil,
            unspecifiedSleepMinutes: unspecifiedSeconds > 0 ? unspecifiedSeconds / 60 : nil,
            awakeMinutes: awakeMinutes,
            inBedMinutes: inBedMinutes,
            sleepEfficiency: sleepEfficiency,
            sleepEpisodeCount: episodeCount
        )
    }

    private static func mergedIntervals(_ intervals: [(Date, Date)]) -> [(Date, Date)] {
        let valid = intervals.filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }
        guard !valid.isEmpty else { return [] }
        var merged: [(Date, Date)] = [valid[0]]
        for interval in valid.dropFirst() {
            if let last = merged.last, interval.0 <= last.1 {
                merged[merged.count - 1] = (last.0, max(last.1, interval.1))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }

    private static func dominantSleepSegment(
        in segments: [SleepSegment],
        sliceStart: Date,
        sliceEnd: Date
    ) -> SleepSegment? {
        segments
            .map { segment in
                (
                    segment: segment,
                    overlap: min(segment.end, sliceEnd).timeIntervalSince(max(segment.start, sliceStart)),
                    priority: stagePriority(segment.stage)
                )
            }
            .filter { $0.overlap > 0 }
            .max { lhs, rhs in
                if lhs.overlap == rhs.overlap {
                    if lhs.priority == rhs.priority {
                        // Stable bookkeeping, not a ranking of device accuracy.
                        if lhs.segment.source != rhs.segment.source {
                            return lhs.segment.source > rhs.segment.source
                        }
                        return lhs.segment.stage.categoryValue > rhs.segment.stage.categoryValue
                    }
                    return lhs.priority < rhs.priority
                }
                return lhs.overlap < rhs.overlap
            }
            .map {
                SleepSegment(
                    start: sliceStart,
                    end: sliceEnd,
                    stage: $0.segment.stage,
                    source: $0.segment.source
                )
            }
    }

    private static func stagePriority(_ stage: SleepStage) -> Int {
        switch stage {
        case .inBed:
            return 0
        case .asleep:
            return 1
        case .asleepCore:
            return 2
        case .asleepDeep:
            return 3
        case .asleepREM:
            return 3
        case .awake:
            return 4
        case .unknown:
            // Unrecognized overlapping evidence must not create classified coverage.
            return 5
        }
    }

    private static func appendMergedSleepSegment(_ segment: SleepSegment, to segments: inout [SleepSegment]) {
        guard let last = segments.last,
              last.stage == segment.stage,
              last.end == segment.start else {
            segments.append(segment)
            return
        }

        let source = last.source == segment.source ? last.source : "Multiple Sources"
        segments[segments.count - 1] = SleepSegment(
            start: last.start,
            end: segment.end,
            stage: last.stage,
            source: source
        )
    }

    private static func totalAsleepDuration(_ segments: [SleepSegment]) -> TimeInterval {
        segments
            .filter(\.stage.isAsleep)
            .reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }

    private static func coverageDuration(_ segments: [SleepSegment]) -> TimeInterval {
        guard let start = segments.map(\.start).min(),
              let end = segments.map(\.end).max() else {
            return 0
        }
        return end.timeIntervalSince(start)
    }

    /// Analyze a single night's sleep data
    private func analyzeSleepNight(segments: [SleepSegment], nightStart: Date) -> SleepNightSummary? {
        Self.sleepNightSummary(from: segments, nightStart: nightStart)
    }

    /// Read-only dashboard history with split-sleep awareness and overnight biometrics.
    /// Does not change the TTFW baseline or dose suggestions.
    func dashboardSleepHistory(days: Int, through now: Date, calendar: Calendar = .current) async throws -> [SleepNightSummary] {
        let count = max(1, min(days, 730))
        let start = calendar.date(byAdding: .day, value: -count, to: now)!
        let segments = try await fetchSleepSegments(from: start, to: now, options: [])
        let summaries = Self.dashboardSleepSummaries(
            segments: segments,
            days: count,
            through: now,
            calendar: calendar,
            mode: .overnightSplitAware
        )
        return await enrichSummariesWithBiometrics(summaries, queryEnd: now, calendar: calendar)
    }

    /// A captured dashboard window, including a reviewed historical cutoff.
    func dashboardSleepHistory(days: Int, from start: Date, through end: Date,
                               calendar: Calendar) async throws -> [SleepNightSummary] {
        guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite, start < end,
              (1...730).contains(days) else { throw DashboardSnapshotError.invalidMetadata }
        let segments = try await fetchSleepSegments(from: start, to: end, options: [])
        try Task.checkCancellation()
        let summaries = Self.dashboardSleepSummaries(
            segments: segments,
            days: days,
            before: end,
            calendar: calendar,
            mode: .overnightSplitAware
        )
        try Task.checkCancellation()
        return await enrichSummariesWithBiometrics(summaries, queryEnd: end, calendar: calendar)
    }

    static func dashboardSleepSummaries(
        segments: [SleepSegment],
        days: Int,
        before end: Date,
        calendar: Calendar,
        mode: SleepNightDerivationMode = .primaryEpisode
    ) -> [SleepNightSummary] {
        guard end.timeIntervalSince1970.isFinite else { return [] }
        let lastIncluded = Date(timeIntervalSince1970: end.timeIntervalSince1970.nextDown)
        return dashboardSleepSummaries(segments: segments, days: days, through: lastIncluded, calendar: calendar, mode: mode)
    }

    static func dashboardSleepSummaries(
        segments: [SleepSegment],
        days: Int,
        through now: Date,
        calendar: Calendar = .current,
        mode: SleepNightDerivationMode = .primaryEpisode
    ) -> [SleepNightSummary] {
        let today = calendar.startOfDay(for: now)
        let anchor = calendar.component(.hour, from: now) >= 18 ? today
            : calendar.date(byAdding: .day, value: -1, to: today)!
        var summaries: [SleepNightSummary] = []
        for offset in 0..<max(1, min(days, 730)) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: anchor),
                  let next = calendar.date(byAdding: .day, value: 1, to: day),
                  let lower = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day),
                  let upper = calendar.date(bySettingHour: 15, minute: 0, second: 0, of: next) else { continue }
            let samples = segments.filter { $0.start >= lower && $0.start < upper && $0.start <= now }
            if let summary = sleepNightSummary(from: samples, nightStart: day, mode: mode) {
                summaries.append(summary)
            }
        }
        return summaries.sorted { $0.date > $1.date }
    }

    // MARK: - TTFW Baseline Computation
    
    /// Fetch sleep history and compute TTFW baseline
    /// - Parameter days: Number of nights to analyze (14-30 recommended)
    func computeTTFWBaseline(days: Int = 14) async {
        guard isAvailable else {
            lastError = "HealthKit not available"
            return
        }
        
        let calendar = Calendar.current
        let now = Date()
        guard let startDate = calendar.date(byAdding: .day, value: -(days + 1), to: now) else { return }
        
        do {
            let segments = try await fetchSleepSegments(from: startDate, to: now, options: [])
            let nightSummaries = Self.dashboardSleepSummaries(
                segments: segments,
                days: days,
                through: now,
                calendar: calendar,
                mode: .overnightSplitAware
            )
            
            sleepHistory = await enrichSummariesWithBiometrics(nightSummaries, queryEnd: now, calendar: calendar)
            
            // Compute average TTFW from nights that have data
            let validTTFWs = sleepHistory.compactMap { $0.ttfwMinutes }
            if !validTTFWs.isEmpty {
                ttfwBaseline = validTTFWs.reduce(0, +) / Double(validTTFWs.count)
                healthKitLog.info("TTFW baseline computed: \(self.ttfwBaseline ?? 0, privacy: .private) min from \(validTTFWs.count, privacy: .public) nights")
            } else {
                ttfwBaseline = nil
                healthKitLog.warning("No TTFW data found in \(days, privacy: .public) nights")
            }
            
        } catch {
            lastError = error.localizedDescription
            healthKitLog.error("Failed to fetch sleep data: \(error.localizedDescription, privacy: .public)")
        }
    }
    
    // MARK: - Same-Night Nudge
    
    /// Calculate suggested nudge based on TTFW baseline
    /// Returns suggested adjustment in minutes (-15 to +15)
    func calculateNudgeSuggestion() -> Int? {
        guard let baseline = ttfwBaseline else { return nil }
        
        // Target: wake up around baseline TTFW
        // If baseline TTFW is 180 min and target interval is 165 min,
        // suggest +15 min nudge
        let targetInterval = UserSettingsManager.shared.targetIntervalMinutes
        let diff = Int(baseline) - targetInterval
        
        // Clamp to ±15 min
        return max(-15, min(15, diff))
    }
    
    /// Check if tonight's sleep pattern suggests adjusting wake time
    /// - Parameters:
    ///   - dose1Time: When Dose 1 was taken
    ///   - currentTargetMinutes: Current target interval
    /// - Returns: Suggested new target, or nil if no change
    func sameNightNudge(dose1Time: Date, currentTargetMinutes: Int) async -> Int? {
        // For same-night nudge, we need recent sleep pattern
        // This is a simplified version - real implementation would analyze
        // tonight's sleep stages in real-time
        
        guard let baseline = ttfwBaseline else { return nil }
        
        // Only suggest if significant difference (>10 min)
        let diff = Int(baseline) - currentTargetMinutes
        if abs(diff) >= 10 {
            // Suggest moving toward baseline, clamped to valid options
            let validOptions = [165, 180, 195, 210, 225]
            let suggested = currentTargetMinutes + (diff > 0 ? 15 : -15)
            
            // Find closest valid option
            return validOptions.min(by: { abs($0 - suggested) < abs($1 - suggested) })
        }
        
        return nil
    }

    // MARK: - Timeline Integration
    
    /// Fetch sleep segments for timeline visualization
    /// - Parameters:
    ///   - from: Start date of the range
    ///   - to: End date of the range
    /// - Returns: Non-overlapping primary-night SleepSegment values for timeline display
    func fetchSegmentsForTimeline(from start: Date, to end: Date) async throws -> [SleepSegment] {
        Self.overnightNightSegments(from: try await fetchSleepSegments(from: start, to: end, options: [])).segments
    }

    func fetchNightBiometrics(
        from start: Date,
        to end: Date,
        matching sleepSegments: [SleepSegment] = []
    ) async throws -> NightBiometricsSummary {
        let range = Self.overnightSleepBiometricRange(
            from: sleepSegments,
            fallbackStart: start,
            fallbackEnd: end
        )
        let timeline = try await fetchTimelineBiometrics(from: range.start, to: range.end)
        return timeline.summary
    }

    static func primarySleepBiometricRange(
        from sleepSegments: [SleepSegment],
        fallbackStart: Date,
        fallbackEnd: Date
    ) -> (start: Date, end: Date) {
        let primary = primaryNightSegments(from: sleepSegments)
        guard let start = primary.map(\.start).min(),
              let end = primary.map(\.end).max(),
              end > start else {
            return (fallbackStart, fallbackEnd)
        }
        return (start, end)
    }

    static func overnightSleepBiometricRange(
        from sleepSegments: [SleepSegment],
        fallbackStart: Date,
        fallbackEnd: Date
    ) -> (start: Date, end: Date) {
        let overnight = overnightNightSegments(from: sleepSegments).segments
        guard let start = overnight.map(\.start).min(),
              let end = overnight.map(\.end).max(),
              end > start else {
            return (fallbackStart, fallbackEnd)
        }
        return (start, end)
    }

    private func fetchOptionalQuantitySamples(
        type: HKQuantityTypeIdentifier,
        from start: Date,
        to end: Date
    ) async -> [HKQuantitySample] {
        do {
            return try await fetchQuantitySamples(type: type, from: start, to: end)
        } catch {
            return []
        }
    }

    private func minimumQuantityValue(samples: [HKQuantitySample], unit: HKUnit) -> Double? {
        samples.map { $0.quantity.doubleValue(for: unit) }.min()
    }

    func fetchTimelineBiometrics(from start: Date, to end: Date) async throws -> TimelineBiometrics {
        let dailyEnd = end.addingTimeInterval(6 * 3600)
        async let heartRateSamples = fetchQuantitySamples(type: .heartRate, from: start, to: end)
        async let respiratorySamples = fetchQuantitySamples(type: .respiratoryRate, from: start, to: end)
        async let hrvSamples = fetchQuantitySamples(type: .heartRateVariabilitySDNN, from: start, to: end)
        async let restingHeartRateSamples = fetchQuantitySamples(type: .restingHeartRate, from: start, to: dailyEnd)
        async let oxygenSamples = fetchOptionalQuantitySamples(type: .oxygenSaturation, from: start, to: end)
        async let wristTempSamples: [HKQuantitySample] = {
            if #available(iOS 16.0, *) {
                return await self.fetchOptionalQuantitySamples(type: .appleSleepingWristTemperature, from: start, to: dailyEnd)
            }
            return []
        }()
        async let breathingSamples: [HKQuantitySample] = {
            if #available(iOS 18.0, *) {
                return await self.fetchOptionalQuantitySamples(type: .appleSleepingBreathingDisturbances, from: start, to: dailyEnd)
            }
            return []
        }()

        let heartUnit = HKUnit.count().unitDivided(by: .minute())
        let respiratoryUnit = HKUnit.count().unitDivided(by: .minute())
        let hrvUnit = HKUnit.secondUnit(with: .milli)
        let percentUnit = HKUnit.percent()
        let celsiusUnit = HKUnit.degreeCelsius()
        let countUnit = HKUnit.count()

        let heartSamples = try await heartRateSamples
        let respiratory = try await respiratorySamples
        let hrv = try await hrvSamples
        let resting = try await restingHeartRateSamples
        let oxygen = await oxygenSamples
        let wristTemp = await wristTempSamples
        let breathing = await breathingSamples

        let heartRate = heartSamples.map {
            HeartRateDataPoint(timestamp: $0.startDate, bpm: $0.quantity.doubleValue(for: heartUnit))
        }
        let respiratoryRate = respiratory.map {
            RespiratoryRateDataPoint(timestamp: $0.startDate, breathsPerMinute: $0.quantity.doubleValue(for: respiratoryUnit))
        }
        let hrvData = hrv.map {
            HRVDataPoint(timestamp: $0.startDate, valueMs: $0.quantity.doubleValue(for: hrvUnit), metric: .sdnn)
        }

        let avgSpO2 = averageQuantityValue(samples: oxygen, unit: percentUnit).map { $0 * 100 }
        let minSpO2 = minimumQuantityValue(samples: oxygen, unit: percentUnit).map { $0 * 100 }

        let summary = NightBiometricsSummary(
            averageHeartRate: averageQuantityValue(samples: heartSamples, unit: heartUnit),
            respiratoryRate: averageQuantityValue(samples: respiratory, unit: respiratoryUnit),
            hrvMs: averageQuantityValue(samples: hrv, unit: hrvUnit),
            restingHeartRate: averageQuantityValue(samples: resting, unit: heartUnit),
            minHeartRate: minimumQuantityValue(samples: heartSamples, unit: heartUnit),
            oxygenSaturationPercent: avgSpO2,
            minOxygenSaturationPercent: minSpO2,
            sleepingWristTemperatureCelsius: averageQuantityValue(samples: wristTemp, unit: celsiusUnit),
            breathingDisturbances: averageQuantityValue(samples: breathing, unit: countUnit)
        )

        return TimelineBiometrics(
            heartRate: heartRate,
            respiratoryRate: respiratoryRate,
            hrv: hrvData,
            summary: summary
        )
    }

    /// Batch-fetches overnight Apple Health biometrics in 7 parallel range queries
    /// and matches each sample into the corresponding night's sleep window.
    private func enrichSummariesWithBiometrics(
        _ summaries: [SleepNightSummary],
        queryEnd: Date,
        calendar: Calendar
    ) async -> [SleepNightSummary] {
        guard !summaries.isEmpty, isAvailable else { return summaries }

        // Cap high-density HR/SpO2 biometric lookback to 90 days for responsiveness while
        // preserving full sleep-stage history across longer ranges.
        let biometricCutoff = calendar.date(byAdding: .day, value: -90, to: queryEnd) ?? queryEnd.addingTimeInterval(-90 * 86_400)
        let eligibleStarts = summaries.compactMap { $0.sleepOnset ?? $0.bedTime ?? $0.date }.filter { $0 >= biometricCutoff }
        guard let earliest = eligibleStarts.min() else { return summaries }
        let rangeStart = earliest.addingTimeInterval(-2 * 3600)
        let rangeEnd = min(Date(), queryEnd.addingTimeInterval(6 * 3600))
        guard rangeEnd > rangeStart else { return summaries }

        async let hrSamples = fetchOptionalQuantitySamples(type: .heartRate, from: rangeStart, to: rangeEnd)
        async let rrSamples = fetchOptionalQuantitySamples(type: .respiratoryRate, from: rangeStart, to: rangeEnd)
        async let hrvSamples = fetchOptionalQuantitySamples(type: .heartRateVariabilitySDNN, from: rangeStart, to: rangeEnd)
        async let rhrSamples = fetchOptionalQuantitySamples(type: .restingHeartRate, from: rangeStart, to: rangeEnd)
        async let spo2Samples = fetchOptionalQuantitySamples(type: .oxygenSaturation, from: rangeStart, to: rangeEnd)
        async let tempSamples: [HKQuantitySample] = {
            if #available(iOS 16.0, *) {
                return await self.fetchOptionalQuantitySamples(type: .appleSleepingWristTemperature, from: rangeStart, to: rangeEnd)
            }
            return []
        }()
        async let breathSamples: [HKQuantitySample] = {
            if #available(iOS 18.0, *) {
                return await self.fetchOptionalQuantitySamples(type: .appleSleepingBreathingDisturbances, from: rangeStart, to: rangeEnd)
            }
            return []
        }()

        let heart = await hrSamples
        let resp = await rrSamples
        let hrv = await hrvSamples
        let rhr = await rhrSamples
        let spo2 = await spo2Samples
        let temp = await tempSamples
        let breath = await breathSamples

        let heartUnit = HKUnit.count().unitDivided(by: .minute())
        let respUnit = HKUnit.count().unitDivided(by: .minute())
        let hrvUnit = HKUnit.secondUnit(with: .milli)
        let percentUnit = HKUnit.percent()
        let celsiusUnit = HKUnit.degreeCelsius()
        let countUnit = HKUnit.count()

        return summaries.map { summary in
            guard let onset = summary.sleepOnset ?? summary.bedTime,
                  let wake = summary.finalWake ?? summary.observationEnd,
                  wake > onset,
                  onset >= biometricCutoff else {
                return summary
            }

            let wakeDayStart = calendar.startOfDay(for: wake)
            let wakeDayEnd = calendar.date(byAdding: .day, value: 1, to: wakeDayStart) ?? wake.addingTimeInterval(12 * 3600)
            let dailyStart = min(onset, wakeDayStart)
            let dailyEnd = max(wake.addingTimeInterval(4 * 3600), wakeDayEnd)

            let nightHR = heart.filter { $0.startDate >= onset && $0.startDate <= wake }
            let nightRR = resp.filter { $0.startDate >= onset && $0.startDate <= wake }
            let nightHRV = hrv.filter { $0.startDate >= onset && $0.startDate <= wake }
            let nightSpO2 = spo2.filter { $0.startDate >= onset && $0.startDate <= wake }
            let nightRHR = rhr.filter { $0.startDate >= dailyStart && $0.startDate < dailyEnd }
            let nightTemp = temp.filter { $0.startDate >= dailyStart && $0.startDate < dailyEnd }
            let nightBreath = breath.filter { $0.startDate >= dailyStart && $0.startDate < dailyEnd }

            let biometrics = NightBiometricsSummary(
                averageHeartRate: averageQuantityValue(samples: nightHR, unit: heartUnit),
                respiratoryRate: averageQuantityValue(samples: nightRR, unit: respUnit),
                hrvMs: averageQuantityValue(samples: nightHRV, unit: hrvUnit),
                restingHeartRate: averageQuantityValue(samples: nightRHR, unit: heartUnit),
                minHeartRate: minimumQuantityValue(samples: nightHR, unit: heartUnit),
                oxygenSaturationPercent: averageQuantityValue(samples: nightSpO2, unit: percentUnit).map { $0 * 100 },
                minOxygenSaturationPercent: minimumQuantityValue(samples: nightSpO2, unit: percentUnit).map { $0 * 100 },
                sleepingWristTemperatureCelsius: averageQuantityValue(samples: nightTemp, unit: celsiusUnit),
                breathingDisturbances: averageQuantityValue(samples: nightBreath, unit: countUnit)
            )

            var enriched = summary
            enriched.biometrics = biometrics.hasAnyMetric ? biometrics : nil
            return enriched
        }
    }

    // MARK: - Live Per-Metric Diagnostics

    /// Probes every Apple Health metric DoseTap reads over the last `days` days.
    /// Empty results indicate either no samples in the window or read permission turned off in Health.
    func runDiagnostics(days: Int = 14) async -> [MetricDiagnostic] {
        guard isAvailable else { return [] }
        let now = Date()
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: -days, to: now) ?? now.addingTimeInterval(-Double(days) * 86_400)

        let heartUnit = HKUnit.count().unitDivided(by: .minute())
        let hrvUnit = HKUnit.secondUnit(with: .milli)
        let percentUnit = HKUnit.percent()
        let celsiusUnit = HKUnit.degreeCelsius()
        let countUnit = HKUnit.count()

        enum SampleProbeResult {
            case success([HKQuantitySample])
            case failure(String)
        }

        enum SleepProbeResult {
            case success([SleepSegment])
            case failure(String)
        }

        func probeQuantity(_ type: HKQuantityTypeIdentifier) async -> SampleProbeResult {
            do {
                return .success(try await self.fetchQuantitySamples(type: type, from: start, to: now))
            } catch {
                return .failure(error.localizedDescription)
            }
        }

        func makeQuantityDiagnostic(
            id: String,
            name: String,
            detail: String,
            result: SampleProbeResult,
            unit: HKUnit,
            format: (Double) -> String
        ) -> MetricDiagnostic {
            switch result {
            case .success(let samples):
                let latest = samples.last.map { format($0.quantity.doubleValue(for: unit)) }
                return MetricDiagnostic(
                    id: id,
                    name: name,
                    detail: detail,
                    sampleCount: samples.count,
                    latestReading: latest,
                    status: samples.isEmpty ? .noRecentSamples : .readable
                )
            case .failure(let message):
                return MetricDiagnostic(id: id, name: name, detail: detail, sampleCount: 0, latestReading: nil, status: .queryError(message))
            }
        }

        async let sleepProbe: SleepProbeResult = {
            do {
                return .success(try await self.fetchSleepSegments(from: start, to: now, options: []))
            } catch {
                return .failure(error.localizedDescription)
            }
        }()
        async let hrProbe = probeQuantity(.heartRate)
        async let rhrProbe = probeQuantity(.restingHeartRate)
        async let hrvProbe = probeQuantity(.heartRateVariabilitySDNN)
        async let rrProbe = probeQuantity(.respiratoryRate)
        async let spo2Probe = probeQuantity(.oxygenSaturation)
        async let tempProbe: SampleProbeResult? = {
            if #available(iOS 16.0, *) {
                return await probeQuantity(.appleSleepingWristTemperature)
            }
            return nil
        }()
        async let breathProbe: SampleProbeResult? = {
            if #available(iOS 18.0, *) {
                return await probeQuantity(.appleSleepingBreathingDisturbances)
            }
            return nil
        }()

        let sleepResult = await sleepProbe
        let sleepDiag: MetricDiagnostic
        switch sleepResult {
        case .success(let segments):
            let nights = Self.dashboardSleepSummaries(segments: segments, days: days, through: now, calendar: calendar, mode: .overnightSplitAware)
            let latest = nights.first.map { summary -> String in
                let h = Int(summary.totalSleepMinutes) / 60
                let m = Int(summary.totalSleepMinutes.rounded()) % 60
                let stagesNote = summary.hasStageBreakdown ? " (with stages)" : ""
                return "\(h)h \(m)m\(stagesNote)"
            }
            sleepDiag = MetricDiagnostic(
                id: "sleepAnalysis",
                name: "Sleep Analysis",
                detail: "Sleep stages, onset, wake & TTFW",
                sampleCount: nights.count,
                latestReading: latest,
                status: nights.isEmpty ? .noRecentSamples : .readable
            )
        case .failure(let message):
            sleepDiag = MetricDiagnostic(id: "sleepAnalysis", name: "Sleep Analysis", detail: "Sleep stages, onset, wake & TTFW", sampleCount: 0, latestReading: nil, status: .queryError(message))
        }

        let hrDiag = makeQuantityDiagnostic(
            id: "heartRate", name: "Heart Rate", detail: "Overnight average & minimum bpm",
            result: await hrProbe, unit: heartUnit, format: { String(format: "%.0f bpm", $0) }
        )
        let rhrDiag = makeQuantityDiagnostic(
            id: "restingHeartRate", name: "Resting Heart Rate", detail: "Daily resting heart rate",
            result: await rhrProbe, unit: heartUnit, format: { String(format: "%.0f bpm", $0) }
        )
        let hrvDiag = makeQuantityDiagnostic(
            id: "hrvSDNN", name: "HRV (SDNN)", detail: "Apple Watch SDNN (distinct from WHOOP RMSSD)",
            result: await hrvProbe, unit: hrvUnit, format: { String(format: "%.0f ms", $0) }
        )
        let rrDiag = makeQuantityDiagnostic(
            id: "respiratoryRate", name: "Respiratory Rate", detail: "Overnight breaths per minute",
            result: await rrProbe, unit: heartUnit, format: { String(format: "%.1f brpm", $0) }
        )
        let spo2Diag = makeQuantityDiagnostic(
            id: "oxygenSaturation", name: "Blood Oxygen (SpO2)", detail: "Overnight average & min SpO2",
            result: await spo2Probe, unit: percentUnit, format: { String(format: "%.0f%%", $0 * 100) }
        )
        let tempResult = await tempProbe
        let tempDiag: MetricDiagnostic
        if let tempResult {
            tempDiag = makeQuantityDiagnostic(
                id: "sleepingWristTemp", name: "Sleeping Wrist Temp", detail: "Apple Watch Series 8 / Ultra+",
                result: tempResult, unit: celsiusUnit, format: { Self.formatWristTemperature(celsius: $0) }
            )
        } else {
            tempDiag = MetricDiagnostic(id: "sleepingWristTemp", name: "Sleeping Wrist Temp", detail: "Requires iOS 16+", sampleCount: 0, latestReading: nil, status: .unsupportedOS)
        }

        let breathResult = await breathProbe
        let breathDiag: MetricDiagnostic
        if let breathResult {
            breathDiag = makeQuantityDiagnostic(
                id: "breathingDisturbances", name: "Breathing Disturbances", detail: "Overnight breathing index (iOS 18+)",
                result: breathResult, unit: countUnit, format: { String(format: "%.1f", $0) }
            )
        } else {
            breathDiag = MetricDiagnostic(id: "breathingDisturbances", name: "Breathing Disturbances", detail: "Requires iOS 18+", sampleCount: 0, latestReading: nil, status: .unsupportedOS)
        }

        return [sleepDiag, hrDiag, rhrDiag, hrvDiag, rrDiag, spo2Diag, tempDiag, breathDiag]
    }

    nonisolated static func formatWristTemperature(celsius: Double) -> String {
        let measurement = Measurement(value: celsius, unit: UnitTemperature.celsius)
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .naturalScale
        formatter.numberFormatter.maximumFractionDigits = 1
        return formatter.string(from: measurement)
    }
    
    /// Convert HealthKit sleep stage to timeline display stage
    static func mapToDisplayStage(_ hkStage: SleepStage) -> SleepDisplayStage? {
        switch hkStage {
        case .awake: return .awake
        case .inBed, .unknown: return nil // Neither establishes awake or asleep.
        case .asleep, .asleepCore: return .core
        case .asleepDeep: return .deep
        case .asleepREM: return .rem
        }
    }
}

// MARK: - Display Stage Type (matches SleepStageTimeline)

/// Sleep stage enum for timeline display, matches SleepStageTimeline.SleepStage
enum SleepDisplayStage: String, CaseIterable {
    case awake = "Awake"
    case light = "Light"
    case core = "Core"
    case deep = "Deep"
    case rem = "REM"
}
