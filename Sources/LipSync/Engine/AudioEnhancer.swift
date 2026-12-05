import FluidAudio
import Foundation

/// Wraps FluidAudio's compact neural speech enhancer (`LocalVQE`, 4.8M params)
/// to strip background fan noise, keyboard clatter, and room reverb before ASR.
public actor AudioEnhancer {
    private var manager: LocalVqeManager?

    public init() {}

    public var isLoaded: Bool {
        manager != nil
    }

    /// Downloads (once, ~19 MB) and loads the LocalVQE neural denoiser.
    public func prepare(
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        if manager != nil { return }
        let config = LocalVqeConfig(variant: .v13, chunk: .batch256ms, computeUnits: .cpuOnly)
        let vqe = try await LocalVqeManager(config: config) { progress in
            onProgress?(progress.fractionCompleted)
        }
        self.manager = vqe
    }

    /// Runs neural noise suppression + dereverberation on 16 kHz mono speech samples.
    public func enhance(_ samples16k: [Float]) async throws -> [Float] {
        if manager == nil {
            try await prepare()
        }
        guard let manager else { return samples16k }
        return try await manager.process(mic: samples16k)
    }

    public func unload() {
        manager = nil
    }
}
