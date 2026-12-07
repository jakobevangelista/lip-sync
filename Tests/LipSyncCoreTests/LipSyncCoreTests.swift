import Foundation
import Testing
@testable import LipSyncCore

@Suite("LipSyncCore")
struct LipSyncCoreTests {
    @Test("Downmixing mono returns unchanged samples")
    func downmixMono() {
        let input: [Float] = [0.25, -0.5, 0.75]
        #expect(AudioUtils.downmixToMono(channels: [input]) == input)
    }

    @Test("Downmixing stereo averages both channels")
    func downmixStereo() {
        let left: [Float] = [1.0, 0.0, -0.5]
        let right: [Float] = [0.0, 1.0, -0.5]
        let mono = AudioUtils.downmixToMono(channels: [left, right])
        #expect(mono == [0.5, 0.5, -0.5])
    }

    @Test("Short clips are padded to minimum model length")
    func padShortClips() {
        let short: [Float] = Array(repeating: 0.2, count: 1_000)
        let padded = AudioUtils.padIfNeeded(samples: short, minimumCount: 8_000)
        #expect(padded.count == 8_000)
        #expect(padded.prefix(1_000).allSatisfy { $0 == 0.2 })
        #expect(padded.dropFirst(1_000).allSatisfy { $0 == 0.0 })
    }

    @Test("Long clips are not padded")
    func doNotPadLongClips() {
        let long: [Float] = Array(repeating: 0.1, count: 16_000)
        let result = AudioUtils.padIfNeeded(samples: long, minimumCount: 8_000)
        #expect(result.count == 16_000)
    }

    @Test("Silence detection distinguishes near-silence from speech")
    func speechEnergyDetection() {
        let silence = [Float](repeating: 0.0001, count: 1_600)
        let speech = [Float](repeating: 0.05, count: 1_600)
        #expect(!AudioUtils.containsAudibleSpeech(samples: silence))
        #expect(AudioUtils.containsAudibleSpeech(samples: speech))
    }

    @Test("Silence trimming removes long dead air while preserving speech padding")
    func trimSilencePreservesSpeech() {
        let leadingSilence = [Float](repeating: 0.0, count: 32_000) // 2.0s
        let speech = [Float](repeating: 0.25, count: 16_000) // 1.0s
        let trailingSilence = [Float](repeating: 0.0, count: 32_000) // 2.0s
        let combined = leadingSilence + speech + trailingSilence

        let trimmed = AudioUtils.trimSilence(samples: combined, sampleRate: 16_000, paddingSeconds: 0.25)
        // Expected ~1.5s (1.0s speech + 0.25s on each side) = ~24,000 samples.
        #expect(trimmed.count >= 22_000 && trimmed.count <= 26_000)
    }

    @Test("Quiet audio normalization boosts soft speech without clipping")
    func normalizeQuietAudio() {
        let quiet: [Float] = [0.05, -0.1, 0.08]
        let boosted = AudioUtils.normalizeQuietAudio(samples: quiet)
        let maxPeak = boosted.map(abs).max() ?? 0
        #expect(maxPeak > 0.5 && maxPeak <= 0.99)

        // Already-loud audio should be untouched.
        let loud: [Float] = [0.5, -0.6, 0.4]
        #expect(AudioUtils.normalizeQuietAudio(samples: loud) == loud)
    }

    @Test("Transcript formatting cleans tokens and handles trailing space")
    func transcriptFormatting() {
        #expect(AudioUtils.formatTranscript("  Hello   world <unk> \n") == "Hello world")
        #expect(AudioUtils.formatTranscript("Hello world", appendTrailingSpace: true) == "Hello world ")
        #expect(AudioUtils.formatTranscript("   <unk>  ", appendTrailingSpace: true) == "")
    }

    @Test("Light cleanup removes fillers, stutters, and applies custom replacements")
    func lightCleanupAndReplacements() {
        let rules = [
            WordReplacement(from: "lip sync", to: "LipSync"),
            WordReplacement(from: "t3 code", to: "T3 Code"),
        ]
        let input = "Um, this is a a test of lip sync in, uh, t3 code."
        let cleaned = TextCleanup.clean(input, mode: .light, replacements: rules)
        #expect(cleaned == "This is a test of LipSync in T3 Code.")
    }

    @Test("Raw mode preserves fillers while still applying custom dictionary replacements")
    func rawModeReplacementsOnly() {
        let rules = [WordReplacement(from: "lip sync", to: "LipSync")]
        let cleaned = TextCleanup.clean("Um, lip sync works.", mode: .off, replacements: rules)
        #expect(cleaned == "Um, LipSync works.")
    }

    @Test("Preferences persist and reload cleanly")
    func preferencesRoundTrip() {
        let suiteName = "lipsync.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PreferencesStore(defaults: defaults)
        let custom = LipSyncPreferences(
            selectedModel: .bark3Clean,
            triggerMode: .hold,
            outputMode: .pastePreservingClipboard,
            soundFeedbackEnabled: false,
            appendTrailingSpace: true,
            trimSilenceEnabled: false,
            normalizeAudioEnabled: false,
            neuralDenoiseEnabled: true,
            preferredInputDeviceUID: "BuiltInMicrophoneDevice",
            vocabularyBoostingEnabled: false,
            vocabularyTerms: [
                VocabularyEntry(term: "Inngest", aliases: ["in gist", "ingest"]),
                VocabularyEntry(term: "T3 Code", aliases: ["t three code"]),
            ],
            cleanupMode: .appleIntelligence,
            customCleanupInstructions: "Be concise.",
            replacements: [WordReplacement(from: "t3 code", to: "T3 Code")]
        )
        store.save(custom)

        #expect(store.load() == custom)
    }

    @Test("Vocabulary alias and CLI spec parsing works cleanly")
    func vocabularyParsing() {
        #expect(
            VocabularyEntry.parseAliases(" in gist, ingest , In Gist , ") == ["in gist", "ingest"]
        )

        let parsed = VocabularyEntry.parseCLIList("Inngest:in gist, ingest; LipSync: lip sync; Futsal")
        #expect(parsed.count == 3)
        #expect(parsed[0].term == "Inngest")
        #expect(parsed[0].aliases == ["in gist", "ingest"])
        #expect(parsed[1].term == "LipSync")
        #expect(parsed[1].aliases == ["lip sync"])
        #expect(parsed[2].term == "Futsal")
        #expect(parsed[2].aliases.isEmpty)
    }

    @Test("Streaming flag identifies live models accurately")
    func streamingModelFlag() {
        #expect(ModelOption.parakeetUnified.isStreaming)
        #expect(!ModelOption.parakeetUltra.isStreaming)
        #expect(!ModelOption.bark3Clean.isStreaming)
        #expect(!ModelOption.phonon25.isStreaming)
        #expect(!ModelOption.parakeetV3.isStreaming)
    }

    @Test("Legacy history JSON decodes cleanly with new streaming and boosted fields defaulted")
    func legacyHistoryBackwardsCompatibility() throws {
        let legacyJSON = """
        [
          {
            "audioDuration": 5.2,
            "cleanupMode": "light",
            "cleanupTime": 0.001,
            "createdAt": "2026-12-05T03:38:41Z",
            "denoised": false,
            "id": "EC249C49-F07B-41A7-9BA2-AA9E159DE4EB",
            "modelID": "parakeet-ultra",
            "modelName": "Parakeet Ultra",
            "processingTime": 0.06,
            "rawText": "Hello world",
            "text": "Hello world"
          }
        ]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([TranscriptRecord].self, from: Data(legacyJSON.utf8))
        #expect(decoded.count == 1)
        #expect(decoded[0].streamed == false)
        #expect(decoded[0].boostedTerms.isEmpty)
        #expect(decoded[0].text == "Hello world")
    }

    @Test("HistoryStore saves, reloads, and enforces max entry cap")
    func historyStoreRoundTrip() {
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lipsync-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = HistoryStore(fileURL: tempURL, maxEntries: 2)
        let r1 = TranscriptRecord(
            text: "First",
            rawText: "Um, first",
            modelID: ModelOption.parakeetUltra.rawValue,
            modelName: "Parakeet Ultra",
            audioDuration: 1.5,
            processingTime: 0.05,
            denoised: true,
            cleanupMode: .light
        )
        let r2 = TranscriptRecord(
            text: "Second",
            rawText: "Second",
            modelID: ModelOption.parakeetUltra.rawValue,
            modelName: "Parakeet Ultra",
            audioDuration: 2.0,
            processingTime: 0.06
        )
        let r3 = TranscriptRecord(
            text: "Third",
            rawText: "Third",
            modelID: ModelOption.bark3Clean.rawValue,
            modelName: "Bark 3.0 Clean",
            audioDuration: 2.5,
            processingTime: 0.07
        )

        store.save([r1, r2, r3])
        let loaded = store.load()
        #expect(loaded.count == 2)
        #expect(loaded[0].text == "First")
        #expect(loaded[0].wasModifiedByCleanup)
        #expect(loaded[1].text == "Second")
        #expect(!loaded[1].wasModifiedByCleanup)
    }
}
