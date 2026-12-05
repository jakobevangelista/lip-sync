import Foundation
import LipSyncCore

#if canImport(FoundationModels)
import FoundationModels
#endif

public enum AppleIntelligenceStatus: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .available:
            return "Apple Intelligence ready (on-device)"
        case .unavailable(let reason):
            return reason
        }
    }
}

public struct RefinedTranscript: Sendable {
    public let text: String
    public let usedMode: TranscriptCleanupMode
    public let cleanupTime: TimeInterval
}

/// Applies deterministic text cleanup, optional on-device macOS 26 Apple Intelligence rewriting,
/// and custom word replacements to raw speech-to-text transcripts.
public enum TranscriptRefiner {
    public static func appleIntelligenceStatus() -> AppleIntelligenceStatus {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable(reason: "Enable Apple Intelligence in System Settings to use local LLM cleanup (falls back to Light).")
            case .unavailable(.deviceNotEligible):
                return .unavailable(reason: "This Mac is not eligible for Apple Intelligence (falls back to Light).")
            case .unavailable(.modelNotReady):
                return .unavailable(reason: "Apple Intelligence model is still downloading (falls back to Light).")
            case .unavailable:
                return .unavailable(reason: "Apple Intelligence is currently unavailable (falls back to Light).")
            }
        }
        #endif
        return .unavailable(reason: "Requires macOS 26+ with Apple Intelligence.")
    }

    public static func refine(
        rawText: String,
        mode: TranscriptCleanupMode,
        customInstructions: String,
        replacements: [WordReplacement],
        appendTrailingSpace: Bool
    ) async -> RefinedTranscript {
        let start = Date()

        switch mode {
        case .off:
            let cleaned = TextCleanup.clean(
                rawText,
                mode: .off,
                replacements: replacements,
                appendTrailingSpace: appendTrailingSpace
            )
            return RefinedTranscript(
                text: cleaned,
                usedMode: .off,
                cleanupTime: Date().timeIntervalSince(start)
            )

        case .light:
            let cleaned = TextCleanup.clean(
                rawText,
                mode: .light,
                replacements: replacements,
                appendTrailingSpace: appendTrailingSpace
            )
            return RefinedTranscript(
                text: cleaned,
                usedMode: .light,
                cleanupTime: Date().timeIntervalSince(start)
            )

        case .appleIntelligence:
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *),
               case .available = SystemLanguageModel.default.availability
            {
                if let rewritten = await rewriteWithAppleIntelligence(
                    rawText: rawText,
                    customInstructions: customInstructions
                ) {
                    let finalized = TextCleanup.finalize(
                        rewritten,
                        replacements: replacements,
                        appendTrailingSpace: appendTrailingSpace
                    )
                    if !finalized.isEmpty {
                        return RefinedTranscript(
                            text: finalized,
                            usedMode: .appleIntelligence,
                            cleanupTime: Date().timeIntervalSince(start)
                        )
                    }
                }
            }
            #endif

            // Graceful fallback to Light cleanup if Apple Intelligence is disabled or fails.
            let fallback = TextCleanup.clean(
                rawText,
                mode: .light,
                replacements: replacements,
                appendTrailingSpace: appendTrailingSpace
            )
            return RefinedTranscript(
                text: fallback,
                usedMode: .light,
                cleanupTime: Date().timeIntervalSince(start)
            )
        }
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private static func rewriteWithAppleIntelligence(
        rawText: String,
        customInstructions: String
    ) async -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var instructions = """
        You clean up raw voice dictation transcripts so they are ready to type directly at a user's cursor.
        Rules:
        - Remove spoken filler words (um, uh, like, you know) and false starts or self-corrections.
        - Fix punctuation, capitalization, and obvious transcription glitches.
        - Preserve the speaker's exact meaning, voice, casual tone, and technical terms.
        - Never add commentary, quotes, markdown fences, or preamble. Output ONLY the cleaned transcript text.
        """

        let extra = customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            instructions += "\nAdditional user preference: \(extra)"
        }

        do {
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(to: "Clean this transcript:\n\(trimmed)")
            let output = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return output.isEmpty ? nil : output
        } catch {
            return nil
        }
    }
    #endif
}
