import Combine
import Foundation

public enum AudioTrackSource: Sendable {
    case microphone
    case systemAudio
}

private final class SegmenterWorker: @unchecked Sendable {
    private let queue: DispatchQueue
    private let segmenter: SpeechSegmenter

    init(label: String, config: SpeechSegmenterConfig) {
        self.queue = DispatchQueue(label: label, qos: .userInteractive)
        self.segmenter = SpeechSegmenter(config: config)
    }

    func updateConfig(_ config: SpeechSegmenterConfig) {
        queue.async {
            self.segmenter.config = config
        }
    }

    func resetSync() {
        queue.sync {
            self.segmenter.reset()
        }
    }

    func flushSync() -> SegmentEvent? {
        queue.sync {
            self.segmenter.flushIfNeeded()
        }
    }

    func processAsync(
        samples: [Float],
        completion: @escaping @Sendable ([SegmentEvent], Float, Bool) -> Void
    ) {
        queue.async {
            let events = self.segmenter.process(samples: samples)
            let level = self.segmenter.smoothedLevel
            let active = self.segmenter.speechActive
            completion(events, level, active)
        }
    }
}

/// Coordinates audio capture, VAD segmentation, local Whisper inference, streaming translation, and topic sessions.
@MainActor
public final class PipelineCoordinator: ObservableObject {
    @Published public var settings: AppSettings
    @Published public var isListening: Bool = false
    @Published public var serverStatus: ServerStatus = .stopped
    @Published public var audioLevel: Float = 0.0
    @Published public var isSpeechActive: Bool = false
    @Published public var liveDraft: LiveDraft?
    @Published public var entries: [TranscriptEntry] = []
    @Published public var inputDevices: [AudioInputDevice] = []
    @Published public var availableModels: [WhisperModelOption] = []
    @Published public var lastError: String?
    @Published public var lastLatencyMs: Int?

    // Topic session management
    @Published public var sessions: [TranslationSessionRecord] = []
    @Published public var activeSessionID: UUID?
    @Published public var summarizingSessionID: UUID?
    @Published public var summaryStreamDraft: String = ""
    @Published public var summaryError: String?

    // Voiceprint enrollment & real-time reply coach
    @Published public var voiceprintProfile: VoiceprintProfile = VoiceprintProfile()
    @Published public var voiceprintStatus: String = "未启动"
    @Published public var isRecordingVoiceprint: Bool = false
    @Published public var voiceprintRecordSec: Double = 0
    @Published public var voiceprintRecordLevel: Float = 0
    @Published public var voiceprintFeedback: String?
    @Published public var activeReplyHint: ReplyHint?
    @Published public var isGeneratingReplyHint: Bool = false

    // Media file batch import progress
    @Published public var isImportingMedia: Bool = false
    @Published public var mediaImportProgress: String = ""
    @Published public var mediaImportError: String?

    public let whisperServer = WhisperServerManager()
    public let translationService = TranslationService()
    public let sessionStore: SessionStore
    public let voiceprintStore: VoiceprintStore
    public let voiceprintWorker = VoiceprintWorkerClient()

    private let deviceManager = AudioDeviceManager()
    private let captureEngine = AudioCaptureEngine()
    private let systemCaptureEngine = SystemAudioCaptureEngine()
    private let enrollmentCapture = AudioCaptureEngine()
    private let enrollmentBuffer = VoiceprintSampleBuffer()
    private let segmenterWorker: SegmenterWorker
    private let systemSegmenterWorker: SegmenterWorker
    private let otherSpeakerTracker = SessionOtherVoiceprintTracker()
    private let echoFilter = CrossTrackEchoFilter()
    private var recentEntryEmbeddings: [UUID: [Float]] = [:]

    private var partialTask: Task<Void, Never>?
    internal var coachTask: Task<Void, Never>?
    private var lastPartialSourceByGen: [Int: String] = [:]
    private var lastPartialTranslationByGen: [Int: String] = [:]
    private var lastPartialEngineByGen: [Int: String] = [:]
    private var finalizedGenerations = Set<Int>()
    private var levelUpdateCounter: Int = 0
    private var micLevel: Float = 0
    private var systemLevel: Float = 0

    public var activeSession: TranslationSessionRecord? {
        guard let id = activeSessionID else { return nil }
        return sessions.first(where: { $0.id == id })
    }

    public init(
        sessionStore: SessionStore = SessionStore(),
        voiceprintStore: VoiceprintStore = VoiceprintStore()
    ) {
        let loaded = AppSettings.load()
        self.settings = loaded
        self.sessionStore = sessionStore
        self.voiceprintStore = voiceprintStore
        self.voiceprintProfile = voiceprintStore.load()
        let segCfg = SpeechSegmenterConfig(
            vadThreshold: loaded.vadThreshold,
            silenceTimeoutSec: loaded.silenceTimeoutSec,
            partialIntervalSec: loaded.partialIntervalSec,
            maxSegmentSec: loaded.maxSegmentSec
        )
        self.segmenterWorker = SegmenterWorker(label: "com.zmtranslate.audio-mic", config: segCfg)
        self.systemSegmenterWorker = SegmenterWorker(label: "com.zmtranslate.audio-sys", config: segCfg)
        loadSessionsFromDisk()
        refreshDevices()
        refreshModels()
        deviceManager.startObserving { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshDevices()
            }
        }
    }

    // MARK: - Session Management

    public func loadSessionsFromDisk() {
        sessions = sessionStore.loadAll()
        if let first = sessions.first, activeSessionID == nil {
            activeSessionID = first.id
            entries = first.entries
        }
    }

    @discardableResult
    public func createSession(title: String, referenceContext: String = "") -> TranslationSessionRecord {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmed.isEmpty ? TranslationSessionRecord.defaultTitle() : trimmed
        let record = TranslationSessionRecord(
            title: finalTitle,
            referenceContext: referenceContext.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        sessions.insert(record, at: 0)
        activeSessionID = record.id
        entries = []
        liveDraft = nil
        otherSpeakerTracker.reset()
        echoFilter.reset()
        recentEntryEmbeddings.removeAll()
        persistSession(record)
        return record
    }

    public func selectSession(id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if activeSessionID != session.id {
            otherSpeakerTracker.reset()
            echoFilter.reset()
            recentEntryEmbeddings.removeAll()
        }
        activeSessionID = session.id
        entries = session.entries
        liveDraft = nil
    }

    public func startRecordingNewSession(title: String, referenceContext: String = "") async {
        _ = createSession(title: title, referenceContext: referenceContext)
        await startListening()
    }

    public func startRecordingExistingSession(id: UUID) async {
        selectSession(id: id)
        await startListening()
    }

    public func updateSessionReferenceContext(id: UUID, text: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].referenceContext = text
        sessions[idx].updatedAt = Date()
        persistSession(sessions[idx])
    }

    public func renameSession(id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].title = trimmed
        sessions[idx].updatedAt = Date()
        persistSession(sessions[idx])
        sortSessions()
    }

    public func deleteSession(id: UUID) {
        if isListening && activeSessionID == id {
            stopListening()
        }
        try? sessionStore.delete(id: id)
        sessions.removeAll { $0.id == id }
        if activeSessionID == id {
            if let next = sessions.first {
                activeSessionID = next.id
                entries = next.entries
            } else {
                activeSessionID = nil
                entries = []
            }
            liveDraft = nil
        }
    }

    public func summarizeSession(id: UUID) async {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        let snapshot = sessions[idx]
        summaryError = nil
        summarizingSessionID = id
        summaryStreamDraft = ""

        do {
            let result = try await translationService.summarizeSession(
                snapshot,
                settings: settings,
                onPartial: { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self, self.summarizingSessionID == id else { return }
                        self.summaryStreamDraft = partial
                    }
                }
            )
            if let currentIdx = sessions.firstIndex(where: { $0.id == id }) {
                sessions[currentIdx].summaryMarkdown = result
                sessions[currentIdx].summaryUpdatedAt = Date()
                sessions[currentIdx].updatedAt = Date()
                persistSession(sessions[currentIdx])
                sortSessions()
            }
        } catch {
            summaryError = error.localizedDescription
        }
        summarizingSessionID = nil
        summaryStreamDraft = ""
    }

    public func exportSession(id: UUID, scope: SessionExportScope, asMarkdown: Bool) -> String {
        if let session = sessions.first(where: { $0.id == id }) {
            return SessionStore.formatExport(session: session, scope: scope, asMarkdown: asMarkdown)
        }
        return exportText(asMarkdown: asMarkdown)
    }

    // MARK: - Devices, Models & Settings

    public func refreshDevices() {
        inputDevices = AudioDeviceManager.listInputDevices()
        if !settings.selectedDeviceUID.isEmpty,
           !inputDevices.contains(where: { $0.uid == settings.selectedDeviceUID }) {
            settings.selectedDeviceUID = ""
        }
    }

    public func refreshModels() {
        availableModels = WhisperModelCatalog.discoverModels()
        if settings.whisperModelPath.isEmpty || !FileManager.default.fileExists(atPath: settings.whisperModelPath) {
            if let first = availableModels.first {
                settings.whisperModelPath = first.path
            }
        }
    }

    public func saveSettings() {
        settings.save()
        let updatedConfig = SpeechSegmenterConfig(
            vadThreshold: settings.vadThreshold,
            silenceTimeoutSec: settings.silenceTimeoutSec,
            partialIntervalSec: settings.partialIntervalSec,
            maxSegmentSec: settings.maxSegmentSec
        )
        segmenterWorker.updateConfig(updatedConfig)
        systemSegmenterWorker.updateConfig(updatedConfig)
    }

    public func warmUpServerIfPossible() {
        refreshModels()
        guard let modelPath = WhisperModelCatalog.resolveModelPath(preferred: settings.whisperModelPath) else {
            serverStatus = .error("未找到 Whisper 模型，请在设置中选择或下载模型")
            return
        }
        settings.whisperModelPath = modelPath
        Task {
            await ensureServerStarted(modelPath: modelPath)
        }
        Task {
            await warmUpVoiceprintWorker()
        }
    }

    public func warmUpVoiceprintWorker() async {
        do {
            try await voiceprintWorker.ensureStarted()
            voiceprintStatus = voiceprintProfile.isEnrolled
                ? "已就绪（\(voiceprintProfile.samples.count) 段声纹）"
                : "引擎就绪（尚未录入声纹）"
        } catch {
            voiceprintStatus = "不可用：\(error.localizedDescription)"
        }
    }

    // MARK: - Voiceprint Enrollment & Live Verification

    public func startVoiceprintRecording() async {
        guard !isRecordingVoiceprint else { return }
        voiceprintFeedback = nil

        if isListening {
            stopListening()
        }
        let granted = await AudioCaptureEngine.requestMicrophonePermission()
        guard granted else {
            voiceprintFeedback = AudioCaptureError.permissionDenied.localizedDescription
            return
        }

        enrollmentBuffer.reset()
        voiceprintRecordSec = 0
        voiceprintRecordLevel = 0

        let buffer = enrollmentBuffer
        do {
            try enrollmentCapture.start(deviceUID: settings.selectedDeviceUID) { [weak self] samples in
                let (sec, level) = buffer.append(samples)
                Task { @MainActor [weak self] in
                    guard let self, self.isRecordingVoiceprint else { return }
                    self.voiceprintRecordSec = sec
                    self.voiceprintRecordLevel = level
                }
            }
            isRecordingVoiceprint = true
        } catch {
            voiceprintFeedback = error.localizedDescription
        }
    }

    public func stopVoiceprintRecordingAndEnroll(label: String) async {
        guard isRecordingVoiceprint else { return }
        enrollmentCapture.stop()
        isRecordingVoiceprint = false
        voiceprintRecordLevel = 0

        let captured = enrollmentBuffer.takeAll()
        let durationSec = Double(captured.count) / 16_000.0
        guard durationSec >= 1.5 else {
            voiceprintFeedback = "录音太短（\(String(format: "%.1f", durationSec)) 秒），请至少朗读 2-5 秒。"
            return
        }

        do {
            let emb = try await voiceprintWorker.extractEmbedding(samples: captured)
            let sample = VoiceprintSample(label: label, durationSec: durationSec, embedding: emb)
            voiceprintProfile.samples.append(sample)
            try voiceprintStore.save(voiceprintProfile)
            voiceprintStatus = "已就绪（\(voiceprintProfile.samples.count) 段声纹）"
            voiceprintFeedback = "已录入「\(label)」（\(String(format: "%.1f", durationSec)) 秒）"
        } catch {
            voiceprintFeedback = "声纹录入失败：\(error.localizedDescription)"
        }
    }

    public func stopVoiceprintRecordingAndVerify() async {
        guard isRecordingVoiceprint else { return }
        enrollmentCapture.stop()
        isRecordingVoiceprint = false
        voiceprintRecordLevel = 0

        let captured = enrollmentBuffer.takeAll()
        guard captured.count >= 16_000 else {
            voiceprintFeedback = "验证录音太短，请说一句完整的话（至少 1 秒）。"
            return
        }
        guard voiceprintProfile.isEnrolled else {
            voiceprintFeedback = "请先录入至少 1 段声纹样本。"
            return
        }

        do {
            let emb = try await voiceprintWorker.extractEmbedding(samples: captured)
            let verdict = voiceprintProfile.classify(embedding: emb, threshold: settings.voiceprintThreshold)
            let scoreStr = verdict.score.map { String(format: "%.2f", $0) } ?? "--"
            let label = verdict.immediateSpeaker == .me ? "识别为「我」✓" : "识别为「对方」"
            voiceprintFeedback = "验证结果：相似度 \(scoreStr) → \(label)"
        } catch {
            voiceprintFeedback = "验证失败：\(error.localizedDescription)"
        }
    }

    public func cancelVoiceprintRecording() {
        enrollmentCapture.stop()
        isRecordingVoiceprint = false
        voiceprintRecordLevel = 0
        _ = enrollmentBuffer.takeAll()
    }

    public func deleteVoiceprintSample(id: UUID) {
        voiceprintProfile.samples.removeAll { $0.id == id }
        try? voiceprintStore.save(voiceprintProfile)
        voiceprintStatus = voiceprintProfile.isEnrolled
            ? "已就绪（\(voiceprintProfile.samples.count) 段声纹）"
            : "引擎就绪（尚未录入声纹）"
    }

    public func clearVoiceprintProfile() {
        voiceprintProfile.samples.removeAll()
        try? voiceprintStore.save(voiceprintProfile)
        voiceprintStatus = "引擎就绪（尚未录入声纹）"
        voiceprintFeedback = "已清空全部声纹样本"
    }

    // MARK: - Speaker Toggle & Manual Reply Hint

    public func toggleEntrySpeaker(entryID: UUID) {
        guard let entryIdx = entries.firstIndex(where: { $0.id == entryID }) else { return }
        let updatedRole = entries[entryIdx].speaker.toggled
        entries[entryIdx].speaker = updatedRole
        if updatedRole == .other, let emb = recentEntryEmbeddings[entryID] {
            otherSpeakerTracker.addSample(emb)
        }
        if let sid = activeSessionID, let sIdx = sessions.firstIndex(where: { $0.id == sid }),
           let mIdx = sessions[sIdx].entries.firstIndex(where: { $0.id == entryID }) {
            sessions[sIdx].entries[mIdx].speaker = updatedRole
            persistSession(sessions[sIdx])
        }
    }

    public func requestReplyHint(for entryID: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == entryID }) else { return }
        let entry = entries[idx]
        let prior = Array(entries.prefix(idx))
        runCoachAnalysis(
            for: entry,
            priorEntries: prior,
            verdict: .confidentOther(entry.voiceprintScore ?? 0),
            forceReplyHint: true
        )
    }

    public func dismissReplyHint() {
        activeReplyHint = nil
    }

    public func switchModel(to modelPath: String) {
        settings.whisperModelPath = modelPath
        saveSettings()
        Task {
            await ensureServerStarted(modelPath: modelPath)
        }
    }

    public func selectInputDevice(uid: String) {
        settings.selectedDeviceUID = uid
        saveSettings()
        if isListening {
            Task { await restartAudioSourcesOnly() }
        }
    }

    public func selectAudioSourceMode(_ mode: AudioSourceMode) {
        settings.audioSourceMode = mode
        saveSettings()
        if isListening {
            Task { await restartAudioSourcesOnly() }
        }
    }

    public func toggleListening() {
        if isListening {
            stopListening()
        } else {
            Task {
                await startListening()
            }
        }
    }

    public func startListening() async {
        guard !isListening else { return }
        lastError = nil

        if activeSessionID == nil {
            _ = createSession(title: TranslationSessionRecord.defaultTitle())
        }

        let sourceMode = settings.audioSourceMode
        if sourceMode == .micOnly || sourceMode == .micAndSystem {
            let granted = await AudioCaptureEngine.requestMicrophonePermission()
            guard granted else {
                lastError = AudioCaptureError.permissionDenied.localizedDescription
                return
            }
        }

        refreshModels()
        guard let modelPath = WhisperModelCatalog.resolveModelPath(preferred: settings.whisperModelPath) else {
            lastError = "未找到可用的本地 Whisper 模型文件。"
            serverStatus = .error("缺少模型")
            return
        }

        let ready = await ensureServerStarted(modelPath: modelPath)
        guard ready else { return }

        segmenterWorker.resetSync()
        systemSegmenterWorker.resetSync()
        lastPartialSourceByGen.removeAll()
        lastPartialTranslationByGen.removeAll()
        lastPartialEngineByGen.removeAll()
        finalizedGenerations.removeAll()
        micLevel = 0
        systemLevel = 0

        do {
            try await startConfiguredAudioSources()
            isListening = true
        } catch {
            captureEngine.stop()
            await systemCaptureEngine.stop()
            lastError = error.localizedDescription
            isListening = false
        }
    }

    public func stopListening() {
        captureEngine.stop()
        systemCaptureEngine.stopDetached()
        isListening = false
        isSpeechActive = false
        audioLevel = 0
        micLevel = 0
        systemLevel = 0

        let flushedMic = segmenterWorker.flushSync()
        let flushedSys = systemSegmenterWorker.flushSync()
        if let event = flushedMic {
            handleSegmentEvent(event, source: .microphone)
        }
        if let event = flushedSys {
            handleSegmentEvent(event, source: .systemAudio)
        }
        if flushedMic == nil && flushedSys == nil {
            partialTask?.cancel()
            liveDraft = nil
        }
    }

    public func clearCurrentSessionEntries() {
        entries.removeAll()
        liveDraft = nil
        lastError = nil
        if let id = activeSessionID, let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].entries.removeAll()
            sessions[idx].updatedAt = Date()
            persistSession(sessions[idx])
        }
    }

    public func exportText(asMarkdown: Bool) -> String {
        if let active = activeSession {
            return SessionStore.formatExport(session: active, scope: .summaryAndTranscript, asMarkdown: asMarkdown)
        }
        let temp = TranslationSessionRecord(title: "ZMTranslate 实时翻译记录", entries: entries)
        return SessionStore.formatExport(session: temp, scope: .transcriptOnly, asMarkdown: asMarkdown)
    }

    public func testTranslationEngine() async -> Result<String, Error> {
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let res = try await translationService.translate(
                text: "你好，实时语音翻译已经连接成功。",
                from: .zh,
                to: .en,
                settings: settings
            )
            let ms = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
            return .success("[\(res.engineLabel) · \(ms)ms] \(res.translatedText)")
        } catch {
            return .failure(error)
        }
    }

    public func shutdown() {
        captureEngine.stop()
        systemCaptureEngine.stopDetached()
        enrollmentCapture.stop()
        partialTask?.cancel()
        coachTask?.cancel()
        deviceManager.stopObserving()
        whisperServer.terminateProcessSync()
        voiceprintWorker.terminateProcessSync()
    }

    // MARK: - Private Pipeline Helpers

    internal func persistSession(_ session: TranslationSessionRecord) {
        try? sessionStore.save(session)
    }

    internal func sortSessions() {
        sessions.sort { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    internal func ensureServerStarted(modelPath: String) async -> Bool {
        if await whisperServer.isRunning(withModel: modelPath) {
            let name = URL(fileURLWithPath: modelPath).lastPathComponent
            serverStatus = .ready(modelName: name)
            return true
        }
        let name = URL(fileURLWithPath: modelPath).lastPathComponent
        serverStatus = .starting("正在加载 \(name)（Metal GPU）…")
        do {
            let loadedName = try await whisperServer.start(modelPath: modelPath)
            serverStatus = .ready(modelName: loadedName)
            return true
        } catch {
            let msg = error.localizedDescription
            serverStatus = .error(msg)
            lastError = msg
            return false
        }
    }

    private func appendEntryToActiveSession(_ entry: TranscriptEntry) {
        entries.append(entry)
        if let id = activeSessionID, let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].entries.append(entry)
            sessions[idx].updatedAt = Date()
            persistSession(sessions[idx])
            sortSessions()
        }
    }

    private func startConfiguredAudioSources() async throws {
        let mode = settings.audioSourceMode
        if mode == .micOnly || mode == .micAndSystem {
            try startMicrophoneCapture()
        }
        if mode == .micAndSystem || mode == .systemOnly {
            try await startSystemAudioCapture()
        }
    }

    private func startMicrophoneCapture() throws {
        let uid = settings.selectedDeviceUID
        let worker = segmenterWorker
        try captureEngine.start(deviceUID: uid) { [weak self] samples in
            guard let coordinator = self else { return }
            worker.processAsync(samples: samples) { events, level, active in
                Task { @MainActor in
                    guard coordinator.isListening else { return }
                    coordinator.micLevel = level
                    coordinator.levelUpdateCounter &+= 1
                    if coordinator.levelUpdateCounter % 2 == 0 || !events.isEmpty {
                        coordinator.audioLevel = max(coordinator.micLevel, coordinator.systemLevel)
                        coordinator.isSpeechActive = active
                    }
                    for event in events {
                        coordinator.handleSegmentEvent(event, source: .microphone)
                    }
                }
            }
        }
    }

    private func startSystemAudioCapture() async throws {
        let worker = systemSegmenterWorker
        try await systemCaptureEngine.start { [weak self] samples in
            guard let coordinator = self else { return }
            worker.processAsync(samples: samples) { events, level, active in
                Task { @MainActor in
                    guard coordinator.isListening else { return }
                    coordinator.systemLevel = level
                    coordinator.levelUpdateCounter &+= 1
                    if coordinator.levelUpdateCounter % 2 == 0 || !events.isEmpty {
                        coordinator.audioLevel = max(coordinator.micLevel, coordinator.systemLevel)
                        coordinator.isSpeechActive = active
                    }
                    for event in events {
                        coordinator.handleSegmentEvent(event, source: .systemAudio)
                    }
                }
            }
        }
    }

    private func restartAudioSourcesOnly() async {
        captureEngine.stop()
        await systemCaptureEngine.stop()
        segmenterWorker.resetSync()
        systemSegmenterWorker.resetSync()
        micLevel = 0
        systemLevel = 0
        do {
            try await startConfiguredAudioSources()
            lastError = nil
        } catch {
            captureEngine.stop()
            await systemCaptureEngine.stop()
            lastError = error.localizedDescription
            isListening = false
        }
    }

    /// Namespaces generation IDs across mic (even/low) and system audio (+1_000_000) so dual tracks never collide.
    private func scopedGeneration(_ rawGen: Int, source: AudioTrackSource) -> Int {
        source == .microphone ? rawGen : (1_000_000 + rawGen)
    }

    private func handleSegmentEvent(_ event: SegmentEvent, source: AudioTrackSource) {
        switch event {
        case .speechStarted:
            isSpeechActive = true

        case .partial(let samples, let rawGen):
            let generation = scopedGeneration(rawGen, source: source)
            if let existing = partialTask, !existing.isCancelled {
                return
            }
            let currentSettings = settings
            let recentCtx = recentContextPairs()
            partialTask = Task { [weak self] in
                defer {
                    Task { @MainActor [weak self] in
                        self?.partialTask = nil
                    }
                }
                await self?.processPartial(
                    samples: samples,
                    generation: generation,
                    settings: currentSettings,
                    recentContext: recentCtx
                )
            }

        case .final(let samples, let rawGen):
            let generation = scopedGeneration(rawGen, source: source)
            isSpeechActive = false
            partialTask?.cancel()
            partialTask = nil
            let currentSettings = settings
            let recentCtx = recentContextPairs()
            Task { [weak self] in
                await self?.processFinal(
                    samples: samples,
                    generation: generation,
                    source: source,
                    settings: currentSettings,
                    recentContext: recentCtx
                )
            }
        }
    }

    private func processPartial(
        samples: [Float],
        generation: Int,
        settings: AppSettings,
        recentContext: [(source: String, target: String)]
    ) async {
        do {
            let transcription = try await whisperServer.transcribe(
                samples: samples,
                directionMode: .auto
            )
            if Task.isCancelled || finalizedGenerations.contains(generation) { return }

            let cleaned = LanguageDetector.cleanTranscript(transcription.rawText)
            guard !LanguageDetector.isLikelyHallucination(cleaned, avgNoSpeechProb: transcription.avgNoSpeechProb) else {
                return
            }

            let direction = LanguageDetector.resolveDirection(
                text: cleaned,
                whisperLanguage: transcription.detectedLanguage,
                mode: .auto
            )

            // Skip translation when current policy records this language without translating
            if !settings.translationPolicy.shouldTranslate(detectedSource: direction.source) {
                lastPartialSourceByGen[generation] = cleaned
                liveDraft = LiveDraft(
                    generation: generation,
                    sourceLanguage: direction.source,
                    targetLanguage: direction.target,
                    sourceText: cleaned,
                    translatedText: "",
                    isTranslating: false,
                    translationEnabled: false
                )
                return
            }

            if lastPartialSourceByGen[generation] == cleaned,
               let cached = lastPartialTranslationByGen[generation] {
                liveDraft = LiveDraft(
                    generation: generation,
                    sourceLanguage: direction.source,
                    targetLanguage: direction.target,
                    sourceText: cleaned,
                    translatedText: cached,
                    isTranslating: false,
                    translationEnabled: true
                )
                return
            }

            lastPartialSourceByGen[generation] = cleaned
            liveDraft = LiveDraft(
                generation: generation,
                sourceLanguage: direction.source,
                targetLanguage: direction.target,
                sourceText: cleaned,
                translatedText: lastPartialTranslationByGen[generation] ?? "",
                isTranslating: true,
                translationEnabled: true
            )

            let translation = try await translationService.translate(
                text: cleaned,
                from: direction.source,
                to: direction.target,
                settings: settings,
                recentContext: recentContext,
                sessionReferenceContext: activeSession?.referenceContext ?? "",
                onPartial: { [weak self] streamed in
                    Task { @MainActor [weak self] in
                        guard let self, !self.finalizedGenerations.contains(generation) else { return }
                        self.liveDraft = LiveDraft(
                            generation: generation,
                            sourceLanguage: direction.source,
                            targetLanguage: direction.target,
                            sourceText: cleaned,
                            translatedText: streamed,
                            isTranslating: true,
                            translationEnabled: true
                        )
                    }
                }
            )
            if Task.isCancelled || finalizedGenerations.contains(generation) { return }

            lastPartialTranslationByGen[generation] = translation.translatedText
            lastPartialEngineByGen[generation] = translation.engineLabel
            liveDraft = LiveDraft(
                generation: generation,
                sourceLanguage: direction.source,
                targetLanguage: direction.target,
                sourceText: cleaned,
                translatedText: translation.translatedText,
                isTranslating: false,
                translationEnabled: true
            )
        } catch {
            // Partial errors are non-fatal; finalization retries cleanly
        }
    }

    private func processFinal(
        samples: [Float],
        generation: Int,
        source: AudioTrackSource,
        settings: AppSettings,
        recentContext: [(source: String, target: String)]
    ) async {
        let startTime = CFAbsoluteTimeGetCurrent()
        finalizedGenerations.insert(generation)
        let cachedSource = lastPartialSourceByGen[generation]
        let cachedTranslation = lastPartialTranslationByGen[generation]
        let cachedEngine = lastPartialEngineByGen[generation]

        defer {
            lastPartialSourceByGen.removeValue(forKey: generation)
            lastPartialTranslationByGen.removeValue(forKey: generation)
            lastPartialEngineByGen.removeValue(forKey: generation)
            if liveDraft?.generation == generation {
                liveDraft = nil
            }
        }

        do {
            // Dual-track / system-only gives deterministic physical speaker identity;
            // mic-only uses 3D-Speaker CAM++ voiceprint + adaptive other-speaker prototype concurrently (~25ms).
            // In dual-track mode, also extract mic voiceprint when enrolled so CrossTrackEchoFilter can distinguish
            // laptop speaker leakage from intentional user repetition.
            let physicalSpeaker: SpeakerRole?
            switch (settings.audioSourceMode, source) {
            case (.micAndSystem, .microphone):
                physicalSpeaker = .me
            case (.micAndSystem, .systemAudio), (.systemOnly, .systemAudio):
                physicalSpeaker = .other
            default:
                physicalSpeaker = nil
            }

            let needEmbeddingForMicOnly = physicalSpeaker == nil && settings.enableSpeakerAndCoach && voiceprintProfile.isEnrolled
            let needEmbeddingForDualEcho = settings.audioSourceMode == .micAndSystem && source == .microphone && voiceprintProfile.isEnrolled
            let embTask: Task<[Float]?, Never>? = (needEmbeddingForMicOnly || needEmbeddingForDualEcho)
                ? Task { [voiceprintWorker] in
                    try? await voiceprintWorker.extractEmbedding(samples: samples)
                }
                : nil

            let transcription = try await whisperServer.transcribe(
                samples: samples,
                directionMode: .auto
            )
            let cleaned = LanguageDetector.cleanTranscript(transcription.rawText)
            guard !LanguageDetector.isLikelyHallucination(cleaned, avgNoSpeechProb: transcription.avgNoSpeechProb) else {
                embTask?.cancel()
                return
            }

            // Dual-track acoustic echo deduplication (prevents speakerphone audio leaking into mic as a duplicate)
            if settings.audioSourceMode == .micAndSystem {
                if source == .systemAudio {
                    echoFilter.recordSystemUtterance(cleaned)
                } else if source == .microphone {
                    let micEmb = await embTask?.value
                    let micVPScore = micEmb.flatMap { voiceprintProfile.similarity(to: $0) }
                    if echoFilter.isLikelyLeakedEcho(
                        micText: cleaned,
                        micVoiceprintScore: micVPScore,
                        voiceprintThreshold: settings.voiceprintThreshold
                    ) {
                        return
                    }
                }
            }

            let direction = LanguageDetector.resolveDirection(
                text: cleaned,
                whisperLanguage: transcription.detectedLanguage,
                mode: .auto
            )

            let translation: TranslationResult
            if !settings.translationPolicy.shouldTranslate(detectedSource: direction.source) {
                translation = TranslationResult(translatedText: "", engineLabel: "仅记录")
            } else if let prevSource = cachedSource,
                      prevSource == cleaned,
                      let prevTarget = cachedTranslation,
                      !prevTarget.isEmpty {
                // Fast path: reuse already-translated partial when text didn't change
                translation = TranslationResult(
                    translatedText: prevTarget,
                    engineLabel: cachedEngine ?? settings.engineKind.shortName
                )
            } else {
                liveDraft = LiveDraft(
                    generation: generation,
                    sourceLanguage: direction.source,
                    targetLanguage: direction.target,
                    sourceText: cleaned,
                    translatedText: cachedTranslation ?? "",
                    isTranslating: true,
                    translationEnabled: true
                )

                translation = try await translationService.translate(
                    text: cleaned,
                    from: direction.source,
                    to: direction.target,
                    settings: settings,
                    recentContext: recentContext,
                    sessionReferenceContext: activeSession?.referenceContext ?? "",
                    onPartial: { [weak self] streamed in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.liveDraft = LiveDraft(
                                generation: generation,
                                sourceLanguage: direction.source,
                                targetLanguage: direction.target,
                                sourceText: cleaned,
                                translatedText: streamed,
                                isTranslating: true,
                                translationEnabled: true
                            )
                        }
                    }
                )
            }

            let extractedEmbedding: [Float]? = if let embTask { await embTask.value } else { nil }
            let verdict: VoiceprintVerdict
            if let fixed = physicalSpeaker {
                verdict = fixed == .me ? .confidentMe(1.0) : .confidentOther(0.0)
            } else if let emb = extractedEmbedding {
                let otherSim = otherSpeakerTracker.similarity(to: emb)
                let computed = voiceprintProfile.classify(
                    embedding: emb,
                    threshold: settings.voiceprintThreshold,
                    otherSpeakerScore: otherSim
                )
                verdict = computed
                // Auto-bootstrap the session's "other speaker" prototype from clear non-user speech (>= 1.2s)
                if let meScore = computed.score,
                   meScore < min(0.22, settings.voiceprintThreshold - 0.14),
                   samples.count >= 19_200 {
                    otherSpeakerTracker.addSample(emb)
                }
            } else {
                verdict = .unenrolled
            }
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTime) * 1000).rounded())
            lastLatencyMs = elapsedMs
            lastError = nil

            let priorEntries = entries
            let entry = TranscriptEntry(
                sourceLanguage: direction.source,
                targetLanguage: direction.target,
                sourceText: cleaned,
                translatedText: translation.translatedText,
                engineLabel: translation.engineLabel,
                latencyMs: elapsedMs,
                speaker: physicalSpeaker ?? verdict.immediateSpeaker,
                voiceprintScore: physicalSpeaker == nil ? verdict.score : nil
            )
            if let emb = extractedEmbedding {
                recentEntryEmbeddings[entry.id] = emb
                if recentEntryEmbeddings.count > 30, let oldest = entries.first?.id {
                    recentEntryEmbeddings.removeValue(forKey: oldest)
                }
            }
            appendEntryToActiveSession(entry)

            if settings.enableSpeakerAndCoach {
                // Skip unnecessary LLM coach call when speaker is confirmed "me"
                if case .confidentMe = verdict {
                    activeReplyHint = nil
                } else {
                    runCoachAnalysis(for: entry, priorEntries: priorEntries, verdict: verdict, forceReplyHint: false)
                }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func runCoachAnalysis(
        for entry: TranscriptEntry,
        priorEntries: [TranscriptEntry],
        verdict: VoiceprintVerdict,
        forceReplyHint: Bool
    ) {
        coachTask?.cancel()
        let currentSettings = settings
        let sessionTitle = activeSession?.title ?? "实时对话"
        let sessionRefContext = activeSession?.referenceContext ?? ""
        if forceReplyHint {
            isGeneratingReplyHint = true
        }

        coachTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    self?.isGeneratingReplyHint = false
                }
            }
            do {
                let analysis = try await self.translationService.analyzeUtteranceForSpeakerAndReply(
                    sessionTitle: sessionTitle,
                    sessionReferenceContext: sessionRefContext,
                    recentEntries: priorEntries,
                    currentEntry: entry,
                    voiceprintVerdict: verdict,
                    forceReplyHint: forceReplyHint,
                    settings: currentSettings
                )
                if Task.isCancelled { return }

                // Update speaker tag when voiceprint wasn't already a strong biometric certainty
                if !forceReplyHint && (!verdict.isStrongBiometricDecision || entry.speaker == .unknown) {
                    self.updateEntrySpeaker(entryID: entry.id, speaker: analysis.speaker)
                }

                if analysis.needsReplyHint && (forceReplyHint || analysis.speaker == .other) {
                    self.activeReplyHint = ReplyHint(
                        entryID: entry.id,
                        questionIntent: analysis.questionIntent,
                        suggestions: analysis.suggestions
                    )
                } else if !forceReplyHint && analysis.speaker == .me {
                    self.activeReplyHint = nil
                }
            } catch {
                if forceReplyHint {
                    self.lastError = "生成回答提示失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func updateEntrySpeaker(entryID: UUID, speaker: SpeakerRole) {
        guard speaker != .unknown else { return }
        if let idx = entries.firstIndex(where: { $0.id == entryID }) {
            entries[idx].speaker = speaker
        }
        if let sid = activeSessionID,
           let sIdx = sessions.firstIndex(where: { $0.id == sid }),
           let mIdx = sessions[sIdx].entries.firstIndex(where: { $0.id == entryID }) {
            sessions[sIdx].entries[mIdx].speaker = speaker
            persistSession(sessions[sIdx])
        }
    }

    private func recentContextPairs() -> [(source: String, target: String)] {
        entries.suffix(2).map { ($0.sourceText, $0.translatedText) }
    }
}
