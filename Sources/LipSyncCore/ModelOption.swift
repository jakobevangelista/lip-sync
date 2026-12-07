import Foundation

/// Curated local Core ML speech-to-text models supported by LipSync via FluidAudio.
/// All models run natively on the Apple Neural Engine (ANE).
public enum ModelOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case parakeetUnified = "parakeet-unified"
    case parakeetUltra = "parakeet-ultra"
    case bark3Clean = "bark3-clean"
    case phonon25 = "phonon-2.5"
    case parakeetV3 = "parakeet-v3"

    public var id: String { rawValue }

    /// True for cache/window-streaming models that transcribe continuously while speaking.
    public var isStreaming: Bool {
        switch self {
        case .parakeetUnified: return true
        case .parakeetUltra, .bark3Clean, .phonon25, .parakeetV3: return false
        }
    }

    public var displayName: String {
        switch self {
        case .parakeetUnified: return "Parakeet Unified"
        case .parakeetUltra: return "Parakeet Ultra"
        case .bark3Clean: return "Bark 3.0 Clean"
        case .phonon25: return "Phonon-2.5"
        case .parakeetV3: return "Parakeet TDT v3"
        }
    }

    public var shortTag: String {
        switch self {
        case .parakeetUnified: return "Live streaming · English"
        case .parakeetUltra: return "Best batch · 25 langs"
        case .bark3Clean: return "English · strips fillers"
        case .phonon25: return "Compact · 25 langs"
        case .parakeetV3: return "NVIDIA v3 · 25 langs"
        }
    }

    public var sizeEstimate: String {
        switch self {
        case .parakeetUnified: return "~600 MB"
        case .parakeetUltra: return "~630 MB"
        case .bark3Clean: return "~440 MB"
        case .phonon25: return "~360 MB"
        case .parakeetV3: return "~480 MB"
        }
    }

    public var detailSummary: String {
        switch self {
        case .parakeetUnified:
            return "NVIDIA Parakeet Unified 0.6B (int8 ANE). Streams live while you speak with punctuation & capitalization so even multi-minute dictations finish immediately when you stop."
        case .parakeetUltra:
            return "Post-trained NVIDIA Parakeet TDT 0.6B v3 (int8 ANE). Best batch accuracy across English & 25 European languages at ~125x real-time."
        case .bark3Clean:
            return "English dictation post-training of Parakeet v3. Automatically drops \"um\", \"uh\", false starts, and repeated words."
        case .phonon25:
            return "Compressed 5-value ANE Parakeet v3-family checkpoint (~360 MB, ~159x real-time). Note: first compile takes ~1 min."
        case .parakeetV3:
            return "Standard NVIDIA Parakeet TDT 0.6B v3 (6-bit LUT encoder on ANE, 25 European languages)."
        }
    }

    public static let defaultModel: ModelOption = .parakeetUnified
}
