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
    public let cleanupMode: TranscriptCleanupMode
    public let createdAt: Date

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
        self.cleanupMode = cleanupMode
        self.createdAt = createdAt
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
