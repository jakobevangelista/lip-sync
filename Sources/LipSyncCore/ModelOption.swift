import Foundation

/// Curated local Core ML speech-to-text models supported by LipSync via FluidAudio.
/// All models share the Parakeet TDT v3-family Core ML architecture and run on the
/// Apple Neural Engine (ANE).
public enum ModelOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case parakeetUltra = "parakeet-ultra"
    case bark3Clean = "bark3-clean"
    case phonon25 = "phonon-2.5"
    case parakeetV3 = "parakeet-v3"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .parakeetUltra: return "Parakeet Ultra"
        case .bark3Clean: return "Bark 3.0 Clean"
        case .phonon25: return "Phonon-2.5"
        case .parakeetV3: return "Parakeet TDT v3"
        }
    }

    public var shortTag: String {
        switch self {
        case .parakeetUltra: return "Best overall · 25 langs"
        case .bark3Clean: return "English · strips fillers"
        case .phonon25: return "Compact · 25 langs"
        case .parakeetV3: return "NVIDIA v3 · 25 langs"
        }
    }

    public var sizeEstimate: String {
        switch self {
        case .parakeetUltra: return "~630 MB"
        case .bark3Clean: return "~440 MB"
        case .phonon25: return "~360 MB"
        case .parakeetV3: return "~480 MB"
        }
    }

    public var detailSummary: String {
        switch self {
        case .parakeetUltra:
            return "Post-trained NVIDIA Parakeet TDT 0.6B v3 (int8 ANE). Best accuracy across English & 25 European languages at ~125x real-time."
        case .bark3Clean:
            return "English dictation post-training of Parakeet v3. Automatically drops \"um\", \"uh\", false starts, and repeated words."
        case .phonon25:
            return "Compressed 5-value ANE Parakeet v3-family checkpoint (~360 MB, ~159x real-time). Note: first compile takes ~1 min."
        case .parakeetV3:
            return "Standard NVIDIA Parakeet TDT 0.6B v3 (6-bit LUT encoder on ANE, 25 European languages)."
        }
    }

    public static let defaultModel: ModelOption = .parakeetUltra
}
