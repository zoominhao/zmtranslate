import Darwin
import Foundation

public struct VoiceprintSample: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let label: String
    public let durationSec: Double
    public let createdAt: Date
    public let embedding: [Float]

    public init(
        id: UUID = UUID(),
        label: String,
        durationSec: Double,
        createdAt: Date = Date(),
        embedding: [Float]
    ) {
        self.id = id
        self.label = label
        self.durationSec = durationSec
        self.createdAt = createdAt
        self.embedding = embedding
    }
}

public enum VoiceprintVerdict: Equatable, Sendable {
    case unenrolled
    case confidentMe(Float)
    case likelyMe(Float)
    case borderline(Float)
    case confidentOther(Float)

    public var score: Float? {
        switch self {
        case .unenrolled: return nil
        case .confidentMe(let s), .likelyMe(let s), .borderline(let s), .confidentOther(let s):
            return s
        }
    }

    public var immediateSpeaker: SpeakerRole {
        switch self {
        case .confidentMe, .likelyMe: return .me
        case .confidentOther: return .other
        case .borderline, .unenrolled: return .unknown
        }
    }

    public var isStrongBiometricDecision: Bool {
        switch self {
        case .confidentMe, .confidentOther: return true
        case .likelyMe, .borderline, .unenrolled: return false
        }
    }

    public var promptDescription: String {
        switch self {
        case .unenrolled:
            return "未录入用户声纹"
        case .confidentMe(let s):
            return String(format: "声纹高度匹配「我」（相似度 %.2f，强烈偏向「我」）", s)
        case .likelyMe(let s):
            return String(format: "声纹较匹配「我」（相似度 %.2f，倾向「我」）", s)
        case .borderline(let s):
            return String(format: "声纹处于临界区间（相似度 %.2f，请结合上下文判断）", s)
        case .confidentOther(let s):
            return String(format: "声纹明显不同于「我」（相似度 %.2f，强烈偏向「对方」）", s)
        }
    }
}

public struct VoiceprintProfile: Codable, Equatable, Sendable {
    public var samples: [VoiceprintSample]

    public init(samples: [VoiceprintSample] = []) {
        self.samples = samples
    }

    public var isEnrolled: Bool {
        !samples.isEmpty
    }

    public var centroid: [Float] {
        guard let dim = samples.first?.embedding.count, dim > 0 else { return [] }
        var sum = [Float](repeating: 0, count: dim)
        var validCount = 0
        for sample in samples where sample.embedding.count == dim {
            for i in 0..<dim {
                sum[i] += sample.embedding[i]
            }
            validCount += 1
        }
        guard validCount > 0 else { return [] }
        return Self.l2Normalize(sum)
    }

    /// Computes similarity against both the multi-sample centroid and the best matching sample
    /// so enrolling both Chinese and English samples gives full accuracy across both languages.
    public func similarity(to embedding: [Float]) -> Float? {
        guard isEnrolled, !embedding.isEmpty else { return nil }
        let normalized = Self.l2Normalize(embedding)
        let center = centroid
        guard center.count == normalized.count else { return nil }

        let centroidSim = Self.cosineSimilarity(center, normalized)
        let bestSampleSim = samples
            .filter { $0.embedding.count == normalized.count }
            .map { Self.cosineSimilarity($0.embedding, normalized) }
            .max() ?? centroidSim

        return max(centroidSim, bestSampleSim)
    }

    public func classify(
        embedding: [Float],
        threshold: Float,
        otherSpeakerScore: Float? = nil
    ) -> VoiceprintVerdict {
        guard let score = similarity(to: embedding) else {
            return .unenrolled
        }
        return Self.classify(score: score, threshold: threshold, otherSpeakerScore: otherSpeakerScore)
    }

    /// Classifies speaker using both user's voiceprint similarity and (when available) the
    /// session's adaptive "other speaker" prototype margin so short utterances stay accurate.
    public static func classify(
        score: Float,
        threshold: Float,
        otherSpeakerScore: Float? = nil
    ) -> VoiceprintVerdict {
        if let otherScore = otherSpeakerScore {
            let margin = score - otherScore
            if score >= threshold && margin >= 0.05 {
                return .confidentMe(score)
            }
            // Rescue short utterances ("Yeah", "Okay") that are slightly below threshold but far closer to "me" than "other"
            if score >= threshold - 0.07 && margin >= 0.16 {
                return .confidentMe(score)
            }
            if otherScore >= score + 0.08 && score < threshold {
                return .confidentOther(score)
            }
            if score < threshold - 0.10 {
                return .confidentOther(score)
            }
            return .borderline(score)
        }

        // Without an adaptive other-speaker prototype yet:
        // Any score meeting the calibrated threshold is confidently "me" so LLM won't flip user's questions to "other".
        if score >= threshold {
            return .confidentMe(score)
        } else if score >= threshold - 0.08 {
            return .borderline(score)
        } else {
            return .confidentOther(score)
        }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrtf(normA) * sqrtf(normB)
        return denom > 1e-8 ? dot / denom : 0
    }

    public static func l2Normalize(_ v: [Float]) -> [Float] {
        var normSq: Float = 0
        for x in v { normSq += x * x }
        let norm = sqrtf(normSq)
        guard norm > 1e-8 else { return v }
        return v.map { $0 / norm }
    }
}

/// Adaptive in-session prototype of the other speaker(s), bootstrapped automatically from
/// clear non-user utterances and manual speaker corrections.
public final class SessionOtherVoiceprintTracker {
    private var embeddings: [[Float]] = []
    private let maxSamples: Int

    public init(maxSamples: Int = 12) {
        self.maxSamples = maxSamples
    }

    public var sampleCount: Int { embeddings.count }

    public func reset() {
        embeddings.removeAll()
    }

    public func addSample(_ embedding: [Float]) {
        guard !embedding.isEmpty else { return }
        let normalized = VoiceprintProfile.l2Normalize(embedding)
        embeddings.append(normalized)
        if embeddings.count > maxSamples {
            embeddings.removeFirst(embeddings.count - maxSamples)
        }
    }

    public func similarity(to embedding: [Float]) -> Float? {
        guard !embeddings.isEmpty, !embedding.isEmpty else { return nil }
        let normalized = VoiceprintProfile.l2Normalize(embedding)
        let dim = normalized.count
        var sum = [Float](repeating: 0, count: dim)
        var best: Float = -1
        var count = 0
        for sample in embeddings where sample.count == dim {
            let sim = VoiceprintProfile.cosineSimilarity(sample, normalized)
            if sim > best { best = sim }
            for i in 0..<dim { sum[i] += sample[i] }
            count += 1
        }
        guard count > 0 else { return nil }
        let center = VoiceprintProfile.l2Normalize(sum)
        let centerSim = VoiceprintProfile.cosineSimilarity(center, normalized)
        return max(centerSim, best)
    }
}

public final class VoiceprintStore {
    public let fileURL: URL

    public init(fileURL: URL = AppSettings.appSupportDirectory.appendingPathComponent("voiceprint.json")) {
        self.fileURL = fileURL
    }

    public func load() -> VoiceprintProfile {
        guard let data = try? Data(contentsOf: fileURL),
              let profile = try? JSONDecoder().decode(VoiceprintProfile.self, from: data) else {
            return VoiceprintProfile()
        }
        return profile
    }

    public func save(_ profile: VoiceprintProfile) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

public enum VoiceprintWorkerError: LocalizedError {
    case pythonNotFound
    case scriptNotFound
    case modelNotFound(String)
    case audioTooShort
    case startupFailed(String)
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .pythonNotFound:
            return "未找到支持 onnxruntime 的 Python 3 运行环境。"
        case .scriptNotFound:
            return "未找到声纹识别脚本 speaker_worker.py。"
        case .modelNotFound(let path):
            return "未找到 3D-Speaker CAM++ 声纹模型：\(path)"
        case .audioTooShort:
            return "录音时间太短，请至少说满 1.5 秒。"
        case .startupFailed(let detail):
            return "声纹引擎启动失败：\(detail)"
        case .inferenceFailed(let detail):
            return "声纹提取失败：\(detail)"
        }
    }
}

/// Manages a persistent local Python + ONNX Runtime child process running 3D-Speaker CAM++ (zh+en 16kHz).
public actor VoiceprintWorkerClient {
    public static let modelFileName = "3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var readBuffer = Data()
    private var nextRequestID: Int = 1

    private let pidLock = NSLock()
    private nonisolated(unsafe) var activeChildPID: Int32 = 0

    public init() {}

    private nonisolated func setActiveChildPID(_ pid: Int32) {
        pidLock.withLock {
            activeChildPID = pid
        }
    }

    public nonisolated func terminateProcessSync() {
        let pid = pidLock.withLock { () -> Int32 in
            let current = activeChildPID
            activeChildPID = 0
            return current
        }
        if pid > 0 {
            Darwin.kill(pid, SIGTERM)
        }
    }

    public func isRunning() -> Bool {
        process?.isRunning == true
    }

    public func ensureStarted() throws {
        if process?.isRunning == true { return }
        stop()

        guard let pythonPath = Self.locatePythonBinary() else {
            throw VoiceprintWorkerError.pythonNotFound
        }
        guard let scriptPath = Self.locateWorkerScript() else {
            throw VoiceprintWorkerError.scriptNotFound
        }
        let modelPath = AppSettings.modelsDirectory.appendingPathComponent(Self.modelFileName).path
        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw VoiceprintWorkerError.modelNotFound(modelPath)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-u", scriptPath, modelPath]

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        self.process = proc
        self.stdinHandle = inPipe.fileHandleForWriting
        self.stdoutHandle = outPipe.fileHandleForReading
        self.readBuffer = Data()
        setActiveChildPID(proc.processIdentifier)

        // Wait for {"ready": true} line
        guard let readyLine = readNextLine(),
              let data = readyLine.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["ready"] as? Bool) == true else {
            let errData = errPipe.fileHandleForReading.availableData
            let errStr = String(data: errData, encoding: .utf8) ?? "未知错误"
            stop()
            throw VoiceprintWorkerError.startupFailed(errStr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func stop() {
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
        readBuffer.removeAll(keepingCapacity: false)
        setActiveChildPID(0)
    }

    /// Extracts a 192-dim L2-normalized speaker embedding from 16kHz mono Float32 samples (~20-35ms).
    public func extractEmbedding(samples: [Float]) throws -> [Float] {
        // Require at least 0.45s of audio for meaningful speaker verification
        guard samples.count >= 7_200 else {
            throw VoiceprintWorkerError.audioTooShort
        }
        try ensureStarted()

        let reqID = nextRequestID
        nextRequestID += 1

        var pcmData = Data(capacity: samples.count * MemoryLayout<Float>.size)
        for sample in samples {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { pcmData.append(contentsOf: $0) }
        }

        let payload: [String: Any] = [
            "id": reqID,
            "pcm_f32_b64": pcmData.base64EncodedString()
        ]
        var lineData = try JSONSerialization.data(withJSONObject: payload)
        lineData.append(0x0A) // newline

        guard let stdinHandle else {
            throw VoiceprintWorkerError.startupFailed("stdin 未就绪")
        }
        try stdinHandle.write(contentsOf: lineData)

        guard let respLine = readNextLine(),
              let respData = respLine.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any] else {
            stop()
            throw VoiceprintWorkerError.inferenceFailed("声纹服务意外断开")
        }

        if let err = json["error"] as? String {
            throw VoiceprintWorkerError.inferenceFailed(err)
        }
        guard let rawNumbers = json["embedding"] as? [NSNumber], !rawNumbers.isEmpty else {
            throw VoiceprintWorkerError.inferenceFailed("返回向量为空")
        }
        return rawNumbers.map { $0.floatValue }
    }

    private func readNextLine() -> String? {
        guard let stdoutHandle else { return nil }
        while true {
            if let nlRange = readBuffer.range(of: Data([0x0A])) {
                let lineData = readBuffer.subdata(in: readBuffer.startIndex..<nlRange.lowerBound)
                readBuffer.removeSubrange(readBuffer.startIndex..<nlRange.upperBound)
                return String(data: lineData, encoding: .utf8)
            }
            let chunk = stdoutHandle.availableData
            if chunk.isEmpty {
                return nil
            }
            readBuffer.append(chunk)
        }
    }

    public static func locatePythonBinary() -> String? {
        let candidates = [
            "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func locateWorkerScript() -> String? {
        var candidates: [String] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("speaker_worker.py").path)
        }
        let cwd = FileManager.default.currentDirectoryPath
        candidates.append(URL(fileURLWithPath: cwd).appendingPathComponent("Resources/speaker_worker.py").path)
        candidates.append(URL(fileURLWithPath: cwd).appendingPathComponent("tools/ZMTranslate/Resources/speaker_worker.py").path)
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }
}

/// Thread-safe PCM sample accumulator used during guided voiceprint enrollment and live verification.
public final class VoiceprintSampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []

    public init() {}

    public func reset() {
        lock.withLock { samples.removeAll(keepingCapacity: true) }
    }

    /// Appends 16kHz samples (capped at 15 seconds) and returns (totalDurationSec, frameRMS).
    public func append(_ chunk: [Float]) -> (durationSec: Double, level: Float) {
        let rms = SpeechSegmenter.computeRMS(chunk)
        let count = lock.withLock { () -> Int in
            let maxSamples = 16_000 * 15
            if samples.count < maxSamples {
                let remaining = maxSamples - samples.count
                samples.append(contentsOf: chunk.prefix(remaining))
            }
            return samples.count
        }
        return (Double(count) / 16_000.0, min(1.0, rms * 10.0))
    }

    public func takeAll() -> [Float] {
        lock.withLock {
            let result = samples
            samples.removeAll(keepingCapacity: false)
            return result
        }
    }
}
