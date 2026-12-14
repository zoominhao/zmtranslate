import Foundation
#if canImport(Translation)
import Translation
#endif

public struct TranslationResult: Equatable, Sendable {
    public let translatedText: String
    public let engineLabel: String

    public init(translatedText: String, engineLabel: String) {
        self.translatedText = translatedText
        self.engineLabel = engineLabel
    }
}

public struct DialogueCoachAnalysis: Equatable, Sendable {
    public let speaker: SpeakerRole
    public let needsReplyHint: Bool
    public let questionIntent: String
    public let suggestions: [ReplySuggestion]

    public init(
        speaker: SpeakerRole,
        needsReplyHint: Bool,
        questionIntent: String,
        suggestions: [ReplySuggestion]
    ) {
        self.speaker = speaker
        self.needsReplyHint = needsReplyHint
        self.questionIntent = questionIntent
        self.suggestions = suggestions
    }
}

public enum SSEParseResult: Equatable, Sendable {
    case delta(String)
    case done
    case ignore
}

public enum TranslationServiceError: LocalizedError {
    case missingAPIKey
    case missingSummaryLLMConfig
    case invalidEndpoint
    case httpError(Int, String)
    case parseError(String)
    case appleLanguagePackNotInstalled
    case emptySessionToSummarize

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "未配置 API Key，请在设置中填写，或切换至免 Key 翻译引擎。"
        case .missingSummaryLLMConfig:
            return "AI 自动总结与回答提示需要配置 OpenAI 兼容 API Key，请先在设置中填写。"
        case .invalidEndpoint:
            return "API Base URL 格式无效。"
        case .httpError(let code, let detail):
            return "翻译接口错误（HTTP \(code)）：\(detail)"
        case .parseError(let detail):
            return "翻译响应解析失败：\(detail)"
        case .appleLanguagePackNotInstalled:
            return "Apple 系统离线中英翻译语言包未安装，请在“系统设置 → 通用 → 语言与地区 → 翻译语言”中下载中文和英文语言包。"
        case .emptySessionToSummarize:
            return "当前主题还没有任何录制记录，无法生成总结。"
        }
    }
}

/// Multi-engine translation & session summarization client with HTTP/2 keep-alive and SSE streaming.
public actor TranslationService {
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: config)
    }

    public func translate(
        text: String,
        from source: SpokenLanguage,
        to target: SpokenLanguage,
        settings: AppSettings,
        recentContext: [(source: String, target: String)] = [],
        sessionReferenceContext: String = "",
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return TranslationResult(translatedText: "", engineLabel: settings.engineKind.shortName)
        }

        switch settings.engineKind {
        case .googleFree:
            do {
                let translated = try await translateWithGoogleClients5(text: trimmed, from: source, to: target)
                return TranslationResult(translatedText: translated, engineLabel: "Google")
            } catch {
                let fallback = try await translateWithMyMemory(text: trimmed, from: source, to: target)
                return TranslationResult(translatedText: fallback, engineLabel: "MyMemory (备用)")
            }

        case .myMemory:
            let translated = try await translateWithMyMemory(text: trimmed, from: source, to: target)
            return TranslationResult(translatedText: translated, engineLabel: "MyMemory")

        case .openAICompatible:
            let mergedRef = settings.combinedReferenceContext(sessionContext: sessionReferenceContext)
            let translated = try await translateWithOpenAICompatible(
                text: trimmed,
                from: source,
                to: target,
                baseURL: settings.openAIBaseURL,
                apiKey: settings.openAIAPIKey,
                model: settings.openAIModel,
                recentContext: recentContext,
                sessionReferenceContext: mergedRef,
                onPartial: onPartial
            )
            return TranslationResult(translatedText: translated, engineLabel: settings.activeTranslatorLabel)

        case .appleSystem:
            let translated = try await translateWithAppleSystem(text: trimmed, from: source, to: target)
            return TranslationResult(translatedText: translated, engineLabel: "Apple 本地")
        }
    }

    // MARK: - AI Session Summarization

    public func summarizeSession(
        _ record: TranslationSessionRecord,
        settings: AppSettings,
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        guard !record.entries.isEmpty else {
            throw TranslationServiceError.emptySessionToSummarize
        }

        let (baseURL, apiKey, model) = try resolveSummaryLLMConfig(settings: settings)
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm:ss"

        let transcriptBlock = record.entries.enumerated().map { idx, entry in
            let ts = timeFmt.string(from: entry.timestamp)
            let speakerTag = entry.speaker == .unknown ? "" : "[\(entry.speaker.displayName)] "
            if entry.translatedText.isEmpty {
                return "\(idx + 1). [\(ts)] \(speakerTag)(\(entry.directionBadge)) 内容：\(entry.sourceText)"
            }
            return "\(idx + 1). [\(ts)] \(speakerTag)(\(entry.directionBadge)) 原文：\(entry.sourceText) | 译文：\(entry.translatedText)"
        }.joined(separator: "\n")

        let systemPrompt = """
        你是一名专业的双语会议纪要助手。请根据给定的主题和实时双语语音转译记录，整理出一份清晰、准确、可直接分享的中文 Markdown 总结报告。
        请包含以下结构（若某一项记录中未涉及可精简或注明无）：
        ### 1. 核心概要
        （2-4 句话概括本次会话主题、背景与主要结论）
        ### 2. 关键讨论要点
        （按子话题分点整理，合并重复或零散口语）
        ### 3. 决策与待办事项（Action Items）
        （提取明确结论、待跟进事项及负责人/时间节点）
        ### 4. 关键双语术语 / 重要原话
        （列出对话中出现的关键中英文专有名词或重点表述）
        请忠实于原始记录，不要编造未出现的信息，并自动修正语音识别中明显的同音错别字。
        """

        let combinedRef = settings.combinedReferenceContext(sessionContext: record.referenceContext)
        let refSnippet = Self.compactReferenceContext(combinedRef, maxChars: 4_000)
        let refSection = refSnippet.isEmpty ? "" : "\n背景参考资料与术语表：\n\(refSnippet)\n"

        let userPrompt = """
        会话主题：\(record.title)
        总计对话条数：\(record.entries.count)\(refSection)
        以下是完整双语记录：
        \(transcriptBlock)
        """

        return try await streamChatCompletion(
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            temperature: 0.2,
            onPartial: onPartial
        )
    }

    // MARK: - Speaker Refinement & Real-Time Reply Coach

    /// Analyzes the latest finalized utterance to refine speaker identity ("me" vs "other")
    /// and generate concise bilingual reply hints whenever the other party asks a question or makes a request.
    public func analyzeUtteranceForSpeakerAndReply(
        sessionTitle: String,
        sessionReferenceContext: String = "",
        recentEntries: [TranscriptEntry],
        currentEntry: TranscriptEntry,
        voiceprintVerdict: VoiceprintVerdict,
        forceReplyHint: Bool = false,
        settings: AppSettings
    ) async throws -> DialogueCoachAnalysis {
        let (baseURL, apiKey, model) = try resolveSummaryLLMConfig(settings: settings)

        let historyLines = recentEntries.suffix(6).map { entry in
            let tag = entry.speaker == .unknown ? "未知" : entry.speaker.displayName
            if entry.translatedText.isEmpty {
                return "[\(tag)] \(entry.sourceText)"
            }
            return "[\(tag)] \(entry.sourceText) (\(entry.translatedText))"
        }.joined(separator: "\n")

        let userBio = settings.userProfileContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let bioLine = userBio.isEmpty ? "无特别说明" : userBio
        let combinedRef = settings.combinedReferenceContext(sessionContext: sessionReferenceContext)
        let refSnippet = Self.compactReferenceContext(combinedRef, maxChars: 4_000)
        let refBlock = refSnippet.isEmpty ? "" : "\n背景参考资料与术语表（优先基于以下资料回答对方问题）：\n\(refSnippet)\n"
        let biometricRule: String
        switch voiceprintVerdict {
        case .confidentMe:
            biometricRule = "声纹已高置信度确认本句说话人是「我」（speaker 应输出 \"me\"，除非用户强制要求回答提示）。"
        case .confidentOther:
            biometricRule = "声纹已高置信度确认本句说话人是「对方」（speaker 应输出 \"other\"）。"
        case .likelyMe:
            biometricRule = "声纹倾向本句是「我」，但请结合上下文确认是否合理。"
        case .borderline, .unenrolled:
            biometricRule = "请根据对话轮转、称呼、问答上下文判断说话人是 \"me\" 还是 \"other\"。"
        }

        let forceRule = forceReplyHint
            ? "用户手动点击了回答提示：请务必把 needs_reply_hint 设为 true，并给出 2 条可直接开口的中英双语回复建议。"
            : "只有当 speaker 为 \"other\" 且对方在提问、征求意见、确认细节、提出请求或需要我回应时，才把 needs_reply_hint 设为 true 并给 2 条建议；否则 needs_reply_hint 为 false 且 suggestions 为空数组。"

        let systemPrompt = """
        你是一名实时双语会议/口语交流副驾驶。请严格返回纯 JSON（不要加任何解释或多余文字），结构如下：
        {
          "speaker": "me" 或 "other",
          "needs_reply_hint": true 或 false,
          "question_intent": "一句话用中文点明对方核心问题或诉求（无需回复时为空字符串）",
          "suggestions": [
            {"style": "直接回应", "zh": "简洁自然的中文回答", "en": "Concise natural spoken English reply"},
            {"style": "稳妥确认", "zh": "留有余地或追问确认的中文回答", "en": "Cautious or clarifying spoken English reply"}
          ]
        }
        规则：
        1. \(biometricRule)
        2. 注意：「我」也可以提问（例如问对方现在几点、是否可以开始、怎么表达等），绝不要仅因为句子带问号就把声纹已匹配「我」的发言改成 "other"。
        3. \(forceRule)
        4. 回答建议要简短口语化（每条 1-2 句），方便用户扫一眼就能直接开口说出来。
        """

        let userPrompt = """
        当前会话主题：\(sessionTitle)
        我的背景/角色：\(bioLine)
        声纹检测结果：\(voiceprintVerdict.promptDescription)\(refBlock)

        最近对话记录：
        \(historyLines.isEmpty ? "（本句为第一句）" : historyLines)

        最新一句话：
        原文：\(currentEntry.sourceText)
        译文：\(currentEntry.translatedText)
        """

        let raw = try await streamChatCompletion(
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            temperature: 0.2,
            onPartial: nil
        )
        return try Self.parseDialogueCoachJSON(raw, fallbackSpeaker: voiceprintVerdict.immediateSpeaker)
    }

    /// Generates tailored bilingual reply suggestions for either a requested tone shift
    /// ("更委婉" / "更简短" / "反问确认") or a free-form Chinese thought the user wants to say in English.
    public func generateCustomReplyHint(
        sessionTitle: String,
        sessionReferenceContext: String = "",
        recentEntries: [TranscriptEntry],
        targetEntry: TranscriptEntry?,
        tone: ReplyToneStyle? = nil,
        userIdea: String? = nil,
        settings: AppSettings
    ) async throws -> DialogueCoachAnalysis {
        let (baseURL, apiKey, model) = try resolveSummaryLLMConfig(settings: settings)

        let historyLines = recentEntries.suffix(6).map { entry in
            let tag = entry.speaker == .unknown ? "未知" : entry.speaker.displayName
            return entry.translatedText.isEmpty
                ? "[\(tag)] \(entry.sourceText)"
                : "[\(tag)] \(entry.sourceText) (\(entry.translatedText))"
        }.joined(separator: "\n")

        let combinedRef = settings.combinedReferenceContext(sessionContext: sessionReferenceContext)
        let refSnippet = Self.compactReferenceContext(combinedRef, maxChars: 3_000)
        let refBlock = refSnippet.isEmpty ? "" : "\n参考资料与术语表：\n\(refSnippet)\n"

        let taskInstruction: String
        if let idea = userIdea?.trimmingCharacters(in: .whitespacesAndNewlines), !idea.isEmpty {
            taskInstruction = """
            用户想表达的意思是：「\(idea)」。
            请把用户的想法改写成 2 条自然、地道、可直接开口念出的英文口语回复（例如一条「直接地道」、一条「礼貌专业」），并附上简洁中文释义。
            question_intent 填「按你的想法生成：\(idea)」。
            """
        } else if let tone {
            taskInstruction = """
            请针对对方刚才的话重新生成 2 条回答建议。
            语气要求：\(tone.instruction)
            question_intent 简明写出对方问题 + （\(tone.label)）。
            """
        } else {
            taskInstruction = "请针对对方刚才的话给出 2 条自然、可直接开口的中英双语回答建议。"
        }

        let targetBlock: String
        if let targetEntry {
            targetBlock = "\n对方刚说的话：\n原文：\(targetEntry.sourceText)\n译文：\(targetEntry.translatedText)\n"
        } else {
            targetBlock = ""
        }

        let systemPrompt = """
        你是一名实时双语口语副驾驶。请严格返回纯 JSON（不要加多余说明）：
        {
          "speaker": "other",
          "needs_reply_hint": true,
          "question_intent": "简明说明当前回应目标",
          "suggestions": [
            {"style": "直接地道", "zh": "对应中文意思", "en": "Natural spoken English reply"},
            {"style": "礼貌专业", "zh": "对应中文意思", "en": "Polite professional spoken English reply"}
          ]
        }
        要求：口语自然、简短顺口，方便用户扫一眼直接念出来。
        """

        let userPrompt = """
        当前会话主题：\(sessionTitle)
        我的背景/角色：\(settings.userProfileContext.isEmpty ? "无特别说明" : settings.userProfileContext)\(refBlock)
        最近对话：
        \(historyLines.isEmpty ? "（无）" : historyLines)\(targetBlock)
        任务：\(taskInstruction)
        """

        let raw = try await streamChatCompletion(
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            temperature: 0.25,
            onPartial: nil
        )
        return try Self.parseDialogueCoachJSON(raw, fallbackSpeaker: .other)
    }

    public static func parseDialogueCoachJSON(
        _ raw: String,
        fallbackSpeaker: SpeakerRole = .unknown
    ) throws -> DialogueCoachAnalysis {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            let stripped = lines.dropFirst().drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            cleaned = stripped.joined(separator: "\n")
            if let endRange = cleaned.range(of: "```", options: .backwards) {
                cleaned = String(cleaned[..<endRange.lowerBound])
            }
        }
        // Extract outermost JSON object if LLM added brief surrounding text
        if let firstBrace = cleaned.firstIndex(of: "{"),
           let lastBrace = cleaned.lastIndex(of: "}"),
           firstBrace <= lastBrace {
            cleaned = String(cleaned[firstBrace...lastBrace])
        }

        struct SuggestionDTO: Decodable {
            let style: String?
            let zh: String?
            let en: String?
        }
        struct CoachDTO: Decodable {
            let speaker: String?
            let needs_reply_hint: Bool?
            let question_intent: String?
            let suggestions: [SuggestionDTO]?
        }

        guard let data = cleaned.data(using: .utf8) else {
            throw TranslationServiceError.parseError("无法编码对话分析 JSON")
        }
        let dto = try JSONDecoder().decode(CoachDTO.self, from: data)
        let role: SpeakerRole
        switch dto.speaker?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "me": role = .me
        case "other": role = .other
        default: role = fallbackSpeaker
        }

        let suggestions: [ReplySuggestion] = (dto.suggestions ?? []).compactMap { item in
            let zh = item.zh?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let en = item.en?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !zh.isEmpty || !en.isEmpty else { return nil }
            let style = item.style?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "建议"
            return ReplySuggestion(style: style.isEmpty ? "建议" : style, zh: zh, en: en)
        }

        return DialogueCoachAnalysis(
            speaker: role,
            needsReplyHint: (dto.needs_reply_hint ?? false) && !suggestions.isEmpty,
            questionIntent: dto.question_intent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            suggestions: Array(suggestions.prefix(3))
        )
    }

    private func resolveSummaryLLMConfig(settings: AppSettings) throws -> (String, String, String) {
        let oaKey = settings.openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !oaKey.isEmpty {
            let model = settings.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return (settings.openAIBaseURL, oaKey, model.isEmpty ? "gpt-4o-mini" : model)
        }
        if let profile = settings.customProfiles.first(where: { !$0.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
            return (profile.baseURL, profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines), model.isEmpty ? "gpt-4o-mini" : model)
        }
        throw TranslationServiceError.missingSummaryLLMConfig
    }

    // MARK: - Google clients5 (dict-chrome-ex)

    private func translateWithGoogleClients5(
        text: String,
        from source: SpokenLanguage,
        to target: SpokenLanguage
    ) async throws -> String {
        var components = URLComponents(string: "https://clients5.google.com/translate_a/t")!
        components.queryItems = [
            URLQueryItem(name: "client", value: "dict-chrome-ex"),
            URLQueryItem(name: "sl", value: source.googleCode),
            URLQueryItem(name: "tl", value: target.googleCode),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = components.url else {
            throw TranslationServiceError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TranslationServiceError.parseError("无效的 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw TranslationServiceError.httpError(http.statusCode, Self.extractErrorMessage(from: data))
        }
        return try Self.parseGoogleClients5Response(data)
    }

    public static func parseGoogleClients5Response(_ data: Data) throws -> String {
        let json = try JSONSerialization.jsonObject(with: data)
        if let strArray = json as? [String], !strArray.isEmpty {
            return strArray.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let nested = json as? [[Any]] {
            let parts = nested.compactMap { $0.first as? String }
            if !parts.isEmpty {
                return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        throw TranslationServiceError.parseError("未预期的 Google 响应结构")
    }

    // MARK: - MyMemory

    private func translateWithMyMemory(
        text: String,
        from source: SpokenLanguage,
        to target: SpokenLanguage
    ) async throws -> String {
        var components = URLComponents(string: "https://api.mymemory.translated.net/get")!
        components.queryItems = [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "langpair", value: "\(source.myMemoryCode)|\(target.myMemoryCode)")
        ]
        guard let url = components.url else {
            throw TranslationServiceError.invalidEndpoint
        }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw TranslationServiceError.parseError("无效的 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw TranslationServiceError.httpError(http.statusCode, Self.extractErrorMessage(from: data))
        }
        return try Self.parseMyMemoryResponse(data)
    }

    public static func parseMyMemoryResponse(_ data: Data) throws -> String {
        struct ResponseData: Decodable {
            let translatedText: String?
        }
        struct Payload: Decodable {
            let responseData: ResponseData?
            let responseStatus: Int?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let translated = payload.responseData?.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !translated.isEmpty else {
            throw TranslationServiceError.parseError("MyMemory 返回空结果")
        }
        return translated
    }

    // MARK: - OpenAI-Compatible Streaming Chat Completions

    private func translateWithOpenAICompatible(
        text: String,
        from source: SpokenLanguage,
        to target: SpokenLanguage,
        baseURL: String,
        apiKey: String,
        model: String,
        recentContext: [(source: String, target: String)],
        sessionReferenceContext: String,
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> String {
        let directionHint = target == .en
            ? "Translate Chinese to natural English. Output translation only."
            : "Translate English to natural Simplified Chinese. Output translation only."

        var systemPrompt = directionHint
        let refSnippet = Self.compactReferenceContext(sessionReferenceContext, maxChars: 900)
        if !refSnippet.isEmpty {
            systemPrompt += "\nReference terms/context (keep names & jargon accurate): \(refSnippet)"
        }
        if let last = recentContext.last {
            systemPrompt += "\nPrev: \(last.source) => \(last.target)"
        }

        return try await streamChatCompletion(
            baseURL: baseURL,
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            userPrompt: text,
            temperature: 0.0,
            onPartial: onPartial
        )
    }

    public static func compactReferenceContext(_ raw: String, maxChars: Int) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxChars > 0 else { return "" }
        if trimmed.count <= maxChars { return trimmed }
        return String(trimmed.prefix(maxChars)) + "…"
    }

    private func streamChatCompletion(
        baseURL: String,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userPrompt: String,
        temperature: Double,
        onPartial: (@Sendable (String) -> Void)?
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TranslationServiceError.missingAPIKey
        }

        let cleanedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpointString = cleanedBase.hasSuffix("/chat/completions") ? cleanedBase : "\(cleanedBase)/chat/completions"
        guard let url = Self.validatedOpenAIEndpoint(endpointString) else {
            throw TranslationServiceError.invalidEndpoint
        }

        let useStreaming = onPartial != nil
        let bodyObj: [String: Any] = [
            "model": model.trimmingCharacters(in: .whitespacesAndNewlines),
            "temperature": temperature,
            "stream": useStreaming,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        if !useStreaming {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw TranslationServiceError.parseError("无效的 HTTP 响应")
            }
            guard (200...299).contains(http.statusCode) else {
                throw TranslationServiceError.httpError(http.statusCode, Self.extractErrorMessage(from: data))
            }
            return try Self.parseOpenAIResponse(data)
        }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TranslationServiceError.parseError("无效的 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            var errData = Data()
            for try await byte in bytes {
                errData.append(byte)
                if errData.count >= 1024 { break }
            }
            throw TranslationServiceError.httpError(http.statusCode, Self.extractErrorMessage(from: errData))
        }

        var accumulated = ""
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            switch Self.parseSSELine(line) {
            case .delta(let piece):
                accumulated += piece
                onPartial?(accumulated)
            case .done:
                break
            case .ignore:
                continue
            }
        }

        let trimmed = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TranslationServiceError.parseError("LLM 流式返回空内容")
        }
        return trimmed
    }

    public static func parseSSELine(_ rawLine: String) -> SSEParseResult {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("data:") else { return .ignore }
        let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let delta = choices.first?["delta"] as? [String: Any],
              let content = delta["content"] as? String,
              !content.isEmpty else {
            return .ignore
        }
        return .delta(content)
    }

    public static func extractErrorMessage(from data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errDict = obj["error"] as? [String: Any],
               let msg = errDict["message"] as? String,
               !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return msg.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let errStr = obj["error"] as? String, !errStr.isEmpty {
                return errStr
            }
            if let msg = obj["message"] as? String, !msg.isEmpty {
                return msg
            }
            if let detail = obj["detail"] as? String, !detail.isEmpty {
                return detail
            }
        }
        let raw = String(data: data.prefix(320), encoding: .utf8) ?? ""
        return raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func validatedOpenAIEndpoint(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        let blockedHosts: Set<String> = [
            "169.254.169.254",
            "metadata.google.internal",
            "metadata.goog"
        ]
        if blockedHosts.contains(host) {
            return nil
        }
        return url
    }

    public static func parseOpenAIResponse(_ data: Data) throws -> String {
        struct Message: Decodable {
            let content: String?
        }
        struct Choice: Decodable {
            let message: Message?
        }
        struct Payload: Decodable {
            let choices: [Choice]?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let content = payload.choices?.first?.message?.content?.trimmingCharacters(in: .whitespacesAndNewlines),
              !content.isEmpty else {
            throw TranslationServiceError.parseError("LLM 返回空内容")
        }
        return content
    }

    // MARK: - Apple Native System Translation (macOS 26+)

    private func translateWithAppleSystem(
        text: String,
        from source: SpokenLanguage,
        to target: SpokenLanguage
    ) async throws -> String {
        #if canImport(Translation)
        guard #available(macOS 26.0, *) else {
            throw TranslationServiceError.appleLanguagePackNotInstalled
        }
        let sourceLang = Locale.Language(identifier: source.localeIdentifier)
        let targetLang = Locale.Language(identifier: target.localeIdentifier)
        let availability = LanguageAvailability()
        let status = await availability.status(from: sourceLang, to: targetLang)
        guard status == .installed else {
            throw TranslationServiceError.appleLanguagePackNotInstalled
        }
        let session = TranslationSession(installedSource: sourceLang, target: targetLang)
        let response = try await session.translate(text)
        return response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        throw TranslationServiceError.appleLanguagePackNotInstalled
        #endif
    }
}
