@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import LipSyncCore
import os

public struct ModelLoadProgress: Sendable, Equatable {
    public let fraction: Double
    public let statusText: String
}

public struct TranscriptionOutput: Sendable {
    public let text: String
    public let audioDuration: TimeInterval
    public let processingTime: TimeInterval
    public let confidence: Float
    public let boostedTerms: [String]
    public let streamed: Bool

    public var realTimeFactor: Double {
        guard processingTime > 0 else { return 0 }
        return audioDuration / processingTime
    }
}

public enum CtcVocabularyCache {
    public static var cacheDirectory: URL {
        CtcModels.defaultCacheDirectory(for: .ctc110m)
    }

    public static var isCached: Bool {
        CtcModels.modelsExist(at: cacheDirectory)
    }

    public static var cachedSizeBytes: Int64 {
        directorySize(at: cacheDirectory)
    }
}

private func directorySize(at url: URL) -> Int64 {
    let fm = FileManager.default
    guard fm.fileExists(atPath: url.path),
          let enumerator = fm.enumerator(
              at: url,
              includingPropertiesForKeys: [.fileSizeKey],
              options: [.skipsHiddenFiles]
          )
    else {
        return 0
    }
    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
        if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            total += Int64(size)
        }
    }
    return total
}

public extension ModelOption {
    var asrVersion: AsrModelVersion? {
        switch self {
        case .parakeetUnified: return nil
        case .parakeetUltra: return .ultra
        case .bark3Clean: return .bark3Clean
        case .phonon25: return .phonon25
        case .parakeetV3: return .v3
        }
    }

    var cacheDirectory: URL {
        if let version = asrVersion {
            return AsrModels.defaultCacheDirectory(for: version)
        }
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport
            .appendingPathComponent("FluidAudio", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("parakeet-unified-en-0.6b-coreml", isDirectory: true)
    }

    var isCachedLocally: Bool {
        if let version = asrVersion {
            return AsrModels.modelsExist(at: cacheDirectory, version: version)
        }
        let fm = FileManager.default
        let required = [
            ModelNames.ParakeetUnified.streamingEncoderInt8File,
            ModelNames.ParakeetUnified.decoderFile,
            ModelNames.ParakeetUnified.jointDecisionFile,
            ModelNames.ParakeetUnified.vocab,
        ]
        return required.allSatisfy { file in
            fm.fileExists(atPath: cacheDirectory.appendingPathComponent(file).path)
        }
    }

    var cachedSizeBytes: Int64 {
        directorySize(at: cacheDirectory)
    }

    func removeCachedFiles() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: cacheDirectory.path) {
            try fm.removeItem(at: cacheDirectory)
        }
    }
}

/// Actor owning the active Core ML ASR model (either streaming `StreamingUnifiedAsrManager`
/// or batch `AsrManager`) plus optional CTC 110M decoder-level vocabulary boosting.
public actor TranscriptionEngine {
    private var batchManager: AsrManager?
    private var streamingManager: StreamingUnifiedAsrManager?
    private var loadedModel: ModelOption?

    // CTC 110M acoustic keyword spotter + session for decoder-level vocabulary boosting.
    private var ctcModels: CtcModels?
    private var batchVocabSession: VocabularyBoostingSession?
    private var vocabEnabled: Bool = false
    private var vocabTerms: [VocabularyEntry] = []
    private var streamingVocabConfigured: Bool = false

    public init() {}

    public var currentModel: ModelOption? {
        loadedModel
    }

    public var isReady: Bool {
        loadedModel != nil && (batchManager != nil || streamingManager != nil)
    }

    public var isStreamingActive: Bool {
        loadedModel?.isStreaming == true && streamingManager != nil
    }

    public var isVocabularyReady: Bool {
        ctcModels != nil && vocabEnabled && !vocabTerms.isEmpty
    }

    /// Downloads (if needed) and loads the requested Core ML model onto the Apple Neural Engine.
    public func load(
        model: ModelOption,
        onProgress: @escaping @Sendable (ModelLoadProgress) -> Void
    ) async throws {
        if loadedModel == model, isReady {
            onProgress(ModelLoadProgress(fraction: 1.0, statusText: "\(model.displayName) ready"))
            return
        }

        let alreadyCached = model.isCachedLocally
        onProgress(
            ModelLoadProgress(
                fraction: alreadyCached ? 0.65 : 0.05,
                statusText: alreadyCached
                    ? "Loading \(model.displayName) onto Neural Engine…"
                    : "Downloading \(model.displayName) (\(model.sizeEstimate))…"
            )
        )

        let lastReported = OSAllocatedUnfairLock<(Double, String)>(initialState: (-1, ""))
        let progressBridge: ProgressHandler = { progress in
            let fraction = min(max(progress.fractionCompleted, 0.02), 0.98)
            let label: String
            switch progress.phase {
            case .listing:
                label = "Preparing \(model.displayName)…"
            case .downloading(let done, let total):
                if total > 0 {
                    let pct = Int((fraction * 100).rounded())
                    label = "Downloading \(model.displayName) (\(done)/\(total) files · \(pct)%)"
                } else {
                    label = "Preparing \(model.displayName) for Neural Engine…"
                }
            case .compiling(let name):
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                label = trimmed.isEmpty
                    ? "Compiling \(model.displayName) for Neural Engine…"
                    : "Compiling \(trimmed) for Neural Engine…"
            }

            let shouldEmit = lastReported.withLock { state -> Bool in
                if state.1 != label || abs(fraction - state.0) >= 0.01 {
                    state = (fraction, label)
                    return true
                }
                return false
            }
            if shouldEmit {
                onProgress(ModelLoadProgress(fraction: fraction, statusText: label))
            }
        }

        // Release previously loaded model before allocating the next one.
        if let existingBatch = batchManager {
            await existingBatch.cleanup()
            batchManager = nil
        }
        if let existingStream = streamingManager {
            await existingStream.cleanup()
            streamingManager = nil
            streamingVocabConfigured = false
        }

        if model.isStreaming {
            let manager = StreamingUnifiedAsrManager(
                config: UnifiedConfig(),
                encoderPrecision: .int8
            )
            try await manager.loadModels(progressHandler: progressBridge)
            self.streamingManager = manager
            self.loadedModel = model
            self.streamingVocabConfigured = false

            if vocabEnabled && !vocabTerms.isEmpty {
                try await applyVocabularyToLoadedEngines()
            }
        } else if let version = model.asrVersion {
            let models = try await AsrModels.downloadAndLoad(
                version: version,
                progressHandler: progressBridge
            )
            self.batchManager = AsrManager(config: .default, models: models)
            self.loadedModel = model
        }

        onProgress(ModelLoadProgress(fraction: 1.0, statusText: "\(model.displayName) ready"))
    }

    /// Configures (or disables) decoder-level CTC 110M acoustic vocabulary boosting for
    /// both live streaming (`Parakeet Unified`) and batch (`AsrManager`) models.
    public func configureVocabulary(
        enabled: Bool,
        terms: [VocabularyEntry],
        onProgress: (@Sendable (ModelLoadProgress) -> Void)? = nil
    ) async throws {
        let cleanedTerms = terms.filter {
            !$0.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        self.vocabEnabled = enabled
        self.vocabTerms = cleanedTerms

        if !enabled || cleanedTerms.isEmpty {
            batchVocabSession = nil
            if let streaming = streamingManager, streamingVocabConfigured, let ctc = ctcModels {
                let empty = CustomVocabularyContext(terms: [])
                try? await streaming.configureVocabularyBoosting(vocabulary: empty, ctcModels: ctc)
                streamingVocabConfigured = false
            }
            return
        }

        if ctcModels == nil {
            let cached = CtcVocabularyCache.isCached
            onProgress?(
                ModelLoadProgress(
                    fraction: cached ? 0.6 : 0.05,
                    statusText: cached
                        ? "Loading CTC vocabulary booster…"
                        : "Downloading CTC 110M vocabulary booster (~130 MB)…"
                )
            )
            let lastPct = OSAllocatedUnfairLock<Int>(initialState: -1)
            ctcModels = try await CtcModels.downloadAndLoad(
                variant: .ctc110m,
                progressHandler: { progress in
                    let fraction = min(max(progress.fractionCompleted, 0.05), 0.95)
                    let pct = Int((fraction * 100).rounded())
                    let shouldEmit = lastPct.withLock { prev -> Bool in
                        guard pct != prev else { return false }
                        prev = pct
                        return true
                    }
                    if shouldEmit {
                        onProgress?(
                            ModelLoadProgress(
                                fraction: fraction,
                                statusText: "Preparing CTC vocabulary booster (\(pct)%)…"
                            )
                        )
                    }
                }
            )
        }

        try await applyVocabularyToLoadedEngines()
        onProgress?(ModelLoadProgress(fraction: 1.0, statusText: "Vocabulary booster ready"))
    }

    private func applyVocabularyToLoadedEngines() async throws {
        guard vocabEnabled, !vocabTerms.isEmpty else { return }
        if ctcModels == nil {
            ctcModels = try await CtcModels.downloadAndLoad(variant: .ctc110m)
        }
        guard let ctcModels else { return }

        let customTerms = vocabTerms.map { entry in
            CustomVocabularyTerm(
                text: entry.term.trimmingCharacters(in: .whitespacesAndNewlines),
                aliases: entry.aliases.isEmpty ? nil : entry.aliases
            )
        }
        let context = CustomVocabularyContext(terms: customTerms)

        batchVocabSession = try await VocabularyBoostingSession(
            vocabulary: context,
            ctcModels: ctcModels
        )

        if let streamingManager {
            try await streamingManager.configureVocabularyBoosting(
                vocabulary: context,
                ctcModels: ctcModels
            )
            streamingVocabConfigured = true
        }
    }

    // MARK: - Live Streaming Pipeline (Parakeet Unified)

    public func beginStreamingSession() async throws {
        guard let streamingManager else {
            throw ASRError.notInitialized
        }
        try await streamingManager.reset()
        _ = await streamingManager.consumeVocabularyReplacements()
    }

    /// Appends a live audio chunk, processes any ready streaming windows on ANE,
    /// and returns the current rolling partial transcript.
    public func pushStreamingChunk(samples: [Float], sampleRate: Double) async throws -> String {
        guard let streamingManager else {
            throw ASRError.notInitialized
        }
        guard !samples.isEmpty else {
            return await streamingManager.getPartialTranscript()
        }
        guard let buffer = makePCMBuffer(samples: samples, sampleRate: sampleRate) else {
            return await streamingManager.getPartialTranscript()
        }
        try await streamingManager.appendAudio(buffer)
        try await streamingManager.processBufferedAudio()
        return await streamingManager.getPartialTranscript()
    }

    /// Appends any remaining tail audio, flushes the final streaming window + CTC rescore,
    /// and returns the completed transcript.
    public func finishStreamingSession(
        trailingSamples: [Float],
        sampleRate: Double,
        audioDuration: TimeInterval,
        appendTrailingSpace: Bool = false
    ) async throws -> TranscriptionOutput {
        guard let streamingManager else {
            throw ASRError.notInitialized
        }

        let start = Date()
        if !trailingSamples.isEmpty,
           let buffer = makePCMBuffer(samples: trailingSamples, sampleRate: sampleRate)
        {
            try await streamingManager.appendAudio(buffer)
        }

        let rawText = try await streamingManager.finish()
        let elapsed = Date().timeIntervalSince(start)
        let replacements = await streamingManager.consumeVocabularyReplacements()
        let boosted = deduplicatedBoostedTerms(from: replacements)

        let formatted = AudioUtils.formatTranscript(
            rawText,
            appendTrailingSpace: appendTrailingSpace
        )

        return TranscriptionOutput(
            text: formatted,
            audioDuration: audioDuration,
            processingTime: elapsed,
            confidence: 1.0,
            boostedTerms: boosted,
            streamed: true
        )
    }

    // MARK: - Batch Pipeline (Parakeet Ultra, Bark 3.0 Clean, Phonon-2.5, v3)

    /// Transcribes 16 kHz mono Float32 samples using the currently loaded batch model,
    /// optionally applying decoder-level CTC acoustic vocabulary boosting.
    public func transcribe(
        samples16k: [Float],
        appendTrailingSpace: Bool = false
    ) async throws -> TranscriptionOutput {
        if isStreamingActive {
            try await beginStreamingSession()
            // Feed in 1-second slices to simulate streaming if called directly with a full buffer.
            let chunkSize = Int(AudioUtils.targetSampleRate)
            var offset = 0
            while offset + chunkSize < samples16k.count {
                let slice = Array(samples16k[offset..<(offset + chunkSize)])
                _ = try await pushStreamingChunk(samples: slice, sampleRate: AudioUtils.targetSampleRate)
                offset += chunkSize
            }
            let tail = Array(samples16k[offset..<samples16k.count])
            return try await finishStreamingSession(
                trailingSamples: tail,
                sampleRate: AudioUtils.targetSampleRate,
                audioDuration: Double(samples16k.count) / AudioUtils.targetSampleRate,
                appendTrailingSpace: appendTrailingSpace
            )
        }

        guard let manager = batchManager else {
            throw ASRError.notInitialized
        }

        let prepared = AudioUtils.padIfNeeded(samples: samples16k)
        let layers = await manager.decoderLayerCount
        var state = TdtDecoderState.make(decoderLayers: layers)

        let start = Date()
        let result = try await manager.transcribe(prepared, decoderState: &state)

        var text = result.text
        var boostedTerms: [String] = []

        if let session = batchVocabSession,
           let timings = result.tokenTimings,
           !timings.isEmpty,
           session.hasCTCRescoringCandidates(text: text, tokenTimings: timings)
        {
            if let rescored = await session.rescore(
                text: text,
                tokenTimings: timings,
                audioSamples: prepared
            ) {
                if rescored.wasModified {
                    text = rescored.text
                }
                boostedTerms = deduplicatedBoostedTerms(from: rescored.replacements)
            }
        }

        let elapsed = Date().timeIntervalSince(start)
        let formatted = AudioUtils.formatTranscript(
            text,
            appendTrailingSpace: appendTrailingSpace
        )

        return TranscriptionOutput(
            text: formatted,
            audioDuration: Double(samples16k.count) / AudioUtils.targetSampleRate,
            processingTime: elapsed,
            confidence: result.confidence,
            boostedTerms: boostedTerms,
            streamed: false
        )
    }

    /// Transcribes an audio file URL directly (used by `--self-test` verification).
    public func transcribeFile(at url: URL) async throws -> TranscriptionOutput {
        let converter = AudioConverter()
        let samples = try converter.resampleAudioFile(url)
        return try await transcribe(samples16k: samples, appendTrailingSpace: false)
    }

    private func makePCMBuffer(samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(samples.count)
              )
        else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                channel.update(from: base, count: samples.count)
            }
        }
        return buffer
    }

    private func deduplicatedBoostedTerms(
        from results: [VocabularyRescorer.RescoringResult]
    ) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for item in results where item.shouldReplace {
            guard let word = item.replacementWord, !word.isEmpty else { continue }
            if seen.insert(word.lowercased()).inserted {
                terms.append(word)
            }
        }
        return terms
    }
}
