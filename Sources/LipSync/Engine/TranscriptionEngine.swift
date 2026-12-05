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

    public var realTimeFactor: Double {
        guard processingTime > 0 else { return 0 }
        return audioDuration / processingTime
    }
}

public extension ModelOption {
    var asrVersion: AsrModelVersion {
        switch self {
        case .parakeetUltra: return .ultra
        case .bark3Clean: return .bark3Clean
        case .phonon25: return .phonon25
        case .parakeetV3: return .v3
        }
    }

    var cacheDirectory: URL {
        AsrModels.defaultCacheDirectory(for: asrVersion)
    }

    var isCachedLocally: Bool {
        AsrModels.modelsExist(at: cacheDirectory, version: asrVersion)
    }

    var cachedSizeBytes: Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cacheDirectory.path),
              let enumerator = fm.enumerator(
                  at: cacheDirectory,
                  includingPropertiesForKeys: [.fileSizeKey],
                  options: [.skipsHiddenFiles]
              )
        else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func removeCachedFiles() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: cacheDirectory.path) {
            try fm.removeItem(at: cacheDirectory)
        }
    }
}

/// Actor owning the active FluidAudio `AsrManager` and loaded Core ML Parakeet weights.
public actor TranscriptionEngine {
    private var asrManager: AsrManager?
    private var loadedModel: ModelOption?

    public init() {}

    public var currentModel: ModelOption? {
        loadedModel
    }

    public var isReady: Bool {
        asrManager != nil && loadedModel != nil
    }

    /// Downloads (if needed) and loads the requested Core ML model onto the Apple Neural Engine.
    public func load(
        model: ModelOption,
        onProgress: @escaping @Sendable (ModelLoadProgress) -> Void
    ) async throws {
        if loadedModel == model, asrManager != nil {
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

        let models = try await AsrModels.downloadAndLoad(
            version: model.asrVersion,
            progressHandler: { progress in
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
        )

        if let existing = asrManager {
            await existing.cleanup()
        }

        let manager = AsrManager(config: .default, models: models)
        self.asrManager = manager
        self.loadedModel = model

        onProgress(ModelLoadProgress(fraction: 1.0, statusText: "\(model.displayName) ready"))
    }

    /// Transcribes 16 kHz mono Float32 samples using the currently loaded Parakeet model.
    public func transcribe(
        samples16k: [Float],
        appendTrailingSpace: Bool = false
    ) async throws -> TranscriptionOutput {
        guard let manager = asrManager else {
            throw ASRError.notInitialized
        }

        let prepared = AudioUtils.padIfNeeded(samples: samples16k)
        let layers = await manager.decoderLayerCount
        var state = TdtDecoderState.make(decoderLayers: layers)

        let start = Date()
        let result = try await manager.transcribe(prepared, decoderState: &state)
        let elapsed = Date().timeIntervalSince(start)

        let formatted = AudioUtils.formatTranscript(
            result.text,
            appendTrailingSpace: appendTrailingSpace
        )

        return TranscriptionOutput(
            text: formatted,
            audioDuration: Double(samples16k.count) / AudioUtils.targetSampleRate,
            processingTime: result.processingTime > 0 ? result.processingTime : elapsed,
            confidence: result.confidence
        )
    }

    /// Transcribes an audio file URL directly (used by `--self-test` verification).
    public func transcribeFile(at url: URL) async throws -> TranscriptionOutput {
        let converter = AudioConverter()
        let samples = try converter.resampleAudioFile(url)
        return try await transcribe(samples16k: samples, appendTrailingSpace: false)
    }
}
