import Foundation

public enum TranscriptCleanupMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case light
    case appleIntelligence

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off (Raw)"
        case .light: return "Light (Instant)"
        case .appleIntelligence: return "Apple Intelligence"
        }
    }

    public var summary: String {
        switch self {
        case .off:
            return "Type exactly what the speech model outputs."
        case .light:
            return "0 ms rule-based cleanup: removes \"um\"/\"uh\" fillers and repeated word stutters."
        case .appleIntelligence:
            return "On-device macOS 26 FoundationModels rewrite: removes fillers, false starts, and cleans punctuation."
        }
    }
}

public struct WordReplacement: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var from: String
    public var to: String

    public init(id: UUID = UUID(), from: String, to: String) {
        self.id = id
        self.from = from
        self.to = to
    }

    public static let defaults: [WordReplacement] = [
        WordReplacement(from: "lip sync", to: "LipSync")
    ]
}

/// A decoder-level acoustic vocabulary term scored against audio log-probabilities
/// using NVIDIA's CTC word spotter during transcription.
public struct VocabularyEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var term: String
    /// Optional phonetic / commonly-misheard aliases (e.g. "in gist", "ingest" for "Inngest").
    public var aliases: [String]

    public init(id: UUID = UUID(), term: String, aliases: [String] = []) {
        self.id = id
        self.term = term
        self.aliases = aliases
    }

    public static let defaults: [VocabularyEntry] = [
        VocabularyEntry(term: "LipSync", aliases: ["lip sync"])
    ]

    /// Parses a comma-separated aliases string into trimmed, deduplicated aliases.
    public static func parseAliases(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// Parses CLI `--vocab "Term:alias1,alias2;OtherTerm"` specs for self-testing.
    public static func parseCLIList(_ raw: String) -> [VocabularyEntry] {
        raw
            .split(separator: ";")
            .compactMap { segment -> VocabularyEntry? in
                let parts = segment.split(separator: ":", maxSplits: 1)
                guard let first = parts.first else { return nil }
                let term = first.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !term.isEmpty else { return nil }
                let aliases = parts.count > 1 ? parseAliases(String(parts[1])) : []
                return VocabularyEntry(term: term, aliases: aliases)
            }
    }
}

public struct TranscriptRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let rawText: String
    public let modelID: String
    public let modelName: String
    public let audioDuration: TimeInterval
    public let processingTime: TimeInterval
    public let cleanupTime: TimeInterval
    public let denoised: Bool
    public let streamed: Bool
    public let boostedTerms: [String]
    public let cleanupMode: TranscriptCleanupMode
    public let createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, text, rawText, modelID, modelName
        case audioDuration, processingTime, cleanupTime
        case denoised, streamed, boostedTerms, cleanupMode, createdAt
    }

    public init(
        id: UUID = UUID(),
        text: String,
        rawText: String,
        modelID: String,
        modelName: String,
        audioDuration: TimeInterval,
        processingTime: TimeInterval,
        cleanupTime: TimeInterval = 0,
        denoised: Bool = false,
        streamed: Bool = false,
        boostedTerms: [String] = [],
        cleanupMode: TranscriptCleanupMode = .off,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.text = text
        self.rawText = rawText
        self.modelID = modelID
        self.modelName = modelName
        self.audioDuration = audioDuration
        self.processingTime = processingTime
        self.cleanupTime = cleanupTime
        self.denoised = denoised
        self.streamed = streamed
        self.boostedTerms = boostedTerms
        self.cleanupMode = cleanupMode
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        rawText = try c.decode(String.self, forKey: .rawText)
        modelID = try c.decode(String.self, forKey: .modelID)
        modelName = try c.decode(String.self, forKey: .modelName)
        audioDuration = try c.decode(TimeInterval.self, forKey: .audioDuration)
        processingTime = try c.decode(TimeInterval.self, forKey: .processingTime)
        cleanupTime = try c.decodeIfPresent(TimeInterval.self, forKey: .cleanupTime) ?? 0
        denoised = try c.decodeIfPresent(Bool.self, forKey: .denoised) ?? false
        streamed = try c.decodeIfPresent(Bool.self, forKey: .streamed) ?? false
        boostedTerms = try c.decodeIfPresent([String].self, forKey: .boostedTerms) ?? []
        cleanupMode = try c.decodeIfPresent(TranscriptCleanupMode.self, forKey: .cleanupMode) ?? .off
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }

    public var wasModifiedByCleanup: Bool {
        rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            != text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var latencyLabel: String {
        let totalMs = Int(((processingTime + cleanupTime) * 1000).rounded())
        return "\(totalMs) ms"
    }

    public var inferenceLatencyLabel: String {
        let ms = Int((processingTime * 1000).rounded())
        return "\(ms) ms"
    }
}
