import Foundation

public enum MediaImportError: LocalizedError {
    case ffmpegNotFound
    case decodeFailed(String)
    case noSpeechDetected

    public var errorDescription: String? {
        switch self {
        case .ffmpegNotFound:
            return "未找到 ffmpeg（请确认已通过 Homebrew 安装 ffmpeg）。"
        case .decodeFailed(let detail):
            return "音视频解码失败：\(detail)"
        case .noSpeechDetected:
            return "未从该文件中检测到可识别的语音片段。"
        }
    }
}

/// Decodes local audio/video files via ffmpeg into 16kHz mono PCM and segments them for batch transcription.
public enum MediaFileTranscriber {
    public static func locateFFmpeg() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Decodes an audio/video file into 16kHz mono Float32 PCM samples using ffmpeg.
    public static func decodeTo16kMonoPCM(fileURL: URL) throws -> [Float] {
        guard let ffmpeg = locateFFmpeg() else {
            throw MediaImportError.ffmpegNotFound
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = [
            "-nostdin",
            "-v", "error",
            "-i", fileURL.path,
            "-ac", "1",
            "-ar", "16000",
            "-f", "f32le",
            "pipe:1"
        ]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        let pcmData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0 else {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知错误"
            throw MediaImportError.decodeFailed(msg)
        }

        let count = pcmData.count / MemoryLayout<Float>.size
        guard count > 0 else {
            throw MediaImportError.noSpeechDetected
        }

        var samples = [Float](repeating: 0, count: count)
        _ = samples.withUnsafeMutableBytes { dst in
            pcmData.copyBytes(to: dst, count: count * MemoryLayout<Float>.size)
        }
        return samples
    }

    /// Splits decoded 16kHz PCM audio into natural speech segments using VAD, falling back to fixed windows if needed.
    public static func segmentPCM(_ samples: [Float], vadThreshold: Float = 0.012) -> [[Float]] {
        let segmenter = SpeechSegmenter(
            config: SpeechSegmenterConfig(
                sampleRate: 16_000,
                vadThreshold: vadThreshold,
                silenceTimeoutSec: 0.65,
                partialIntervalSec: 30.0,
                minSpeechDurationSec: 0.35,
                minPartialDurationSec: 30.0,
                maxSegmentSec: 18.0,
                preRollSec: 0.25
            )
        )

        var segments: [[Float]] = []
        let chunkSize = 16_000 // 1s chunks
        var offset = 0
        while offset < samples.count {
            let end = min(offset + chunkSize, samples.count)
            let chunk = Array(samples[offset..<end])
            offset = end
            for event in segmenter.process(samples: chunk) {
                if case .final(let seg, _) = event {
                    segments.append(seg)
                }
            }
        }
        if let flushed = segmenter.flushIfNeeded(), case .final(let seg, _) = flushed {
            segments.append(seg)
        }

        // Fallback for very quiet recordings: split into 15s windows so nothing is silently skipped
        if segments.isEmpty && samples.count >= 8_000 {
            let windowSize = 16_000 * 15
            var i = 0
            while i < samples.count {
                let end = min(i + windowSize, samples.count)
                let slice = Array(samples[i..<end])
                if SpeechSegmenter.computeRMS(slice) > 0.0015 {
                    segments.append(slice)
                }
                i = end
            }
        }
        return segments
    }
}
