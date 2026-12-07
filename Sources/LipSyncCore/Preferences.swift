import Foundation

public enum TriggerMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case toggle
    case hold

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .toggle: return "Toggle (press to start / stop)"
        case .hold: return "Push-to-Talk (hold ⌘⇧S)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .toggle: return "Toggle"
        case .hold: return "Hold"
        }
    }
}

public enum OutputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case typeKeystrokes
    case pastePreservingClipboard

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .typeKeystrokes: return "Type keystrokes (keeps clipboard untouched)"
        case .pastePreservingClipboard: return "Paste via ⌘V (instant, restores clipboard)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .typeKeystrokes: return "Type"
        case .pastePreservingClipboard: return "Paste"
        }
    }
}

public struct LipSyncPreferences: Equatable, Sendable {
    public var selectedModel: ModelOption
    public var triggerMode: TriggerMode
    public var outputMode: OutputMode
    public var soundFeedbackEnabled: Bool
    public var appendTrailingSpace: Bool

    // Audio cleanup
    public var trimSilenceEnabled: Bool
    public var normalizeAudioEnabled: Bool
    public var neuralDenoiseEnabled: Bool
    /// `nil` means follow the macOS System Default input device.
    public var preferredInputDeviceUID: String?

    // Decoder-level acoustic vocabulary boosting (CTC 110M)
    public var vocabularyBoostingEnabled: Bool
    public var vocabularyTerms: [VocabularyEntry]

    // Transcript cleanup
    public var cleanupMode: TranscriptCleanupMode
    public var customCleanupInstructions: String
    public var replacements: [WordReplacement]

    public init(
        selectedModel: ModelOption = .defaultModel,
        triggerMode: TriggerMode = .toggle,
        outputMode: OutputMode = .typeKeystrokes,
        soundFeedbackEnabled: Bool = true,
        appendTrailingSpace: Bool = false,
        trimSilenceEnabled: Bool = true,
        normalizeAudioEnabled: Bool = true,
        neuralDenoiseEnabled: Bool = false,
        preferredInputDeviceUID: String? = nil,
        vocabularyBoostingEnabled: Bool = true,
        vocabularyTerms: [VocabularyEntry] = VocabularyEntry.defaults,
        cleanupMode: TranscriptCleanupMode = .light,
        customCleanupInstructions: String = "",
        replacements: [WordReplacement] = WordReplacement.defaults
    ) {
        self.selectedModel = selectedModel
        self.triggerMode = triggerMode
        self.outputMode = outputMode
        self.soundFeedbackEnabled = soundFeedbackEnabled
        self.appendTrailingSpace = appendTrailingSpace
        self.trimSilenceEnabled = trimSilenceEnabled
        self.normalizeAudioEnabled = normalizeAudioEnabled
        self.neuralDenoiseEnabled = neuralDenoiseEnabled
        self.preferredInputDeviceUID = preferredInputDeviceUID
        self.vocabularyBoostingEnabled = vocabularyBoostingEnabled
        self.vocabularyTerms = vocabularyTerms
        self.cleanupMode = cleanupMode
        self.customCleanupInstructions = customCleanupInstructions
        self.replacements = replacements
    }
}

public final class PreferencesStore: @unchecked Sendable {
    private enum Key {
        static let selectedModel = "lipsync.selectedModel"
        static let triggerMode = "lipsync.triggerMode"
        static let outputMode = "lipsync.outputMode"
        static let soundFeedbackEnabled = "lipsync.soundFeedbackEnabled"
        static let appendTrailingSpace = "lipsync.appendTrailingSpace"
        static let trimSilenceEnabled = "lipsync.trimSilenceEnabled"
        static let normalizeAudioEnabled = "lipsync.normalizeAudioEnabled"
        static let neuralDenoiseEnabled = "lipsync.neuralDenoiseEnabled"
        static let preferredInputDeviceUID = "lipsync.preferredInputDeviceUID"
        static let vocabularyBoostingEnabled = "lipsync.vocabularyBoostingEnabled"
        static let vocabularyTerms = "lipsync.vocabularyTerms"
        static let cleanupMode = "lipsync.cleanupMode"
        static let customCleanupInstructions = "lipsync.customCleanupInstructions"
        static let replacements = "lipsync.replacements"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> LipSyncPreferences {
        let model = defaults.string(forKey: Key.selectedModel)
            .flatMap(ModelOption.init(rawValue:)) ?? .defaultModel
        let trigger = defaults.string(forKey: Key.triggerMode)
            .flatMap(TriggerMode.init(rawValue:)) ?? .toggle
        let output = defaults.string(forKey: Key.outputMode)
            .flatMap(OutputMode.init(rawValue:)) ?? .typeKeystrokes
        let sound = defaults.object(forKey: Key.soundFeedbackEnabled) as? Bool ?? true
        let trailingSpace = defaults.object(forKey: Key.appendTrailingSpace) as? Bool ?? false

        let trimSilence = defaults.object(forKey: Key.trimSilenceEnabled) as? Bool ?? true
        let normalizeAudio = defaults.object(forKey: Key.normalizeAudioEnabled) as? Bool ?? true
        let neuralDenoise = defaults.object(forKey: Key.neuralDenoiseEnabled) as? Bool ?? false
        let inputUID = defaults.string(forKey: Key.preferredInputDeviceUID)

        let vocabEnabled = defaults.object(forKey: Key.vocabularyBoostingEnabled) as? Bool ?? true
        let vocabTerms: [VocabularyEntry]
        if let data = defaults.data(forKey: Key.vocabularyTerms),
           let decoded = try? JSONDecoder().decode([VocabularyEntry].self, from: data)
        {
            vocabTerms = decoded
        } else {
            vocabTerms = VocabularyEntry.defaults
        }

        let cleanupMode = defaults.string(forKey: Key.cleanupMode)
            .flatMap(TranscriptCleanupMode.init(rawValue:)) ?? .light
        let customInstructions = defaults.string(forKey: Key.customCleanupInstructions) ?? ""

        let replacements: [WordReplacement]
        if let data = defaults.data(forKey: Key.replacements),
           let decoded = try? JSONDecoder().decode([WordReplacement].self, from: data)
        {
            replacements = decoded
        } else {
            replacements = WordReplacement.defaults
        }

        return LipSyncPreferences(
            selectedModel: model,
            triggerMode: trigger,
            outputMode: output,
            soundFeedbackEnabled: sound,
            appendTrailingSpace: trailingSpace,
            trimSilenceEnabled: trimSilence,
            normalizeAudioEnabled: normalizeAudio,
            neuralDenoiseEnabled: neuralDenoise,
            preferredInputDeviceUID: inputUID,
            vocabularyBoostingEnabled: vocabEnabled,
            vocabularyTerms: vocabTerms,
            cleanupMode: cleanupMode,
            customCleanupInstructions: customInstructions,
            replacements: replacements
        )
    }

    public func save(_ prefs: LipSyncPreferences) {
        defaults.set(prefs.selectedModel.rawValue, forKey: Key.selectedModel)
        defaults.set(prefs.triggerMode.rawValue, forKey: Key.triggerMode)
        defaults.set(prefs.outputMode.rawValue, forKey: Key.outputMode)
        defaults.set(prefs.soundFeedbackEnabled, forKey: Key.soundFeedbackEnabled)
        defaults.set(prefs.appendTrailingSpace, forKey: Key.appendTrailingSpace)
        defaults.set(prefs.trimSilenceEnabled, forKey: Key.trimSilenceEnabled)
        defaults.set(prefs.normalizeAudioEnabled, forKey: Key.normalizeAudioEnabled)
        defaults.set(prefs.neuralDenoiseEnabled, forKey: Key.neuralDenoiseEnabled)

        if let uid = prefs.preferredInputDeviceUID, !uid.isEmpty {
            defaults.set(uid, forKey: Key.preferredInputDeviceUID)
        } else {
            defaults.removeObject(forKey: Key.preferredInputDeviceUID)
        }

        defaults.set(prefs.vocabularyBoostingEnabled, forKey: Key.vocabularyBoostingEnabled)
        if let data = try? JSONEncoder().encode(prefs.vocabularyTerms) {
            defaults.set(data, forKey: Key.vocabularyTerms)
        }

        defaults.set(prefs.cleanupMode.rawValue, forKey: Key.cleanupMode)
        defaults.set(prefs.customCleanupInstructions, forKey: Key.customCleanupInstructions)

        if let data = try? JSONEncoder().encode(prefs.replacements) {
            defaults.set(data, forKey: Key.replacements)
        }
    }
}
