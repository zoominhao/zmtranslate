import Foundation

public enum SegmentEvent: Equatable, Sendable {
    case speechStarted(generation: Int)
    case partial(samples: [Float], generation: Int)
    case final(samples: [Float], generation: Int)
}

public struct SpeechSegmenterConfig: Equatable, Sendable {
    public var sampleRate: Int = 16_000
    public var vadThreshold: Float = 0.014
    public var silenceTimeoutSec: Double = 0.75
    public var partialIntervalSec: Double = 0.85
    public var minSpeechDurationSec: Double = 0.35
    public var minPartialDurationSec: Double = 0.55
    public var maxSegmentSec: Double = 14.0
    public var preRollSec: Double = 0.35

    public init(
        sampleRate: Int = 16_000,
        vadThreshold: Float = 0.014,
        silenceTimeoutSec: Double = 0.75,
        partialIntervalSec: Double = 0.85,
        minSpeechDurationSec: Double = 0.35,
        minPartialDurationSec: Double = 0.55,
        maxSegmentSec: Double = 14.0,
        preRollSec: Double = 0.35
    ) {
        self.sampleRate = sampleRate
        self.vadThreshold = vadThreshold
        self.silenceTimeoutSec = silenceTimeoutSec
        self.partialIntervalSec = partialIntervalSec
        self.minSpeechDurationSec = minSpeechDurationSec
        self.minPartialDurationSec = minPartialDurationSec
        self.maxSegmentSec = maxSegmentSec
        self.preRollSec = preRollSec
    }
}

/// Deterministic RMS + pre-roll + hysteresis VAD segmenter operating on 16kHz mono Float32 audio.
public final class SpeechSegmenter {
    public var config: SpeechSegmenterConfig

    private var preRoll: [Float] = []
    private var speechBuffer: [Float] = []
    private var isSpeaking: Bool = false
    private var silentSamples: Int = 0
    private var samplesSinceLastPartial: Int = 0
    private var generation: Int = 0
    private var noiseFloor: Float = 0.004

    public private(set) var smoothedLevel: Float = 0.0
    public var speechActive: Bool { isSpeaking }

    public init(config: SpeechSegmenterConfig = SpeechSegmenterConfig()) {
        self.config = config
    }

    public func reset() {
        preRoll.removeAll(keepingCapacity: true)
        speechBuffer.removeAll(keepingCapacity: true)
        isSpeaking = false
        silentSamples = 0
        samplesSinceLastPartial = 0
        smoothedLevel = 0.0
    }

    /// Processes a chunk of 16kHz mono PCM samples and emits zero or more segment events.
    public func process(samples: [Float]) -> [SegmentEvent] {
        guard !samples.isEmpty else { return [] }
        var events: [SegmentEvent] = []

        // Process in ~30ms frames (480 samples at 16kHz) for responsive VAD timing
        let frameSize = max(160, config.sampleRate * 30 / 1000)
        var index = 0
        while index < samples.count {
            let end = min(index + frameSize, samples.count)
            let frame = Array(samples[index..<end])
            index = end
            events.append(contentsOf: processFrame(frame))
        }
        return events
    }

    /// Flushes any active utterance when stopping capture so the last spoken phrase is not lost.
    public func flushIfNeeded() -> SegmentEvent? {
        guard isSpeaking else { return nil }
        let minSamples = Int(Double(config.sampleRate) * config.minSpeechDurationSec)
        let captured = speechBuffer
        let gen = generation
        speechBuffer.removeAll(keepingCapacity: true)
        isSpeaking = false
        silentSamples = 0
        samplesSinceLastPartial = 0
        guard captured.count >= minSamples else { return nil }
        return .final(samples: captured, generation: gen)
    }

    private func processFrame(_ frame: [Float]) -> [SegmentEvent] {
        let rms = Self.computeRMS(frame)
        smoothedLevel = smoothedLevel * 0.65 + min(1.0, rms * 10.0) * 0.35

        let preRollLimit = max(0, Int(Double(config.sampleRate) * config.preRollSec))
        let silenceLimit = max(1, Int(Double(config.sampleRate) * config.silenceTimeoutSec))
        let partialInterval = max(1, Int(Double(config.sampleRate) * config.partialIntervalSec))
        let minSpeechSamples = max(1, Int(Double(config.sampleRate) * config.minSpeechDurationSec))
        let minPartialSamples = max(1, Int(Double(config.sampleRate) * config.minPartialDurationSec))
        let maxSegmentSamples = max(config.sampleRate * 2, Int(Double(config.sampleRate) * config.maxSegmentSec))

        // Adaptive trigger threshold: never drop below user-configured vadThreshold,
        // and gently rise above ambient room noise floor when idle.
        let triggerThreshold = max(config.vadThreshold, noiseFloor * 2.2)
        let releaseThreshold = triggerThreshold * 0.65

        var events: [SegmentEvent] = []

        if !isSpeaking {
            if rms >= triggerThreshold {
                isSpeaking = true
                generation += 1
                silentSamples = 0
                samplesSinceLastPartial = 0
                speechBuffer.removeAll(keepingCapacity: true)
                speechBuffer.append(contentsOf: preRoll)
                speechBuffer.append(contentsOf: frame)
                preRoll.removeAll(keepingCapacity: true)
                events.append(.speechStarted(generation: generation))
            } else {
                // Smoothly track ambient noise floor (capped so loud steady noise doesn't deafen VAD)
                noiseFloor = min(config.vadThreshold * 1.6, noiseFloor * 0.96 + rms * 0.04)
                preRoll.append(contentsOf: frame)
                if preRoll.count > preRollLimit {
                    preRoll.removeFirst(preRoll.count - preRollLimit)
                }
            }
        } else {
            speechBuffer.append(contentsOf: frame)
            samplesSinceLastPartial += frame.count

            if rms >= releaseThreshold {
                silentSamples = 0
            } else {
                silentSamples += frame.count
            }

            if speechBuffer.count >= maxSegmentSamples {
                // Force finalize long monologue cleanly while keeping tiny overlap for next sentence
                let finalized = speechBuffer
                let gen = generation
                let tailCount = min(config.sampleRate / 5, speechBuffer.count)
                let tail = Array(speechBuffer.suffix(tailCount))
                speechBuffer.removeAll(keepingCapacity: true)
                speechBuffer.append(contentsOf: tail)
                generation += 1
                silentSamples = 0
                samplesSinceLastPartial = 0
                events.append(.final(samples: finalized, generation: gen))
                events.append(.speechStarted(generation: generation))
            } else if silentSamples >= silenceLimit {
                let finalized = trimTrailingSilence(speechBuffer, keepSamples: config.sampleRate / 6)
                let gen = generation
                speechBuffer.removeAll(keepingCapacity: true)
                isSpeaking = false
                silentSamples = 0
                samplesSinceLastPartial = 0
                if finalized.count >= minSpeechSamples {
                    events.append(.final(samples: finalized, generation: gen))
                }
            } else if samplesSinceLastPartial >= partialInterval && speechBuffer.count >= minPartialSamples {
                samplesSinceLastPartial = 0
                events.append(.partial(samples: speechBuffer, generation: generation))
            }
        }

        return events
    }

    private func trimTrailingSilence(_ samples: [Float], keepSamples: Int) -> [Float] {
        let excessSilence = max(0, silentSamples - keepSamples)
        let targetCount = max(0, samples.count - excessSilence)
        if targetCount >= samples.count { return samples }
        return Array(samples.prefix(targetCount))
    }

    public static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples {
            sumSq += s * s
        }
        return sqrtf(sumSq / Float(samples.count))
    }
}
