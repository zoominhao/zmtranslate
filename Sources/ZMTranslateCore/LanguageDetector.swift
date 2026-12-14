import Foundation

/// Handles Chinese/English direction detection and Whisper hallucination cleanup.
public enum LanguageDetector {
    private static let exactHallucinations: Set<String> = [
        "thank you",
        "thank you.",
        "thank you!",
        "thanks for watching",
        "thanks for watching.",
        "thanks for watching!",
        "thank you for watching",
        "thank you for watching.",
        "subscribe",
        "you",
        "bye",
        "bye.",
        "goodbye",
        "silence",
        "music",
        "applause",
        "谢谢观看",
        "谢谢大家",
        "感谢观看",
        "请不吝点赞订阅转发打赏支持明镜与点点栏目",
        "字幕由amara.org社区提供",
        "字幕由索兰娅提供",
        "优优独播剧场",
        "mbc 뉴스",
        "ご視聴ありがとうございました",
        "字幕提供",
        "谢谢",
        "嗯",
        "啊"
    ]

    private static let hallucinationSubstrings: [String] = [
        "amara.org",
        "请不吝点赞",
        "字幕由",
        "优优独播剧场",
        "subtitles by",
        "transcribed by",
        "mbc 뉴스",
        "blank_audio"
    ]

    /// Removes Whisper non-speech bracket markers and trims whitespace.
    public static func cleanTranscript(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\n", with: " ")
        // Remove [BLANK_AUDIO], (music), 【音乐】, etc.
        let patterns = [
            "\\[[^\\]]*\\]",
            "\\([^\\)]*\\)",
            "【[^】]*】",
            "（[^）]*）",
            "♪[^♪]*♪?"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
            }
        }
        // Collapse repeated whitespace
        let components = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return components.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Detects whether a Whisper transcript is almost certainly a silence/noise hallucination.
    public static func isLikelyHallucination(_ cleanedText: String, avgNoSpeechProb: Double? = nil) -> Bool {
        let trimmed = cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }

        // Must contain at least one meaningful letter or CJK character
        let meaningfulCount = trimmed.unicodeScalars.filter { scalar in
            isCJK(scalar) || isLatinLetter(scalar) || CharacterSet.decimalDigits.contains(scalar)
        }.count
        if meaningfulCount == 0 { return true }

        let lowered = trimmed.lowercased()
        let strippedPunct = lowered.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))

        if exactHallucinations.contains(lowered) || exactHallucinations.contains(strippedPunct) {
            return true
        }

        for marker in hallucinationSubstrings {
            if lowered.contains(marker) {
                return true
            }
        }

        // Reject high no_speech_prob for short utterances
        if let prob = avgNoSpeechProb, prob > 0.78 && trimmed.count < 24 {
            return true
        }

        // Reject degenerate token repetition like "啊啊啊啊啊啊" or "the the the the the"
        if isDegenerateRepetition(trimmed) {
            return true
        }

        return false
    }

    /// Resolves (source, target) language pair based on mode, script statistics, and Whisper's detected language.
    public static func resolveDirection(
        text: String,
        whisperLanguage: String?,
        mode: TranslationDirectionMode
    ) -> (source: SpokenLanguage, target: SpokenLanguage) {
        switch mode {
        case .zhToEn:
            return (.zh, .en)
        case .enToZh:
            return (.en, .zh)
        case .auto:
            let stats = scriptStats(text)
            let total = stats.cjk + stats.latin
            if stats.cjk >= 2 && total > 0 {
                let cjkRatio = Double(stats.cjk) / Double(total)
                // Chinese sentences frequently include English terms/acronyms ("这个 API 怎么调")
                if cjkRatio >= 0.20 {
                    return (.zh, .en)
                }
            }
            if stats.latin >= 3 && stats.cjk == 0 {
                return (.en, .zh)
            }
            if let lang = whisperLanguage?.lowercased() {
                if lang == "zh" || lang == "chinese" || lang.hasPrefix("zh-") {
                    return (.zh, .en)
                }
                if lang == "en" || lang == "english" || lang.hasPrefix("en-") {
                    return (.en, .zh)
                }
            }
            if stats.cjk > 0 {
                return (.zh, .en)
            }
            return (.en, .zh)
        }
    }

    public static func scriptStats(_ text: String) -> (cjk: Int, latin: Int) {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                cjk += 1
            } else if isLatinLetter(scalar) {
                latin += 1
            }
        }
        return (cjk, latin)
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    private static func isLatinLetter(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }

    private static func isDegenerateRepetition(_ text: String) -> Bool {
        let chars = Array(text)
        if chars.count >= 6 {
            let unique = Set(chars.filter { !$0.isWhitespace })
            if unique.count == 1 {
                return true
            }
        }
        let words = text.lowercased().split(separator: " ")
        if words.count >= 5 {
            let uniqueWords = Set(words)
            if uniqueWords.count == 1 {
                return true
            }
        }
        return false
    }
}
