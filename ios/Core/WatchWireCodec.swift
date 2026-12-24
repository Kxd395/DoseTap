import Foundation

public struct WatchDecodedEnvelope: Sendable {
    public let type: WatchMessageType
    public let payloadData: Data
    public let snapshotData: Data?

    public init(type: WatchMessageType, payloadData: Data, snapshotData: Data?) {
        self.type = type
        self.payloadData = payloadData
        self.snapshotData = snapshotData
    }
}

public enum WatchWireCodec {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    // MARK: - Data Encoding / Decoding (Sendable across concurrency boundaries)

    public static func encodeCommandData(_ command: WatchCommand) throws -> Data {
        let data = try makeEncoder().encode(command)
        guard data.count <= WatchCompanionSchema.maxCommandBytes else {
            throw WatchWireCodecError.payloadTooLarge(bytes: data.count, limit: WatchCompanionSchema.maxCommandBytes)
        }
        return data
    }

    public static func decodeCommandData(_ data: Data) -> Result<WatchCommand, WatchRejectCode> {
        guard data.count <= WatchCompanionSchema.maxCommandBytes else {
            return .failure(.payloadTooLarge)
        }
        do {
            let command = try makeDecoder().decode(WatchCommand.self, from: data)
            guard command.schemaVersion == WatchCompanionSchema.version else {
                return .failure(.unsupportedSchema)
            }
            return .success(command)
        } catch {
            return .failure(.malformed)
        }
    }

    public static func encodeSnapshotData(_ snapshot: WatchSessionSnapshot) throws -> Data {
        let data = try makeEncoder().encode(snapshot)
        guard data.count <= WatchCompanionSchema.maxSnapshotBytes else {
            throw WatchWireCodecError.payloadTooLarge(bytes: data.count, limit: WatchCompanionSchema.maxSnapshotBytes)
        }
        return data
    }

    public static func decodeSnapshotData(_ data: Data) -> Result<WatchSessionSnapshot, WatchRejectCode> {
        guard data.count <= WatchCompanionSchema.maxSnapshotBytes else {
            return .failure(.payloadTooLarge)
        }
        do {
            let snapshot = try makeDecoder().decode(WatchSessionSnapshot.self, from: data)
            guard snapshot.schemaVersion == WatchCompanionSchema.version else {
                return .failure(.unsupportedSchema)
            }
            return .success(snapshot)
        } catch {
            return .failure(.malformed)
        }
    }

    public static func encodeAckData(_ ack: WatchCommandAck) throws -> Data {
        try makeEncoder().encode(ack)
    }

    public static func decodeAckData(_ data: Data) -> Result<WatchCommandAck, WatchRejectCode> {
        guard data.count <= WatchCompanionSchema.maxCommandBytes else {
            return .failure(.payloadTooLarge)
        }
        do {
            let ack = try makeDecoder().decode(WatchCommandAck.self, from: data)
            guard ack.schemaVersion == WatchCompanionSchema.version else {
                return .failure(.unsupportedSchema)
            }
            return .success(ack)
        } catch {
            return .failure(.malformed)
        }
    }

    public static func encodeAckBatchData(_ acks: [WatchCommandAck]) throws -> Data {
        try makeEncoder().encode(acks)
    }

    public static func decodeAckBatchData(_ data: Data) -> Result<[WatchCommandAck], WatchRejectCode> {
        guard data.count <= WatchCompanionSchema.maxSnapshotBytes else {
            return .failure(.payloadTooLarge)
        }
        do {
            let acks = try makeDecoder().decode([WatchCommandAck].self, from: data)
            guard acks.allSatisfy({ $0.schemaVersion == WatchCompanionSchema.version }) else {
                return .failure(.unsupportedSchema)
            }
            return .success(acks)
        } catch {
            return .failure(.malformed)
        }
    }

    // MARK: - WCSession Plist Dictionary Envelopes

    public static func encodeCommandEnvelope(_ command: WatchCommand) throws -> [String: Any] {
        let payloadData = try encodeCommandData(command)
        return [
            WatchCompanionSchema.schemaKey: WatchCompanionSchema.version,
            WatchCompanionSchema.typeKey: WatchMessageType.command.rawValue,
            WatchCompanionSchema.payloadKey: payloadData
        ]
    }

    public static func encodeSnapshotEnvelope(_ snapshot: WatchSessionSnapshot) throws -> [String: Any] {
        let payloadData = try encodeSnapshotData(snapshot)
        return [
            WatchCompanionSchema.schemaKey: WatchCompanionSchema.version,
            WatchCompanionSchema.typeKey: WatchMessageType.snapshot.rawValue,
            WatchCompanionSchema.payloadKey: payloadData
        ]
    }

    public static func encodeAckEnvelope(
        _ ack: WatchCommandAck,
        snapshot: WatchSessionSnapshot? = nil
    ) throws -> [String: Any] {
        var envelope: [String: Any] = [
            WatchCompanionSchema.schemaKey: WatchCompanionSchema.version,
            WatchCompanionSchema.typeKey: WatchMessageType.ack.rawValue,
            WatchCompanionSchema.payloadKey: try encodeAckData(ack)
        ]
        if let snapshot {
            envelope[WatchCompanionSchema.snapshotKey] = try encodeSnapshotData(snapshot)
        }
        return envelope
    }

    public static func encodeAckBatchEnvelope(_ acks: [WatchCommandAck]) throws -> [String: Any] {
        [
            WatchCompanionSchema.schemaKey: WatchCompanionSchema.version,
            WatchCompanionSchema.typeKey: WatchMessageType.ackBatch.rawValue,
            WatchCompanionSchema.payloadKey: try encodeAckBatchData(acks)
        ]
    }

    public static func extractEnvelope(
        from dictionary: [String: Any],
        expectedType: WatchMessageType? = nil
    ) -> Result<WatchDecodedEnvelope, WatchRejectCode> {
        guard let schemaNumber = dictionary[WatchCompanionSchema.schemaKey] as? Int else {
            return .failure(.malformed)
        }
        guard schemaNumber == WatchCompanionSchema.version else {
            return .failure(.unsupportedSchema)
        }
        guard let rawType = dictionary[WatchCompanionSchema.typeKey] as? String,
              let messageType = WatchMessageType(rawValue: rawType) else {
            return .failure(.malformed)
        }
        if let expectedType, messageType != expectedType {
            return .failure(.malformed)
        }
        guard let payloadData = dictionary[WatchCompanionSchema.payloadKey] as? Data else {
            return .failure(.malformed)
        }
        let maxBytes = (messageType == .command || messageType == .ack)
            ? WatchCompanionSchema.maxCommandBytes
            : WatchCompanionSchema.maxSnapshotBytes
        guard payloadData.count <= maxBytes else {
            return .failure(.payloadTooLarge)
        }
        let snapshotData = dictionary[WatchCompanionSchema.snapshotKey] as? Data
        if let snapshotData, snapshotData.count > WatchCompanionSchema.maxSnapshotBytes {
            return .failure(.payloadTooLarge)
        }
        return .success(WatchDecodedEnvelope(type: messageType, payloadData: payloadData, snapshotData: snapshotData))
    }

    public static func decodeCommandEnvelope(_ dictionary: [String: Any]) -> Result<WatchCommand, WatchRejectCode> {
        switch extractEnvelope(from: dictionary, expectedType: .command) {
        case .failure(let code):
            return .failure(code)
        case .success(let envelope):
            return decodeCommandData(envelope.payloadData)
        }
    }

    public static func decodeSnapshotEnvelope(_ dictionary: [String: Any]) -> Result<WatchSessionSnapshot, WatchRejectCode> {
        switch extractEnvelope(from: dictionary, expectedType: .snapshot) {
        case .failure(let code):
            return .failure(code)
        case .success(let envelope):
            return decodeSnapshotData(envelope.payloadData)
        }
    }

    public static func decodeAckEnvelope(
        _ dictionary: [String: Any]
    ) -> Result<(ack: WatchCommandAck, snapshot: WatchSessionSnapshot?), WatchRejectCode> {
        switch extractEnvelope(from: dictionary, expectedType: .ack) {
        case .failure(let code):
            return .failure(code)
        case .success(let envelope):
            switch decodeAckData(envelope.payloadData) {
            case .failure(let code):
                return .failure(code)
            case .success(let ack):
                if let snapshotData = envelope.snapshotData {
                    if case .success(let snapshot) = decodeSnapshotData(snapshotData) {
                        return .success((ack: ack, snapshot: snapshot))
                    }
                }
                return .success((ack: ack, snapshot: nil))
            }
        }
    }

    public static func decodeAckBatchEnvelope(_ dictionary: [String: Any]) -> Result<[WatchCommandAck], WatchRejectCode> {
        switch extractEnvelope(from: dictionary, expectedType: .ackBatch) {
        case .failure(let code):
            return .failure(code)
        case .success(let envelope):
            return decodeAckBatchData(envelope.payloadData)
        }
    }
}

public enum WatchWireCodecError: Error, Equatable, Sendable {
    case payloadTooLarge(bytes: Int, limit: Int)
}
