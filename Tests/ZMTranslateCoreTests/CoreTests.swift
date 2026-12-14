import Foundation
import XCTest
@testable import ZMTranslateCore

final class CoreTests: XCTestCase {
    // MARK: - WavEncoder

    func testWavEncoderHeaderAndLength() {
        let samples: [Float] = [0.0, 0.5, -0.5, 1.5, -1.5]
        let wav = WavEncoder.encode(samples: samples, sampleRate: 16_000)

        XCTAssertEqual(wav.count, 44 + samples.count * 2)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 12..<16), encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")

        // Verify clamping of +1.5 and -1.5 to Int16.max / -Int16.max
        let sample3 = wav.withUnsafeBytes { ptr -> Int16 in
            ptr.loadUnaligned(fromByteOffset: 44 + 3 * 2, as: Int16.self)
        }
        let sample4 = wav.withUnsafeBytes { ptr -> Int16 in
            ptr.loadUnaligned(fromByteOffset: 44 + 4 * 2, as: Int16.self)
        }
        XCTAssertEqual(sample3, Int16.max)
        XCTAssertEqual(sample4, -Int16.max)
    }

    // MARK: - LanguageDetector & Hallucination Filter

    func testDirectionResolutionAutoAndLocked() {
        let zh = LanguageDetector.resolveDirection(text: "我们今天讨论一下架构设计", whisperLanguage: "zh", mode: .auto)
        XCTAssertEqual(zh.source, .zh)
        XCTAssertEqual(zh.target, .en)

        let en = LanguageDetector.resolveDirection(text: "Let's review the pull request today.", whisperLanguage: "en", mode: .auto)
        XCTAssertEqual(en.source, .en)
        XCTAssertEqual(en.target, .zh)

        // Mixed Chinese with English technical terms should still detect Chinese -> English
        let mixed = LanguageDetector.resolveDirection(text: "这个 Kubernetes API 的 latency 有点高", whisperLanguage: "zh", mode: .auto)
        XCTAssertEqual(mixed.source, .zh)
        XCTAssertEqual(mixed.target, .en)

        // Forced modes override script
        let forced = LanguageDetector.resolveDirection(text: "Hello world", whisperLanguage: "en", mode: .zhToEn)
        XCTAssertEqual(forced.source, .zh)
        XCTAssertEqual(forced.target, .en)
    }

    func testCleanTranscriptAndHallucinationFilter() {
        XCTAssertEqual(LanguageDetector.cleanTranscript(" [BLANK_AUDIO] 你好世界 (music) \n "), "你好世界")
        XCTAssertTrue(LanguageDetector.isLikelyHallucination(""))
        XCTAssertTrue(LanguageDetector.isLikelyHallucination("Thank you."))
        XCTAssertTrue(LanguageDetector.isLikelyHallucination("谢谢观看"))
        XCTAssertTrue(LanguageDetector.isLikelyHallucination("啊啊啊啊啊啊"))
        XCTAssertTrue(LanguageDetector.isLikelyHallucination("short noise", avgNoSpeechProb: 0.90))

        // Real sentences should NOT be filtered
        XCTAssertFalse(LanguageDetector.isLikelyHallucination("Thank you for joining the meeting today.", avgNoSpeechProb: 0.05))
        XCTAssertFalse(LanguageDetector.isLikelyHallucination("今天下午三点开会", avgNoSpeechProb: 0.02))
    }

    // MARK: - SpeechSegmenter

    func testSpeechSegmenterEmitsPartialAndFinalWithPreRoll() {
        let config = SpeechSegmenterConfig(
            sampleRate: 16_000,
            vadThreshold: 0.02,
            silenceTimeoutSec: 0.30,
            partialIntervalSec: 0.40,
            minSpeechDurationSec: 0.25,
            minPartialDurationSec: 0.35,
            maxSegmentSec: 10.0,
            preRollSec: 0.10
        )
        let segmenter = SpeechSegmenter(config: config)

        // 0.2s quiet audio (populates pre-roll)
        let quiet = [Float](repeating: 0.001, count: 3_200)
        XCTAssertTrue(segmenter.process(samples: quiet).isEmpty)

        // 0.9s active speech (sine wave amplitude 0.2 -> RMS ~0.14)
        var speech = [Float](repeating: 0, count: 14_400)
        for i in 0..<speech.count {
            speech[i] = 0.2 * sinf(Float(i) * 0.1)
        }
        let speechEvents = segmenter.process(samples: speech)
        XCTAssertTrue(speechEvents.contains(where: {
            if case .speechStarted(let gen) = $0 { return gen == 1 }
            return false
        }))
        XCTAssertTrue(speechEvents.contains(where: {
            if case .partial(let samples, let gen) = $0 {
                return gen == 1 && samples.count >= 5_600
            }
            return false
        }))

        // 0.5s silence triggers finalization
        let silence = [Float](repeating: 0.0005, count: 8_000)
        let endEvents = segmenter.process(samples: silence)
        let finalEvent = endEvents.first(where: {
            if case .final = $0 { return true }
            return false
        })
        XCTAssertNotNil(finalEvent)
        if case .final(let finalSamples, let gen) = finalEvent {
            XCTAssertEqual(gen, 1)
            // Includes ~0.1s pre-roll + ~0.9s speech
            XCTAssertGreaterThan(finalSamples.count, 14_000)
        }
    }

    func testSpeechSegmenterFlushOnStop() {
        let segmenter = SpeechSegmenter(
            config: SpeechSegmenterConfig(
                vadThreshold: 0.02,
                silenceTimeoutSec: 1.0,
                minSpeechDurationSec: 0.2
            )
        )
        let speech = [Float](repeating: 0.1, count: 8_000) // 0.5s
        _ = segmenter.process(samples: speech)
        XCTAssertTrue(segmenter.speechActive)

        let flushed = segmenter.flushIfNeeded()
        XCTAssertNotNil(flushed)
        XCTAssertFalse(segmenter.speechActive)
    }

    // MARK: - Response Parsers

    func testWhisperVerboseJSONParser() throws {
        let json = """
        {
          "text": " Hello world ",
          "detected_language": "english",
          "segments": [
            {"no_speech_prob": 0.04},
            {"no_speech_prob": 0.06}
          ]
        }
        """.data(using: .utf8)!
        let parsed = try WhisperServerManager.parseVerboseJSON(json)
        XCTAssertEqual(parsed.rawText, " Hello world ")
        XCTAssertEqual(parsed.detectedLanguage, "english")
        XCTAssertEqual(parsed.avgNoSpeechProb ?? -1, 0.05, accuracy: 0.0001)
    }

    func testTranslationParsers() throws {
        let googleAuto = #"[["Hello world","zh-CN"]]"#.data(using: .utf8)!
        XCTAssertEqual(try TranslationService.parseGoogleClients5Response(googleAuto), "Hello world")

        let googleExplicit = #"["你好世界"]"#.data(using: .utf8)!
        XCTAssertEqual(try TranslationService.parseGoogleClients5Response(googleExplicit), "你好世界")

        let myMemory = #"{"responseData":{"translatedText":"Good morning"},"responseStatus":200}"#.data(using: .utf8)!
        XCTAssertEqual(try TranslationService.parseMyMemoryResponse(myMemory), "Good morning")

        let openAI = #"{"choices":[{"message":{"content":"Let's ship it."}}]}"#.data(using: .utf8)!
        XCTAssertEqual(try TranslationService.parseOpenAIResponse(openAI), "Let's ship it.")

        XCTAssertNotNil(TranslationService.validatedOpenAIEndpoint("https://api.openai.com/v1/chat/completions"))
        XCTAssertNil(TranslationService.validatedOpenAIEndpoint("http://169.254.169.254/latest/meta-data"))
        XCTAssertNil(TranslationService.validatedOpenAIEndpoint("http://metadata.google.internal/computeMetadata/v1"))
        XCTAssertNil(TranslationService.validatedOpenAIEndpoint("file:///etc/passwd"))

        let errJSON = #"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error"}}"#.data(using: .utf8)!
        XCTAssertEqual(TranslationService.extractErrorMessage(from: errJSON), "Incorrect API key provided")
    }

    func testCustomAPIProfilesAndUnknownEngineFallback() throws {
        var settings = AppSettings()
        settings.engineKind = .openAICompatible
        settings.openAIBaseURL = "https://api.example.com/v1"
        settings.openAIAPIKey = "sample-profile-value"
        settings.openAIModel = "gpt-4.1-mini"
        settings.openAIPresetModels = ["gpt-4.1-mini", "gpt-4.1"]

        let p1 = settings.saveCurrentAsProfile(named: "Custom Gateway")
        XCTAssertEqual(settings.customProfiles.count, 1)
        XCTAssertEqual(settings.selectedProfileID, p1.id)
        XCTAssertEqual(settings.activeTranslatorLabel, "Custom Gateway(gpt-4.1-mini)")

        // Save a second profile and switch back
        settings.openAIBaseURL = "https://api.openai.com/v1"
        settings.openAIModel = "gpt-4o-mini"
        let p2 = settings.saveCurrentAsProfile(named: "OpenAI")
        XCTAssertEqual(settings.customProfiles.count, 2)
        XCTAssertEqual(settings.selectedProfileID, p2.id)

        settings.selectProfile(p1.id)
        XCTAssertEqual(settings.openAIBaseURL, "https://api.example.com/v1")
        XCTAssertEqual(settings.openAIModel, "gpt-4.1-mini")

        // Editing active fields syncs into selected profile
        settings.openAIModel = "gpt-4.1"
        settings.syncActiveProfileFromFields()
        XCTAssertEqual(settings.activeProfile?.model, "gpt-4.1")

        // Persistence round-trip
        let data = try JSONEncoder().encode(settings)
        let roundTrip = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(roundTrip.customProfiles.count, 2)
        XCTAssertEqual(roundTrip.selectedProfileID, p1.id)
        XCTAssertEqual(roundTrip.activeProfile?.model, "gpt-4.1")

        // Deleting selected profile falls back to remaining profile
        settings.deleteSelectedProfile()
        XCTAssertEqual(settings.customProfiles.count, 1)
        XCTAssertEqual(settings.selectedProfileID, p2.id)
        XCTAssertEqual(settings.openAIModel, "gpt-4o-mini")

        // Unknown legacy engineKind smoothly falls back to .openAICompatible
        let legacyJSON = #"{"engineKind": "legacyCustomEngine", "openAIModel": "gpt-4o-mini"}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.engineKind, .openAICompatible)
    }

    func testSSELineParser() {
        let deltaLine = #"data: {"choices":[{"delta":{"content":"Hello "}}]}"#
        XCTAssertEqual(TranslationService.parseSSELine(deltaLine), .delta("Hello "))
        XCTAssertEqual(TranslationService.parseSSELine("data: [DONE]"), .done)
        XCTAssertEqual(TranslationService.parseSSELine(": keep-alive"), .ignore)
        XCTAssertEqual(TranslationService.parseSSELine(""), .ignore)
    }

    func testSessionStorePersistenceAndExport() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zmtranslate-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SessionStore(directoryURL: tmpDir)
        var session = TranslationSessionRecord(title: "产品周会")
        session.entries.append(
            TranscriptEntry(
                sourceLanguage: .zh,
                targetLanguage: .en,
                sourceText: "今天讨论性能提速。",
                translatedText: "Today we discuss speeding up performance.",
                engineLabel: "OpenAI API(gpt-4o-mini)",
                latencyMs: 650
            )
        )
        session.summaryMarkdown = "### 1. 核心概要\n讨论了实时翻译性能提速方案。"
        try store.save(session)

        let reloaded = store.loadAll()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.title, "产品周会")
        XCTAssertEqual(reloaded.first?.entries.count, 1)

        let md = SessionStore.formatExport(session: reloaded[0], scope: .summaryAndTranscript, asMarkdown: true)
        XCTAssertTrue(md.contains("# 产品周会"))
        XCTAssertTrue(md.contains("## AI 会话总结"))
        XCTAssertTrue(md.contains("讨论了实时翻译性能提速方案"))
        XCTAssertTrue(md.contains("## 完整双语记录"))
        XCTAssertTrue(md.contains("Today we discuss speeding up performance."))

        try store.delete(id: session.id)
        XCTAssertTrue(store.loadAll().isEmpty)
    }

    func testVoiceprintProfileScoringAndStore() throws {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("vp-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let zhEmb = VoiceprintProfile.l2Normalize([1.0, 0.2, 0.0, 0.1])
        let enEmb = VoiceprintProfile.l2Normalize([0.85, 0.5, 0.0, 0.1])
        let otherEmb = VoiceprintProfile.l2Normalize([0.0, 0.1, 1.0, 0.0])

        var profile = VoiceprintProfile()
        profile.samples = [
            VoiceprintSample(label: "中文样本 1", durationSec: 4.0, embedding: zhEmb),
            VoiceprintSample(label: "英文样本 1", durationSec: 3.5, embedding: enEmb)
        ]

        let meVerdict = profile.classify(embedding: zhEmb, threshold: 0.48)
        XCTAssertEqual(meVerdict.immediateSpeaker, .me)
        XCTAssertTrue(meVerdict.isStrongBiometricDecision)

        let otherVerdict = profile.classify(embedding: otherEmb, threshold: 0.48)
        XCTAssertEqual(otherVerdict.immediateSpeaker, .other)
        XCTAssertTrue(otherVerdict.isStrongBiometricDecision)

        let store = VoiceprintStore(fileURL: tmpFile)
        try store.save(profile)
        let loaded = store.load()
        XCTAssertEqual(loaded.samples.count, 2)
    }

    func testDialogueCoachJSONParser() throws {
        let fenced = """
        ```json
        {
          "speaker": "other",
          "needs_reply_hint": true,
          "question_intent": "对方在确认下周三能否交付测试包",
          "suggestions": [
            {"style": "直接回应", "zh": "可以，周三前给测试包。", "en": "Yes, we can deliver the test build by Wednesday."},
            {"style": "稳妥确认", "zh": "进度正常，下午再确认一下风险。", "en": "We're on track; let me double-check remaining risks this afternoon."}
          ]
        }
        ```
        """
        let parsed = try TranslationService.parseDialogueCoachJSON(fenced)
        XCTAssertEqual(parsed.speaker, .other)
        XCTAssertTrue(parsed.needsReplyHint)
        XCTAssertEqual(parsed.questionIntent, "对方在确认下周三能否交付测试包")
        XCTAssertEqual(parsed.suggestions.count, 2)
        XCTAssertEqual(parsed.suggestions[0].style, "直接回应")
    }

    func testSessionReferenceContextPersistenceAndTruncation() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zmtranslate-ref-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SessionStore(directoryURL: tmpDir)
        let session = TranslationSessionRecord(
            title: "技术架构评审",
            referenceContext: "项目名 CloudSync，核心模块 WebRTC / GraphQL。"
        )
        try store.save(session)

        let reloaded = store.loadAll()
        XCTAssertEqual(reloaded.first?.referenceContext, "项目名 CloudSync，核心模块 WebRTC / GraphQL。")
        XCTAssertTrue(reloaded.first?.hasReferenceContext == true)

        XCTAssertEqual(TranslationService.compactReferenceContext("  hello  ", maxChars: 10), "hello")
        XCTAssertEqual(TranslationService.compactReferenceContext("abcdefghij", maxChars: 5), "abcde…")

        let recordOnlyEntry = TranscriptEntry(
            sourceLanguage: .zh,
            targetLanguage: .en,
            sourceText: "只记录不翻译测试。",
            translatedText: "",
            engineLabel: "仅记录",
            latencyMs: 120,
            speaker: .me
        )
        XCTAssertEqual(recordOnlyEntry.directionBadge, "中")
        let exported = SessionStore.formatExport(
            session: TranslationSessionRecord(title: "纯记录", entries: [recordOnlyEntry]),
            scope: .transcriptOnly,
            asMarkdown: true
        )
        XCTAssertTrue(exported.contains("[我] 中"))
        XCTAssertTrue(exported.contains("- 只记录不翻译测试。"))
        XCTAssertFalse(exported.contains("**译文**"))
    }

    func testTranslationPolicyRulesAndLegacyMigration() throws {
        XCTAssertTrue(TranslationPolicy.both.shouldTranslate(detectedSource: .zh))
        XCTAssertTrue(TranslationPolicy.both.shouldTranslate(detectedSource: .en))

        XCTAssertTrue(TranslationPolicy.onlyEnToZh.shouldTranslate(detectedSource: .en))
        XCTAssertFalse(TranslationPolicy.onlyEnToZh.shouldTranslate(detectedSource: .zh))

        XCTAssertTrue(TranslationPolicy.onlyZhToEn.shouldTranslate(detectedSource: .zh))
        XCTAssertFalse(TranslationPolicy.onlyZhToEn.shouldTranslate(detectedSource: .en))

        XCTAssertFalse(TranslationPolicy.none.shouldTranslate(detectedSource: .zh))
        XCTAssertFalse(TranslationPolicy.none.shouldTranslate(detectedSource: .en))

        // Legacy settings with translationEnabled=false migrate to .none
        let legacyOff = #"{"translationEnabled": false}"#.data(using: .utf8)!
        let decodedOff = try JSONDecoder().decode(AppSettings.self, from: legacyOff)
        XCTAssertEqual(decodedOff.translationPolicy, .none)

        let explicitPolicy = #"{"translationPolicy": "onlyEnToZh"}"#.data(using: .utf8)!
        let decodedPolicy = try JSONDecoder().decode(AppSettings.self, from: explicitPolicy)
        XCTAssertEqual(decodedPolicy.translationPolicy, .onlyEnToZh)
    }

    func testGlobalGlossaryMergeAndSessionFullTextSearch() {
        var settings = AppSettings()
        settings.globalGlossary = "CloudSync / WebRTC / GraphQL"
        let merged = settings.combinedReferenceContext(sessionContext: "周三交付延迟优化包")
        XCTAssertTrue(merged.contains("[全局常用术语表]"))
        XCTAssertTrue(merged.contains("WebRTC"))
        XCTAssertTrue(merged.contains("[本会话参考资料]"))
        XCTAssertTrue(merged.contains("延迟优化包"))

        let s1 = TranslationSessionRecord(
            title: "音视频架构评审",
            entries: [
                TranscriptEntry(
                    sourceLanguage: .zh,
                    targetLanguage: .en,
                    sourceText: "我们需要优化 WebRTC 在弱网环境下的同步延迟。",
                    translatedText: "We need to optimize WebRTC synchronization latency under poor network conditions.",
                    engineLabel: "OpenAI API",
                    latencyMs: 500
                )
            ]
        )
        let s2 = TranslationSessionRecord(
            title: "前端设计同步",
            summaryMarkdown: "确认了组件样式和 UI 规范。"
        )

        let hits = SessionStore.searchSessions([s1, s2], query: "WebRTC")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].session.title, "音视频架构评审")
        XCTAssertEqual(hits[0].matchCount, 1)
        XCTAssertEqual(hits[0].hits, [.transcript(entryID: s1.entries[0].id)])
        XCTAssertNotNil(hits[0].snippet)

        let summaryHits = SessionStore.searchSessions([s1, s2], query: "组件样式")
        XCTAssertEqual(summaryHits.count, 1)
        XCTAssertEqual(summaryHits[0].session.title, "前端设计同步")
        XCTAssertEqual(summaryHits[0].hits, [.summary(lineIndex: 0)])
    }

    func testMediaFileSegmenterSplitsSpeechChunks() {
        var audio = [Float](repeating: 0.0005, count: 8_000) // 0.5s silence
        for i in 0..<16_000 { // 1.0s speech
            audio.append(0.2 * sinf(Float(i) * 0.1))
        }
        audio.append(contentsOf: [Float](repeating: 0.0005, count: 16_000)) // 1.0s silence
        for i in 0..<16_000 { // 1.0s speech
            audio.append(0.2 * sinf(Float(i) * 0.12))
        }
        audio.append(contentsOf: [Float](repeating: 0.0005, count: 16_000)) // 1.0s silence

        let segments = MediaFileTranscriber.segmentPCM(audio, vadThreshold: 0.02)
        XCTAssertEqual(segments.count, 2)
    }

    func testAdaptiveOtherSpeakerMarginAndCrossTrackEchoFilter() {
        // Short utterance slightly below threshold (0.34 vs 0.38) but far closer to "me" than "other" (0.04) -> rescued as .me!
        let shortMe = VoiceprintProfile.classify(score: 0.34, threshold: 0.38, otherSpeakerScore: 0.04)
        XCTAssertEqual(shortMe.immediateSpeaker, .me)
        XCTAssertTrue(shortMe.isStrongBiometricDecision)

        // Utterance matching other speaker prototype (0.62) much closer than me (0.28) -> .other
        let clearOther = VoiceprintProfile.classify(score: 0.28, threshold: 0.38, otherSpeakerScore: 0.62)
        XCTAssertEqual(clearOther.immediateSpeaker, .other)
        XCTAssertTrue(clearOther.isStrongBiometricDecision)

        // Tracker prototype similarity check
        let tracker = SessionOtherVoiceprintTracker()
        let teacherEmb = VoiceprintProfile.l2Normalize([0.0, 0.1, 0.99, 0.05])
        tracker.addSample(teacherEmb)
        XCTAssertGreaterThan(tracker.similarity(to: teacherEmb) ?? 0, 0.99)

        // Cross-track echo deduplication: speakerphone leakage vs intentional user repetition
        let echoFilter = CrossTrackEchoFilter(windowSec: 6.0)
        let t0 = Date()
        echoFilter.recordSystemUtterance("I would say sticky notes with useful phrases.", at: t0)

        // Leaked audio (low user voiceprint score 0.05) -> suppressed as echo
        XCTAssertTrue(
            echoFilter.isLikelyLeakedEcho(
                micText: "I would say sticky notes with useful phrases",
                micVoiceprintScore: 0.05,
                voiceprintThreshold: 0.38,
                at: t0.addingTimeInterval(1.2)
            )
        )
        // User intentionally shadowing/repeating the phrase (high user voiceprint score 0.65) -> NOT suppressed!
        XCTAssertFalse(
            echoFilter.isLikelyLeakedEcho(
                micText: "I would say sticky notes with useful phrases",
                micVoiceprintScore: 0.65,
                voiceprintThreshold: 0.38,
                at: t0.addingTimeInterval(1.2)
            )
        )
    }
}
