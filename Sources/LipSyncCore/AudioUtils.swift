import Foundation

/// Pure audio & text helpers shared by the app and unit tests.
public enum AudioUtils {
    /// Target ASR sample rate (16 kHz mono).
    public static let targetSampleRate: Double = 16_000

    /// Minimum length required by Parakeet TDT Core ML models (0.3s -> 4,800 samples).
    /// We pad slightly higher (0.5s -> 8,000 samples) when a short word was spoken.
    public static let minimumSamplesForModel: Int = 8_000

    /// Recordings shorter than 120ms are treated as accidental taps / empty.
    public static let minimumRecordingDuration: TimeInterval = 0.12

    /// Downmixes multi-channel non-interleaved float channel pointers into mono samples.
    public static func downmixToMono(channels: [[Float]]) -> [Float] {
        guard let first = channels.first, !first.isEmpty else { return [] }
        if channels.count == 1 {
            return first
        }
        let frameCount = first.count
        let channelCount = Float(channels.count)
        var mono = [Float](repeating: 0, count: frameCount)
        for ch in channels {
            let count = min(frameCount, ch.count)
            for i in 0..<count {
                mono[i] += ch[i]
            }
        }
        for i in 0..<frameCount {
            mono[i] /= channelCount
        }
        return mono
    }

    /// Computes a normalized perceptual microphone level in `0.0...1.0` from PCM samples.
    public static func normalizedAudioLevel(samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares: Float = 0
        for s in samples {
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(samples.count))
        guard rms > 0.0001 else { return 0 }
        // Map roughly -55 dB .. -10 dB into 0 ... 1 for natural waveform animation.
        let db = 20 * log10(rms)
        let normalized = (db + 55.0) / 45.0
        return min(max(normalized, 0), 1)
    }

    /// Returns true if the audio buffer contains energy above a near-silent floor.
    public static func containsAudibleSpeech(samples: [Float], rmsThreshold: Float = 0.0015) -> Bool {
        guard !samples.isEmpty else { return false }
        var peak: Float = 0
        var sumSquares: Double = 0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
            sumSquares += Double(s) * Double(s)
        }
        let rms = Float(sqrt(sumSquares / Double(samples.count)))
        return rms >= rmsThreshold || peak >= rmsThreshold * 4
    }

    /// Pads short 16 kHz audio clips with trailing silence so Parakeet accepts single-word utterances.
    public static func padIfNeeded(
        samples: [Float],
        minimumCount: Int = minimumSamplesForModel
    ) -> [Float] {
        guard !samples.isEmpty, samples.count < minimumCount else {
            return samples
        }
        var padded = samples
        padded.append(contentsOf: repeatElement(Float(0), count: minimumCount - samples.count))
        return padded
    }

    /// Trims leading and trailing near-silence from 16 kHz audio while keeping generous padding
    /// around speech boundaries so initial plosives and trailing consonants are preserved.
    public static func trimSilence(
        samples: [Float],
        sampleRate: Double = targetSampleRate,
        paddingSeconds: Double = 0.25
    ) -> [Float] {
        guard !samples.isEmpty else { return [] }

        let frameSize = max(1, Int(sampleRate * 0.02)) // 20 ms frames
        let frameCount = samples.count / frameSize
        guard frameCount > 2 else { return samples }

        var frameRMS = [Float](repeating: 0, count: frameCount)
        var maxRMS: Float = 0

        for f in 0..<frameCount {
            let start = f * frameSize
            let end = start + frameSize
            var sumSq: Float = 0
            for i in start..<end {
                let s = samples[i]
                sumSq += s * s
            }
            let rms = sqrt(sumSq / Float(frameSize))
            frameRMS[f] = rms
            if rms > maxRMS { maxRMS = rms }
        }

        // Adaptive threshold: never higher than 0.015 and never below ambient floor 0.004.
        let threshold = min(max(maxRMS * 0.06, 0.004), 0.015)

        guard let firstActive = frameRMS.firstIndex(where: { $0 >= threshold }),
              let lastActive = frameRMS.lastIndex(where: { $0 >= threshold })
        else {
            return samples
        }

        let padSamples = Int(sampleRate * paddingSeconds)
        let startIndex = max(0, firstActive * frameSize - padSamples)
        let endIndex = min(samples.count, (lastActive + 1) * frameSize + padSamples)

        guard startIndex < endIndex else { return samples }
        return Array(samples[startIndex..<endIndex])
    }

    /// Gently boosts quiet recordings toward a healthy peak level while capping maximum gain
    /// so ambient noise floors are never over-amplified.
    public static func normalizeQuietAudio(
        samples: [Float],
        targetPeak: Float = 0.75,
        minimumPeakToBoost: Float = 0.01,
        skipAbovePeak: Float = 0.35,
        maxGain: Float = 6.0
    ) -> [Float] {
        guard !samples.isEmpty else { return [] }

        var peak: Float = 0
        for s in samples {
            let a = abs(s)
            if a > peak { peak = a }
        }

        guard peak >= minimumPeakToBoost, peak < skipAbovePeak else {
            return samples
        }

        let gain = min(targetPeak / peak, maxGain)
        guard gain > 1.05 else { return samples }

        return samples.map { min(max($0 * gain, -0.99), 0.99) }
    }

    /// Cleans up raw ASR output before typing into the active app.
    public static func formatTranscript(_ raw: String, appendTrailingSpace: Bool = false) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "<unk>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Collapse accidental double spaces left by stripped tokens.
        while cleaned.contains("  ") {
            cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
        }

        guard !cleaned.isEmpty else { return "" }
        if appendTrailingSpace {
            cleaned.append(" ")
        }
        return cleaned
    }
}
