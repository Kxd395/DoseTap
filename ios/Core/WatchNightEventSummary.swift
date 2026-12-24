import Foundation

public struct WatchNightEventSummary: Codable, Equatable, Sendable, Identifiable {
    public enum Source: String, Codable, Equatable, Sendable {
        case watch
        case phone
    }

    public let id: String
    public let eventType: String
    public let occurredAt: Date
    public let source: Source

    public init(id: String, eventType: String, occurredAt: Date, source: Source) {
        self.id = id
        self.eventType = eventType
        self.occurredAt = occurredAt
        self.source = source
    }
}
