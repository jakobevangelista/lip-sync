import Foundation

/// Persists dictation history as pretty-printed JSON in Application Support.
public final class HistoryStore: @unchecked Sendable {
    public let fileURL: URL
    public let maxEntries: Int

    public init(fileURL: URL? = nil, maxEntries: Int = 500) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.fileURL = appSupport
                .appendingPathComponent("LipSync", isDirectory: true)
                .appendingPathComponent("history.json")
        }
        self.maxEntries = maxEntries
    }

    public func load() -> [TranscriptRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([TranscriptRecord].self, from: data)
        } catch {
            return []
        }
    }

    public func save(_ records: [TranscriptRecord]) {
        let trimmed = Array(records.prefix(maxEntries))
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(trimmed)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal persistence failure; keep in-memory history intact.
        }
    }
}
