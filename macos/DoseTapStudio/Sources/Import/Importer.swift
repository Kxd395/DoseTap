import Foundation
import DoseCore
import CryptoKit

/// Handles importing CSV and JSON data from DoseTap iOS exports
final class Importer {
    
    enum ImportError: LocalizedError {
        case fileNotFound(String)
        case invalidFormat(String)
        case decodingError(String)
        
        var errorDescription: String? {
            switch self {
            case .fileNotFound(let file):
                return "File not found: \(file)"
            case .invalidFormat(let reason):
                return "Invalid format: \(reason)"
            case .decodingError(let reason):
                return "Decoding error: \(reason)"
            }
        }
    }
    
    // MARK: - Event Import
    
    /// Load events from events.csv in the specified folder
    func loadEvents(from folder: URL) async throws -> [DoseEvent] {
        let eventsURL = folder.appendingPathComponent("events.csv")
        
        guard FileManager.default.fileExists(atPath: eventsURL.path) else {
            print("⚠️ events.csv not found in \(folder.path)")
            return []
        }
        
        let content = try String(contentsOf: eventsURL)
        return try parseEventsCSV(content)
    }
    
    func parseEventsCSV(_ content: String) throws -> [DoseEvent] {
        let lines = try ReportCSV.rows(content)
        guard lines.count > 1 else { return [] }
        let header = lines[0]
        
        // Skip header line
        let dataLines = lines.dropFirst().filter { $0.contains { !$0.isEmpty } }
        var events: [DoseEvent] = []
        
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wholeSecondsFormatter = ISO8601DateFormatter()
        
        for (index, columns) in dataLines.enumerated() {
            guard columns.count >= 4 else {
                print("⚠️ Skipping line \(index + 2): insufficient columns")
                continue
            }

            guard let eventType = EventType(csvValue: columns[0]) else {
                print("⚠️ Skipping line \(index + 2): unknown event type '\(columns[0])'")
                continue
            }

            func optionalField(_ name: String) -> String? {
                guard let position = header.firstIndex(of: name), position < columns.count,
                      !columns[position].isEmpty else { return nil }
                return columns[position]
            }
            let isDose = eventType == .dose1_taken || eventType == .dose2_taken
            let precision = isDose ? MedicationOccurrencePrecision.reportedDose(
                metadata: columns[2], column: optionalField("time_precision")) : nil
            let occurrence = formatter.date(from: columns[1]) ?? wholeSecondsFormatter.date(from: columns[1])
            guard occurrence != nil || precision == .unknown else {
                print("⚠️ Skipping line \(index + 2): invalid timestamp '\(columns[1])'")
                continue
            }
            // Old CSVs may carry a sort anchor only in the occurrence field.
            let stored = optionalField("timestamp_stored_utc") ?? (precision == .unknown && !columns[1].isEmpty ? columns[1] : nil)
            let event = DoseEvent(
                sourceRecordId: optionalField("id"),
                sourceTable: optionalField("source_table"),
                sessionId: optionalField("session_id"),
                sessionDate: optionalField("session_date"),
                timestampStoredUTC: stored,
                createdAtStoredUTC: optionalField("created_at_stored_utc"),
                colorHex: optionalField("color_hex"),
                eventType: eventType,
                occurredAtUTC: precision == .unknown ? nil : occurrence,
                timePrecision: precision?.rawValue,
                details: columns[2].isEmpty ? nil : columns[2],
                deviceTime: columns.count > 3 ? columns[3] : nil
            )

            events.append(event)
        }
        
        print("📊 Parsed \(events.count) events from CSV")
        return events
    }
    
    // MARK: - Session Import
    
    /// Load sessions from sessions.csv in the specified folder
    func loadSessions(from folder: URL) async throws -> [DoseSession] {
        let sessionsURL = folder.appendingPathComponent("sessions.csv")
        
        guard FileManager.default.fileExists(atPath: sessionsURL.path) else {
            print("⚠️ sessions.csv not found in \(folder.path)")
            return []
        }
        
        let content = try String(contentsOf: sessionsURL)
        return try parseSessionsCSV(content)
    }
    
    func parseSessionsCSV(_ content: String) throws -> [DoseSession] {
        let lines = try ReportCSV.rows(content)
        guard lines.count > 1 else { return [] }
        
        // Skip header line
        let dataLines = lines.dropFirst().filter { $0.contains { !$0.isEmpty } }
        var sessions: [DoseSession] = []
        
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        
        for (index, columns) in dataLines.enumerated() {
            guard columns.count >= 5 else {
                print("⚠️ Skipping session line \(index + 2): insufficient columns")
                continue
            }

            guard let startedAt = formatter.date(from: columns[0]) else {
                print("⚠️ Skipping session line \(index + 2): invalid start time '\(columns[0])'")
                continue
            }

            let endedAt = columns[1].isEmpty ? nil : formatter.date(from: columns[1])

            let session = DoseSession(
                startedUTC: startedAt,
                endedUTC: endedAt,
                sourceSessionDate: lines[0].firstIndex(of: "session_date").flatMap { $0 < columns.count ? StudioSessionDateIdentity.validatedSessionDate(columns[$0]) : nil },
                sourceSessionID: lines[0].firstIndex(of: "session_id").flatMap { $0 < columns.count && !columns[$0].isEmpty ? columns[$0] : nil },
                windowTargetMin: Int(columns[2]),
                windowActualMin: columns[3].isEmpty ? nil : Int(columns[3]),
                adherenceFlag: columns[4].isEmpty ? nil : columns[4],
                whoopRecovery: columns.count > 5 && !columns[5].isEmpty ? Int(columns[5]) : nil,
                avgHR: columns.count > 6 && !columns[6].isEmpty ? Double(columns[6]) : nil,
                sleepEfficiency: columns.count > 7 && !columns[7].isEmpty ? Double(columns[7]) : nil,
                notes: columns.count > 8 && !columns[8].isEmpty ? columns[8] : nil
            )

            sessions.append(session)
        }
        
        print("📊 Parsed \(sessions.count) sessions from CSV")
        return sessions
    }
    
    // MARK: - Inventory Import
    
    /// Load inventory from inventory.csv in the specified folder
    func loadInventory(from folder: URL) async throws -> [InventorySnapshot] {
        let inventoryURL = folder.appendingPathComponent("inventory.csv")
        
        guard FileManager.default.fileExists(atPath: inventoryURL.path) else {
            print("⚠️ inventory.csv not found in \(folder.path)")
            return []
        }
        
        let content = try String(contentsOf: inventoryURL)
        return try parseInventoryCSV(content)
    }
    
    func parseInventoryCSV(_ content: String) throws -> [InventorySnapshot] {
        let lines = try ReportCSV.rows(content)
        guard lines.count > 1 else { return [] }
        let header = lines[0]
        
        // Skip header line
        let dataLines = lines.dropFirst().filter { $0.contains { !$0.isEmpty } }
        var snapshots: [InventorySnapshot] = []
        
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wholeSecondsFormatter = ISO8601DateFormatter()
        func timestamp(_ raw: String) -> Date? {
            formatter.date(from: raw) ?? wholeSecondsFormatter.date(from: raw)
        }
        
        for (index, columns) in dataLines.enumerated() {
            guard columns.count >= 4 else {
                print("⚠️ Skipping inventory line \(index + 2): insufficient columns")
                continue
            }

            guard let asOf = timestamp(columns[0]) else {
                print("⚠️ Skipping inventory line \(index + 2): invalid timestamp '\(columns[0])'")
                continue
            }

            func optionalField(_ name: String) -> String? {
                guard let position = header.firstIndex(of: name), position < columns.count,
                      !columns[position].isEmpty else { return nil }
                return columns[position]
            }
            let snapshot = InventorySnapshot(
                sourceRecordId: optionalField("id"),
                medicationName: optionalField("medication_name"),
                createdAtStoredUTC: optionalField("created_at_stored_utc"),
                source: optionalField("source"),
                asOfUTC: asOf,
                bottlesRemaining: Int(columns[1]) ?? 0,
                dosesRemaining: Int(columns[2]) ?? 0,
                estimatedDaysLeft: columns[3].isEmpty ? nil : Int(columns[3]),
                nextRefillDate: columns.count > 4 && !columns[4].isEmpty ? timestamp(columns[4]) : nil,
                notes: columns.count > 5 && !columns[5].isEmpty ? columns[5] : nil
            )

            snapshots.append(snapshot)
        }
        
        print("📊 Parsed \(snapshots.count) inventory snapshots from CSV")
        return snapshots
    }

    /// Load optional insights bundle from the specified folder.
    func loadInsightsBundle(from folder: URL) async throws -> InsightBundle? {
        guard let data = try loadInsightsBundleData(from: folder) else {
            return nil
        }

        let bundleURL = folder.appendingPathComponent("insights_bundle.json")
        var bundle = try parseInsightsBundle(data)
        bundle.importMetadata = InsightBundleImportMetadata(
            fileName: bundleURL.lastPathComponent,
            byteCount: data.count,
            sha256Hex: sha256Hex(for: data),
            importedAtUTC: Date()
        )
        return bundle
    }

    func loadInsightsBundleData(from folder: URL) throws -> Data? {
        let bundleURL = folder.appendingPathComponent("insights_bundle.json")

        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            return nil
        }

        return try Data(contentsOf: bundleURL)
    }

    func parseInsightsBundle(_ data: Data) throws -> InsightBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            return try decoder.decode(InsightBundle.self, from: data)
        } catch {
            throw ImportError.decodingError(error.localizedDescription)
        }
    }

    private func sha256Hex(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    
    // MARK: - CSV Parsing Utilities
    
    /// Parse a CSV line handling quoted fields and commas
    func parseCSVLine(_ line: String) -> [String] {
        var columns: [String] = []
        var current = ""
        var inQuotes = false
        var i = line.startIndex
        
        while i < line.endIndex {
            let char = line[i]
            
            if char == "\"" {
                if inQuotes && i < line.index(before: line.endIndex) && line[line.index(after: i)] == "\"" {
                    // Escaped quote
                    current.append("\"")
                    i = line.index(after: i)
                } else {
                    // Toggle quote state
                    inQuotes.toggle()
                }
            } else if char == "," && !inQuotes {
                // End of field
                columns.append(current)
                current = ""
            } else {
                current.append(char)
            }
            
            i = line.index(after: i)
        }
        
        // Add final column
        columns.append(current)
        
        return columns
    }
}
