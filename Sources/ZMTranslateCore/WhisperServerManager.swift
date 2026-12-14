import Darwin
import Foundation

public struct WhisperTranscriptionResult: Equatable, Sendable {
    public let rawText: String
    public let detectedLanguage: String?
    public let avgNoSpeechProb: Double?

    public init(rawText: String, detectedLanguage: String?, avgNoSpeechProb: Double?) {
        self.rawText = rawText
        self.detectedLanguage = detectedLanguage
        self.avgNoSpeechProb = avgNoSpeechProb
    }
}

public enum WhisperServerError: LocalizedError {
    case binaryNotFound
    case modelNotFound(String)
    case startupTimeout(String)
    case serverNotRunning
    case httpFailure(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "未找到 whisper-server（请确认已通过 Homebrew 安装 whisper-cpp）。"
        case .modelNotFound(let path):
            return "未找到 Whisper 模型文件：\(path)"
        case .startupTimeout(let log):
            return "whisper-server 启动超时。\(log.isEmpty ? "" : "日志: \(log)")"
        case .serverNotRunning:
            return "本地语音识别服务尚未运行。"
        case .httpFailure(let code, let body):
            return "语音识别请求失败（HTTP \(code)）：\(body)"
        case .invalidResponse:
            return "无法解析语音识别服务返回的 JSON。"
        }
    }
}

/// Discovers installed GGML Whisper models on this Mac.
public enum WhisperModelCatalog {
    public static let recommendedFileName = "ggml-large-v3-turbo-q5_0.bin"
    public static let recommendedDownloadURL = URL(
        string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
    )!

    public static func discoverModels() -> [WhisperModelOption] {
        let fm = FileManager.default
        let searchDirs: [URL] = [
            AppSettings.modelsDirectory,
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library"),
            URL(fileURLWithPath: "/opt/homebrew/share/whisper-cpp")
        ]

        var seenPaths = Set<String>()
        var options: [WhisperModelOption] = []

        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in items {
                let name = url.lastPathComponent
                guard name.hasPrefix("ggml-"), name.hasSuffix(".bin") else { continue }
                // Exclude VAD and tiny test-only fixtures
                if name.contains("silero") || name.hasPrefix("for-tests-") { continue }
                let resolved = url.standardizedFileURL.path
                guard !seenPaths.contains(resolved) else { continue }
                seenPaths.insert(resolved)

                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                guard size > 1_000_000 else { continue }
                options.append(WhisperModelOption(name: name, path: resolved, sizeBytes: size))
            }
        }

        // Prefer large-v3-turbo-q5_0 first, then larger models first
        return options.sorted { lhs, rhs in
            if lhs.name == recommendedFileName { return true }
            if rhs.name == recommendedFileName { return false }
            return lhs.sizeBytes > rhs.sizeBytes
        }
    }

    public static func resolveModelPath(preferred: String) -> String? {
        if !preferred.isEmpty, FileManager.default.fileExists(atPath: preferred) {
            return preferred
        }
        return discoverModels().first?.path
    }
}

/// Manages a local persistent `whisper-server` child process (Metal GPU accelerated) and its HTTP `/inference` client.
public actor WhisperServerManager {
    private var process: Process?
    private var port: UInt16 = 0
    private var loadedModelPath: String?
    private var stderrBuffer: String = ""
    private let session: URLSession
    private let pidLock = NSLock()
    private nonisolated(unsafe) var activeChildPID: Int32 = 0

    public init() {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    private nonisolated func setActiveChildPID(_ pid: Int32) {
        pidLock.withLock {
            activeChildPID = pid
        }
    }

    /// Synchronously terminates the child whisper-server process during app shutdown so no orphan remains.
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

    public func currentModelName() -> String? {
        loadedModelPath.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    public func isRunning(withModel modelPath: String) -> Bool {
        guard let proc = process, proc.isRunning else { return false }
        return loadedModelPath == modelPath && port != 0
    }

    public func start(modelPath: String) async throws -> String {
        if isRunning(withModel: modelPath) {
            return URL(fileURLWithPath: modelPath).lastPathComponent
        }
        stop()

        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw WhisperServerError.modelNotFound(modelPath)
        }
        guard let binaryPath = Self.locateWhisperServerBinary() else {
            throw WhisperServerError.binaryNotFound
        }

        let freePort = Self.findFreeLocalPort()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = [
            "-m", modelPath,
            "--host", "127.0.0.1",
            "--port", String(freePort),
            "-l", "auto",
            "-t", "6",
            "-bs", "1",
            "-bo", "1"
        ]

        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = stdoutPipe

        stderrBuffer = ""
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { await self?.appendStderr(chunk) }
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }

        try proc.run()
        self.process = proc
        self.port = freePort
        self.loadedModelPath = modelPath
        setActiveChildPID(proc.processIdentifier)

        // Wait until HTTP server accepts requests (Metal library warm-up can take a few seconds)
        let deadline = Date().addingTimeInterval(30.0)
        let probeURL = URL(string: "http://127.0.0.1:\(freePort)/")!
        while Date() < deadline {
            if !proc.isRunning {
                let tail = String(stderrBuffer.suffix(300))
                stop()
                throw WhisperServerError.startupTimeout("进程提前退出：\(tail)")
            }
            var req = URLRequest(url: probeURL)
            req.timeoutInterval = 1.0
            if let (_, response) = try? await session.data(for: req),
               let http = response as? HTTPURLResponse,
               (200...499).contains(http.statusCode) {
                return URL(fileURLWithPath: modelPath).lastPathComponent
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }

        let tail = String(stderrBuffer.suffix(300))
        stop()
        throw WhisperServerError.startupTimeout(tail)
    }

    public func stop() {
        if let proc = process {
            if let pipe = proc.standardError as? Pipe {
                pipe.fileHandleForReading.readabilityHandler = nil
            }
            if let pipe = proc.standardOutput as? Pipe {
                pipe.fileHandleForReading.readabilityHandler = nil
            }
            if proc.isRunning {
                proc.terminate()
            }
        }
        process = nil
        port = 0
        loadedModelPath = nil
        setActiveChildPID(0)
    }

    public func transcribe(
        samples: [Float],
        directionMode: TranslationDirectionMode
    ) async throws -> WhisperTranscriptionResult {
        guard let proc = process, proc.isRunning, port != 0 else {
            throw WhisperServerError.serverNotRunning
        }

        let wavData = WavEncoder.encode(samples: samples)
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()

        func appendField(name: String, value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"chunk.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n".data(using: .utf8)!)

        appendField(name: "response_format", value: "verbose_json")
        appendField(name: "language", value: directionMode.whisperLanguageParam)
        appendField(name: "temperature", value: "0.0")
        appendField(name: "temperature_inc", value: "0.2")

        // Encourage Simplified Chinese output only when Chinese is forced; keep neutral for auto so English is not biased.
        if directionMode == .zhToEn {
            appendField(name: "prompt", value: "以下是简体中文语音记录。")
        }

        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        let url = URL(string: "http://127.0.0.1:\(port)/inference")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw WhisperServerError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? ""
            throw WhisperServerError.httpFailure(http.statusCode, errText)
        }

        return try Self.parseVerboseJSON(data)
    }

    public static func parseVerboseJSON(_ data: Data) throws -> WhisperTranscriptionResult {
        struct Segment: Decodable {
            let no_speech_prob: Double?
        }
        struct Payload: Decodable {
            let text: String?
            let language: String?
            let detected_language: String?
            let segments: [Segment]?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let probs = (payload.segments ?? []).compactMap(\.no_speech_prob)
        let avgProb: Double? = probs.isEmpty ? nil : (probs.reduce(0, +) / Double(probs.count))
        return WhisperTranscriptionResult(
            rawText: payload.text ?? "",
            detectedLanguage: payload.detected_language ?? payload.language,
            avgNoSpeechProb: avgProb
        )
    }

    private func appendStderr(_ chunk: String) {
        stderrBuffer.append(chunk)
        if stderrBuffer.count > 4000 {
            stderrBuffer = String(stderrBuffer.suffix(2000))
        }
    }

    public static func locateWhisperServerBinary() -> String? {
        let candidates = [
            "/opt/homebrew/opt/whisper-cpp/bin/whisper-server",
            "/opt/homebrew/bin/whisper-server",
            "/usr/local/opt/whisper-cpp/bin/whisper-server",
            "/usr/local/bin/whisper-server"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func findFreeLocalPort() -> UInt16 {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return 18185 }
        defer { Darwin.close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return 18185 }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(sock, $0, &len)
            }
        }
        guard nameResult == 0 else { return 18185 }
        return UInt16(bigEndian: addr.sin_port)
    }
}
