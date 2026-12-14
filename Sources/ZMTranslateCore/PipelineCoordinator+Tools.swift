import Foundation

extension PipelineCoordinator {
    // MARK: - Enhanced Reply Coach (Tone Shift & Free-Form Chinese Idea -> Spoken English)

    public func regenerateReplyHint(tone: ReplyToneStyle) {
        let targetEntry = activeReplyHint.flatMap { hint in
            entries.first(where: { $0.id == hint.entryID })
        } ?? entries.last(where: { $0.speaker != .me }) ?? entries.last

        runCustomReplyCoach(targetEntry: targetEntry, tone: tone, userIdea: nil)
    }

    public func generateReplyFromUserIdea(_ idea: String) {
        let trimmed = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetEntry = activeReplyHint.flatMap { hint in
            entries.first(where: { $0.id == hint.entryID })
        } ?? entries.last(where: { $0.speaker != .me })

        runCustomReplyCoach(targetEntry: targetEntry, tone: nil, userIdea: trimmed)
    }

    private func runCustomReplyCoach(
        targetEntry: TranscriptEntry?,
        tone: ReplyToneStyle?,
        userIdea: String?
    ) {
        coachTask?.cancel()
        isGeneratingReplyHint = true
        let currentSettings = settings
        let sessionTitle = activeSession?.title ?? "实时对话"
        let sessionRef = activeSession?.referenceContext ?? ""
        let recent = entries
        let anchorID = targetEntry?.id ?? activeReplyHint?.entryID ?? UUID()

        coachTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    self?.isGeneratingReplyHint = false
                }
            }
            do {
                let analysis = try await self.translationService.generateCustomReplyHint(
                    sessionTitle: sessionTitle,
                    sessionReferenceContext: sessionRef,
                    recentEntries: recent,
                    targetEntry: targetEntry,
                    tone: tone,
                    userIdea: userIdea,
                    settings: currentSettings
                )
                if Task.isCancelled { return }
                self.activeReplyHint = ReplyHint(
                    entryID: anchorID,
                    questionIntent: analysis.questionIntent,
                    suggestions: analysis.suggestions
                )
            } catch {
                self.lastError = "生成回答提示失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Batch Audio / Video Media Import into a Topic Session

    @discardableResult
    public func importMediaFile(url: URL) async -> UUID? {
        guard !isImportingMedia else { return nil }
        isImportingMedia = true
        mediaImportError = nil
        mediaImportProgress = "正在解码音视频文件…"
        defer {
            isImportingMedia = false
            mediaImportProgress = ""
        }

        refreshModels()
        guard let modelPath = WhisperModelCatalog.resolveModelPath(preferred: settings.whisperModelPath) else {
            mediaImportError = "未找到本地 Whisper 模型，无法转写文件。"
            return nil
        }
        guard await ensureServerStarted(modelPath: modelPath) else {
            mediaImportError = "本地 Whisper 服务启动失败。"
            return nil
        }

        let currentSettings = settings
        let vpProfile = voiceprintProfile

        do {
            // Run ffmpeg decode + VAD segmentation off the MainActor
            let segments: [[Float]] = try await Task.detached(priority: .userInitiated) {
                let pcm = try MediaFileTranscriber.decodeTo16kMonoPCM(fileURL: url)
                let segs = MediaFileTranscriber.segmentPCM(pcm, vadThreshold: currentSettings.vadThreshold)
                guard !segs.isEmpty else {
                    throw MediaImportError.noSpeechDetected
                }
                return segs
            }.value

            let baseName = url.deletingPathExtension().lastPathComponent
            let session = createSession(title: baseName.isEmpty ? TranslationSessionRecord.defaultTitle() : baseName)
            var recentCtx: [(source: String, target: String)] = []

            for (idx, segSamples) in segments.enumerated() {
                mediaImportProgress = "正在转写第 \(idx + 1) / \(segments.count) 段…"
                let t0 = CFAbsoluteTimeGetCurrent()

                let vpTask: Task<VoiceprintVerdict, Never>? = (currentSettings.enableSpeakerAndCoach && vpProfile.isEnrolled)
                    ? Task { [voiceprintWorker] in
                        guard let emb = try? await voiceprintWorker.extractEmbedding(samples: segSamples) else {
                            return .unenrolled
                        }
                        return vpProfile.classify(embedding: emb, threshold: currentSettings.voiceprintThreshold)
                    }
                    : nil

                let transcription = try await whisperServer.transcribe(samples: segSamples, directionMode: .auto)
                let cleaned = LanguageDetector.cleanTranscript(transcription.rawText)
                guard !LanguageDetector.isLikelyHallucination(cleaned, avgNoSpeechProb: transcription.avgNoSpeechProb) else {
                    vpTask?.cancel()
                    continue
                }

                let direction = LanguageDetector.resolveDirection(
                    text: cleaned,
                    whisperLanguage: transcription.detectedLanguage,
                    mode: .auto
                )

                let translation: TranslationResult
                if currentSettings.translationPolicy.shouldTranslate(detectedSource: direction.source) {
                    translation = (try? await translationService.translate(
                        text: cleaned,
                        from: direction.source,
                        to: direction.target,
                        settings: currentSettings,
                        recentContext: recentCtx
                    )) ?? TranslationResult(translatedText: "", engineLabel: "翻译失败")
                } else {
                    translation = TranslationResult(translatedText: "", engineLabel: "仅记录")
                }

                let verdict: VoiceprintVerdict = if let vpTask { await vpTask.value } else { .unenrolled }
                let ms = Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded())
                let entry = TranscriptEntry(
                    sourceLanguage: direction.source,
                    targetLanguage: direction.target,
                    sourceText: cleaned,
                    translatedText: translation.translatedText,
                    engineLabel: translation.engineLabel,
                    latencyMs: ms,
                    speaker: verdict.immediateSpeaker,
                    voiceprintScore: verdict.score
                )
                if !translation.translatedText.isEmpty {
                    recentCtx.append((cleaned, translation.translatedText))
                    if recentCtx.count > 2 { recentCtx.removeFirst() }
                }

                if let sIdx = sessions.firstIndex(where: { $0.id == session.id }) {
                    sessions[sIdx].entries.append(entry)
                    sessions[sIdx].updatedAt = Date()
                    if activeSessionID == session.id {
                        entries = sessions[sIdx].entries
                    }
                    persistSession(sessions[sIdx])
                }
            }

            sortSessions()
            return session.id
        } catch {
            mediaImportError = error.localizedDescription
            return nil
        }
    }
}
