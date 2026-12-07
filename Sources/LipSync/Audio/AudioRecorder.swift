@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import FluidAudio
import Foundation
import LipSyncCore
import os

public struct RecordedAudio: Sendable {
    public let samples16k: [Float]
    public let duration: TimeInterval
    /// Any remaining un-flushed mono samples since the last `onStreamingChunk` callback.
    public let trailingStreamSamples: [Float]
    public let trailingStreamSampleRate: Double
}

public enum AudioRecorderError: LocalizedError {
    case alreadyRecording
    case invalidInputFormat
    case engineStartFailed(Error)
    case emptyRecording

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "Recording is already in progress."
        case .invalidInputFormat:
            return "Could not access an active microphone input format."
        case .engineStartFailed(let error):
            return "Failed to start audio engine: \(error.localizedDescription)"
        case .emptyRecording:
            return "No audio was captured."
        }
    }
}

/// Captures microphone audio via `AVAudioEngine`, streams live RMS level updates and optional
/// ordered audio chunks for live streaming ASR, and resamples the completed recording to 16 kHz mono.
public final class AudioRecorder: @unchecked Sendable {
    private struct CaptureState {
        var isRecording: Bool = false
        var nativeSampleRate: Double = 48_000
        var nativeSamples: [Float] = []
        var alreadyResampledSamples: [Float] = []
        var pendingStreamSamples: [Float] = []
        var pendingStreamSampleRate: Double = 48_000
        var startDate: Date?
    }

    private let lock = OSAllocatedUnfairLock(initialState: CaptureState())
    private var engine: AVAudioEngine?
    private let converter = AudioConverter()

    public init() {}

    public func start(
        preferredDeviceUID: String? = nil,
        onStreamingChunk: (@Sendable ([Float], Double) -> Void)? = nil,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        let alreadyActive = lock.withLock { $0.isRecording }
        guard !alreadyActive else {
            throw AudioRecorderError.alreadyRecording
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if let uid = preferredDeviceUID,
           !uid.isEmpty,
           var deviceID = AudioDeviceManager.deviceID(forUID: uid),
           let audioUnit = inputNode.audioUnit
        {
            AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioRecorderError.invalidInputFormat
        }

        lock.withLock { state in
            state.isRecording = true
            state.nativeSampleRate = inputFormat.sampleRate
            state.nativeSamples.removeAll(keepingCapacity: true)
            state.nativeSamples.reserveCapacity(Int(inputFormat.sampleRate * 10))
            state.alreadyResampledSamples.removeAll(keepingCapacity: true)
            state.pendingStreamSamples.removeAll(keepingCapacity: true)
            state.pendingStreamSampleRate = inputFormat.sampleRate
            state.startDate = Date()
        }

        let sampleLock = lock
        let fallbackConverter = converter

        // Passing `format: nil` attaches using the hardware's native bus format, avoiding
        // format-mismatch exceptions with AirPods, external USB mics, or sample-rate changes.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard buffer.frameLength > 0 else { return }

            let extracted = Self.extractMonoFloat(from: buffer, fallbackConverter: fallbackConverter)
            let level = AudioUtils.normalizedAudioLevel(samples: extracted.samples)
            let chunkRate = extracted.isAlready16k ? AudioUtils.targetSampleRate : buffer.format.sampleRate

            let readyStreamChunk: ([Float], Double)? = sampleLock.withLock { state in
                guard state.isRecording else { return nil }
                if extracted.isAlready16k {
                    state.alreadyResampledSamples.append(contentsOf: extracted.samples)
                } else {
                    state.nativeSampleRate = buffer.format.sampleRate
                    state.nativeSamples.append(contentsOf: extracted.samples)
                }

                guard onStreamingChunk != nil else { return nil }

                // If sample rate unexpectedly changes mid-stream, flush previous chunk first.
                if !state.pendingStreamSamples.isEmpty && state.pendingStreamSampleRate != chunkRate {
                    let flushed = (state.pendingStreamSamples, state.pendingStreamSampleRate)
                    state.pendingStreamSamples = extracted.samples
                    state.pendingStreamSampleRate = chunkRate
                    return flushed
                }

                state.pendingStreamSampleRate = chunkRate
                state.pendingStreamSamples.append(contentsOf: extracted.samples)

                // Emit ~0.35 s chunks so streaming ASR updates smoothly without excessive overhead.
                let chunkTarget = max(1_600, Int(chunkRate * 0.35))
                if state.pendingStreamSamples.count >= chunkTarget {
                    let chunk = state.pendingStreamSamples
                    state.pendingStreamSamples.removeAll(keepingCapacity: true)
                    return (chunk, chunkRate)
                }
                return nil
            }

            if let (chunk, rate) = readyStreamChunk {
                onStreamingChunk?(chunk, rate)
            }
            onLevel(level)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            lock.withLock { $0.isRecording = false }
            throw AudioRecorderError.engineStartFailed(error)
        }

        self.engine = engine
    }

    public func stop() throws -> RecordedAudio {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }

        let snapshot = lock.withLock { state -> (
            native: [Float],
            nativeRate: Double,
            resampled: [Float],
            trailingStream: [Float],
            trailingStreamRate: Double,
            elapsed: TimeInterval
        ) in
            state.isRecording = false
            let native = state.nativeSamples
            let rate = state.nativeSampleRate
            let resampled = state.alreadyResampledSamples
            let trailing = state.pendingStreamSamples
            let trailingRate = state.pendingStreamSampleRate
            let elapsed = state.startDate.map { Date().timeIntervalSince($0) } ?? 0
            state.nativeSamples.removeAll(keepingCapacity: false)
            state.alreadyResampledSamples.removeAll(keepingCapacity: false)
            state.pendingStreamSamples.removeAll(keepingCapacity: false)
            state.startDate = nil
            return (native, rate, resampled, trailing, trailingRate, elapsed)
        }

        let samples16k: [Float]
        if !snapshot.native.isEmpty {
            samples16k = try converter.resample(snapshot.native, from: snapshot.nativeRate)
        } else if !snapshot.resampled.isEmpty {
            samples16k = snapshot.resampled
        } else {
            throw AudioRecorderError.emptyRecording
        }

        let audioDuration = Double(samples16k.count) / AudioUtils.targetSampleRate
        return RecordedAudio(
            samples16k: samples16k,
            duration: max(audioDuration, snapshot.elapsed),
            trailingStreamSamples: snapshot.trailingStream,
            trailingStreamSampleRate: snapshot.trailingStreamRate
        )
    }

    public func cancel() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }

        lock.withLock { state in
            state.isRecording = false
            state.nativeSamples.removeAll(keepingCapacity: false)
            state.alreadyResampledSamples.removeAll(keepingCapacity: false)
            state.pendingStreamSamples.removeAll(keepingCapacity: false)
            state.startDate = nil
        }
    }

    private static func extractMonoFloat(
        from buffer: AVAudioPCMBuffer,
        fallbackConverter: AudioConverter
    ) -> (samples: [Float], isAlready16k: Bool) {
        let format = buffer.format
        let frameLength = Int(buffer.frameLength)
        let channelCount = Int(format.channelCount)

        if format.commonFormat == .pcmFormatFloat32, let channelData = buffer.floatChannelData {
            if !format.isInterleaved {
                if channelCount == 1 {
                    let ptr = channelData[0]
                    return (Array(UnsafeBufferPointer(start: ptr, count: frameLength)), false)
                }
                var mono = [Float](repeating: 0, count: frameLength)
                let scale = 1.0 / Float(channelCount)
                for ch in 0..<channelCount {
                    let ptr = channelData[ch]
                    for i in 0..<frameLength {
                        mono[i] += ptr[i] * scale
                    }
                }
                return (mono, false)
            } else {
                let ptr = channelData[0]
                var mono = [Float](repeating: 0, count: frameLength)
                let scale = 1.0 / Float(channelCount)
                for i in 0..<frameLength {
                    var sum: Float = 0
                    let base = i * channelCount
                    for ch in 0..<channelCount {
                        sum += ptr[base + ch]
                    }
                    mono[i] = sum * scale
                }
                return (mono, false)
            }
        }

        // Fallback for non-float hardware buffers (e.g. Int16 Bluetooth HFP).
        if let resampled = try? fallbackConverter.resampleBuffer(buffer) {
            return (resampled, true)
        }

        return ([], false)
    }
}
