import Foundation

public enum AudioSourceMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case micOnly
    case micAndSystem
    case systemOnly

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .micOnly: return "仅麦克风"
        case .micAndSystem: return "麦克风+系统音"
        case .systemOnly: return "仅系统音"
        }
    }

    public var menuTitle: String {
        switch self {
        case .micOnly: return "仅麦克风（单轨 + 声纹区分）"
        case .micAndSystem: return "麦克风 + 系统声音（戴耳机开会推荐）"
        case .systemOnly: return "仅系统声音（看视频 / 听讲座）"
        }
    }

    public var iconName: String {
        switch self {
        case .micOnly: return "mic.fill"
        case .micAndSystem: return "headphones"
        case .systemOnly: return "speaker.wave.2.fill"
        }
    }
}

public enum ReplyToneStyle: String, CaseIterable, Identifiable, Sendable {
    case polite
    case concise
    case followUp

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .polite: return "更委婉"
        case .concise: return "更简短"
        case .followUp: return "反问确认"
        }
    }

    public var instruction: String {
        switch self {
        case .polite:
            return "语气更礼貌委婉、留有缓冲余地，适合跨团队沟通或向上汇报。"
        case .concise:
            return "极度简短直接，每条不超过 12 个英文单词，方便一秒开口。"
        case .followUp:
            return "通过礼貌的反问或追问进一步确认对方的需求、边界或时间节点。"
        }
    }
}

public enum TranslationPolicy: String, CaseIterable, Codable, Identifiable, Sendable {
    case both
    case onlyEnToZh
    case onlyZhToEn
    case none

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .both: return "中英互转"
        case .onlyEnToZh: return "仅英→中"
        case .onlyZhToEn: return "仅中→英"
        case .none: return "不翻译"
        }
    }

    public var menuTitle: String {
        switch self {
        case .both: return "中英互转（听到中英都翻译）"
        case .onlyEnToZh: return "仅英→中（听到中文只记录）"
        case .onlyZhToEn: return "仅中→英（听到英文只记录）"
        case .none: return "不翻译（全部仅记录）"
        }
    }

    /// Returns whether an utterance detected as `detectedSource` should be sent to the translation engine.
    public func shouldTranslate(detectedSource: SpokenLanguage) -> Bool {
        switch self {
        case .both:
            return true
        case .onlyEnToZh:
            return detectedSource == .en
        case .onlyZhToEn:
            return detectedSource == .zh
        case .none:
            return false
        }
    }
}

public enum TranslationDirectionMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto
    case zhToEn
    case enToZh

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .auto: return "自动"
        case .zhToEn: return "中→英"
        case .enToZh: return "英→中"
        }
    }

    public var fullLabel: String {
        switch self {
        case .auto: return "自动检测（中英互转）"
        case .zhToEn: return "仅 中文 → 英文"
        case .enToZh: return "仅 英文 → 中文"
        }
    }

    public var whisperLanguageParam: String {
        switch self {
        case .auto: return "auto"
        case .zhToEn: return "zh"
        case .enToZh: return "en"
        }
    }
}

public enum SpokenLanguage: String, Codable, Equatable, Sendable {
    case zh
    case en

    public var opposite: SpokenLanguage {
        self == .zh ? .en : .zh
    }

    public var displayName: String {
        self == .zh ? "中" : "英"
    }

    public var googleCode: String {
        self == .zh ? "zh-CN" : "en"
    }

    public var myMemoryCode: String {
        self == .zh ? "zh-CN" : "en-US"
    }

    public var localeIdentifier: String {
        self == .zh ? "zh-Hans" : "en-US"
    }
}

public enum TranslationEngineKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case openAICompatible
    case googleFree
    case myMemory
    case appleSystem

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAICompatible: return "OpenAI 兼容 API（支持自定义代理）"
        case .googleFree: return "Google 翻译（免 Key）"
        case .myMemory: return "MyMemory（免 Key）"
        case .appleSystem: return "Apple 原生系统翻译"
        }
    }

    public var shortName: String {
        switch self {
        case .openAICompatible: return "OpenAI API"
        case .googleFree: return "Google"
        case .myMemory: return "MyMemory"
        case .appleSystem: return "Apple"
        }
    }
}

public struct CustomAPIProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var baseURL: String
    public var apiKey: String
    public var model: String
    public var presetModels: [String]

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        apiKey: String = "",
        model: String,
        presetModels: [String] = []
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.presetModels = presetModels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "自定义配置"
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://api.openai.com/v1"
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? "gpt-4o-mini"
        presetModels = try c.decodeIfPresent([String].self, forKey: .presetModels) ?? []
    }
}

public enum SpeakerRole: String, Codable, Equatable, Sendable {
    case me
    case other
    case unknown

    public var displayName: String {
        switch self {
        case .me: return "我"
        case .other: return "对方"
        case .unknown: return "未识别"
        }
    }

    public var toggled: SpeakerRole {
        switch self {
        case .me: return .other
        case .other, .unknown: return .me
        }
    }
}

public struct ReplySuggestion: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let style: String
    public let zh: String
    public let en: String

    public init(id: UUID = UUID(), style: String, zh: String, en: String) {
        self.id = id
        self.style = style
        self.zh = zh
        self.en = en
    }
}

public struct ReplyHint: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let entryID: UUID
    public let questionIntent: String
    public let suggestions: [ReplySuggestion]
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        entryID: UUID,
        questionIntent: String,
        suggestions: [ReplySuggestion],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.entryID = entryID
        self.questionIntent = questionIntent
        self.suggestions = suggestions
        self.createdAt = createdAt
    }
}

public struct TranscriptEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let sourceLanguage: SpokenLanguage
    public let targetLanguage: SpokenLanguage
    public let sourceText: String
    public let translatedText: String
    public let engineLabel: String
    public let latencyMs: Int
    public var speaker: SpeakerRole
    public var voiceprintScore: Float?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        sourceLanguage: SpokenLanguage,
        targetLanguage: SpokenLanguage,
        sourceText: String,
        translatedText: String,
        engineLabel: String,
        latencyMs: Int,
        speaker: SpeakerRole = .unknown,
        voiceprintScore: Float? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.engineLabel = engineLabel
        self.latencyMs = latencyMs
        self.speaker = speaker
        self.voiceprintScore = voiceprintScore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        timestamp = try c.decode(Date.self, forKey: .timestamp)
        sourceLanguage = try c.decode(SpokenLanguage.self, forKey: .sourceLanguage)
        targetLanguage = try c.decode(SpokenLanguage.self, forKey: .targetLanguage)
        sourceText = try c.decode(String.self, forKey: .sourceText)
        translatedText = try c.decode(String.self, forKey: .translatedText)
        engineLabel = try c.decode(String.self, forKey: .engineLabel)
        latencyMs = try c.decode(Int.self, forKey: .latencyMs)
        speaker = try c.decodeIfPresent(SpeakerRole.self, forKey: .speaker) ?? .unknown
        voiceprintScore = try c.decodeIfPresent(Float.self, forKey: .voiceprintScore)
    }

    public var directionBadge: String {
        if translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sourceLanguage.displayName
        }
        return "\(sourceLanguage.displayName)→\(targetLanguage.displayName)"
    }
}

public struct LiveDraft: Equatable, Sendable {
    public let generation: Int
    public let sourceLanguage: SpokenLanguage
    public let targetLanguage: SpokenLanguage
    public let sourceText: String
    public let translatedText: String
    public let isTranslating: Bool
    public let translationEnabled: Bool

    public init(
        generation: Int,
        sourceLanguage: SpokenLanguage,
        targetLanguage: SpokenLanguage,
        sourceText: String,
        translatedText: String,
        isTranslating: Bool,
        translationEnabled: Bool = true
    ) {
        self.generation = generation
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.isTranslating = isTranslating
        self.translationEnabled = translationEnabled
    }

    public var directionBadge: String {
        if !translationEnabled {
            return sourceLanguage.displayName
        }
        return "\(sourceLanguage.displayName)→\(targetLanguage.displayName)"
    }
}

public struct WhisperModelOption: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let sizeBytes: Int64

    public init(name: String, path: String, sizeBytes: Int64) {
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
    }

    public var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: sizeBytes)
    }
}

public enum ServerStatus: Equatable, Sendable {
    case stopped
    case starting(String)
    case ready(modelName: String)
    case error(String)

    public var label: String {
        switch self {
        case .stopped: return "本地语音转字未启动"
        case .starting(let msg): return msg
        case .ready(let model): return "本地语音转字 · \(model)"
        case .error(let err): return "语音引擎错误: \(err)"
        }
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public struct AudioInputDevice: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { uid }
    public let deviceID: UInt32
    public let uid: String
    public let name: String
    public let isDefault: Bool

    public init(deviceID: UInt32, uid: String, name: String, isDefault: Bool) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public static let defaultOpenAIPresetModels: [String] = [
        "gpt-4o-mini",
        "gpt-4.1-mini",
        "gpt-4.1",
        "deepseek-chat"
    ]

    public var directionMode: TranslationDirectionMode = .auto
    public var translationPolicy: TranslationPolicy = .both
    public var translationEnabled: Bool = true
    public var audioSourceMode: AudioSourceMode = .micOnly
    public var engineKind: TranslationEngineKind = .googleFree
    public var selectedDeviceUID: String = ""
    public var whisperModelPath: String = ""
    public var vadThreshold: Float = 0.014
    public var silenceTimeoutSec: Double = 0.55
    public var partialIntervalSec: Double = 0.55
    public var maxSegmentSec: Double = 14.0
    public var alwaysOnTop: Bool = true
    public var windowOpacity: Double = 0.94
    public var fontSize: Double = 16.0
    public var compactMode: Bool = false
    public var showOriginalText: Bool = true
    public var openAIBaseURL: String = "https://api.openai.com/v1"
    public var openAIAPIKey: String = ""
    public var openAIModel: String = "gpt-4o-mini"
    public var openAIPresetModels: [String] = AppSettings.defaultOpenAIPresetModels
    public var customProfiles: [CustomAPIProfile] = []
    public var selectedProfileID: UUID? = nil
    public var enableSpeakerAndCoach: Bool = true
    public var voiceprintThreshold: Float = 0.38
    public var userProfileContext: String = ""
    public var globalGlossary: String = ""

    public init() {}

    /// Merges global glossary and session-specific reference context into one clean context block.
    public func combinedReferenceContext(sessionContext: String) -> String {
        let g = globalGlossary.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = sessionContext.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (g.isEmpty, s.isEmpty) {
        case (true, true): return ""
        case (false, true): return "[全局常用术语表]\n\(g)"
        case (true, false): return s
        case (false, false): return "[全局常用术语表]\n\(g)\n\n[本会话参考资料]\n\(s)"
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        directionMode = .auto
        let legacyEnabled = try c.decodeIfPresent(Bool.self, forKey: .translationEnabled) ?? true
        if let decodedPolicy = try c.decodeIfPresent(TranslationPolicy.self, forKey: .translationPolicy) {
            translationPolicy = decodedPolicy
        } else {
            translationPolicy = legacyEnabled ? .both : .none
        }
        translationEnabled = translationPolicy != .none
        audioSourceMode = try c.decodeIfPresent(AudioSourceMode.self, forKey: .audioSourceMode) ?? d.audioSourceMode
        if let rawEngine = try c.decodeIfPresent(String.self, forKey: .engineKind) {
            engineKind = TranslationEngineKind(rawValue: rawEngine) ?? .openAICompatible
        } else {
            engineKind = d.engineKind
        }
        selectedDeviceUID = try c.decodeIfPresent(String.self, forKey: .selectedDeviceUID) ?? d.selectedDeviceUID
        whisperModelPath = try c.decodeIfPresent(String.self, forKey: .whisperModelPath) ?? d.whisperModelPath
        vadThreshold = try c.decodeIfPresent(Float.self, forKey: .vadThreshold) ?? d.vadThreshold
        silenceTimeoutSec = try c.decodeIfPresent(Double.self, forKey: .silenceTimeoutSec) ?? d.silenceTimeoutSec
        partialIntervalSec = try c.decodeIfPresent(Double.self, forKey: .partialIntervalSec) ?? d.partialIntervalSec
        maxSegmentSec = try c.decodeIfPresent(Double.self, forKey: .maxSegmentSec) ?? d.maxSegmentSec
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? d.alwaysOnTop
        windowOpacity = try c.decodeIfPresent(Double.self, forKey: .windowOpacity) ?? d.windowOpacity
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        compactMode = try c.decodeIfPresent(Bool.self, forKey: .compactMode) ?? d.compactMode
        showOriginalText = try c.decodeIfPresent(Bool.self, forKey: .showOriginalText) ?? d.showOriginalText
        openAIBaseURL = try c.decodeIfPresent(String.self, forKey: .openAIBaseURL) ?? d.openAIBaseURL
        openAIAPIKey = try c.decodeIfPresent(String.self, forKey: .openAIAPIKey) ?? d.openAIAPIKey
        openAIModel = try c.decodeIfPresent(String.self, forKey: .openAIModel) ?? d.openAIModel
        openAIPresetModels = try c.decodeIfPresent([String].self, forKey: .openAIPresetModels) ?? d.openAIPresetModels
        customProfiles = try c.decodeIfPresent([CustomAPIProfile].self, forKey: .customProfiles) ?? d.customProfiles
        selectedProfileID = try c.decodeIfPresent(UUID.self, forKey: .selectedProfileID)
        enableSpeakerAndCoach = try c.decodeIfPresent(Bool.self, forKey: .enableSpeakerAndCoach) ?? d.enableSpeakerAndCoach
        voiceprintThreshold = try c.decodeIfPresent(Float.self, forKey: .voiceprintThreshold) ?? d.voiceprintThreshold
        userProfileContext = try c.decodeIfPresent(String.self, forKey: .userProfileContext) ?? d.userProfileContext
        globalGlossary = try c.decodeIfPresent(String.self, forKey: .globalGlossary) ?? d.globalGlossary
    }

    public var activeProfile: CustomAPIProfile? {
        guard let selectedProfileID else { return nil }
        return customProfiles.first(where: { $0.id == selectedProfileID })
    }

    public mutating func selectProfile(_ profileID: UUID?) {
        selectedProfileID = profileID
        guard let profileID,
              let profile = customProfiles.first(where: { $0.id == profileID }) else {
            return
        }
        openAIBaseURL = profile.baseURL
        openAIAPIKey = profile.apiKey
        openAIModel = profile.model
        if !profile.presetModels.isEmpty {
            openAIPresetModels = profile.presetModels
        }
    }

    /// Keeps the currently selected profile synchronized when the user edits Base URL, API Key, or Model.
    public mutating func syncActiveProfileFromFields() {
        guard let selectedProfileID,
              let idx = customProfiles.firstIndex(where: { $0.id == selectedProfileID }) else {
            return
        }
        customProfiles[idx].baseURL = openAIBaseURL
        customProfiles[idx].apiKey = openAIAPIKey
        customProfiles[idx].model = openAIModel
        customProfiles[idx].presetModels = openAIPresetModels
    }

    @discardableResult
    public mutating func saveCurrentAsProfile(named rawName: String) -> CustomAPIProfile {
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedName.isEmpty ? "自定义配置 \(customProfiles.count + 1)" : trimmedName
        let profile = CustomAPIProfile(
            name: name,
            baseURL: openAIBaseURL,
            apiKey: openAIAPIKey,
            model: openAIModel,
            presetModels: openAIPresetModels
        )
        customProfiles.append(profile)
        selectedProfileID = profile.id
        return profile
    }

    public mutating func deleteSelectedProfile() {
        guard let selectedProfileID else { return }
        customProfiles.removeAll { $0.id == selectedProfileID }
        self.selectedProfileID = customProfiles.first?.id
        if let nextID = self.selectedProfileID {
            selectProfile(nextID)
        }
    }

    public var activeTranslatorLabel: String {
        switch engineKind {
        case .openAICompatible:
            let m = openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let modelName = m.isEmpty ? "OpenAI API" : m
            if let profileName = activeProfile?.name, !profileName.isEmpty {
                return "\(profileName)(\(modelName))"
            }
            return modelName
        default:
            return engineKind.shortName
        }
    }

    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ZMTranslate", isDirectory: true)
    }

    public static var modelsDirectory: URL {
        appSupportDirectory.appendingPathComponent("models", isDirectory: true)
    }

    public static var settingsFileURL: URL {
        appSupportDirectory.appendingPathComponent("settings.json")
    }

    public static func load() -> AppSettings {
        let url = settingsFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func save() {
        let dir = Self.appSupportDirectory
        let url = Self.settingsFileURL
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(self)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Non-fatal persistence failure
        }
    }
}
