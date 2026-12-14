import Foundation

public struct TranslationSessionRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date
    public var entries: [TranscriptEntry]
    public var referenceContext: String
    public var summaryMarkdown: String?
    public var summaryUpdatedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        entries: [TranscriptEntry] = [],
        referenceContext: String = "",
        summaryMarkdown: String? = nil,
        summaryUpdatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.entries = entries
        self.referenceContext = referenceContext
        self.summaryMarkdown = summaryMarkdown
        self.summaryUpdatedAt = summaryUpdatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        entries = try c.decodeIfPresent([TranscriptEntry].self, forKey: .entries) ?? []
        referenceContext = try c.decodeIfPresent(String.self, forKey: .referenceContext) ?? ""
        summaryMarkdown = try c.decodeIfPresent(String.self, forKey: .summaryMarkdown)
        summaryUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .summaryUpdatedAt)
    }

    public var hasReferenceContext: Bool {
        !referenceContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func defaultTitle(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return "会话 \(formatter.string(from: date))"
    }
}

public enum SessionExportScope: String, CaseIterable, Identifiable, Sendable {
    case summaryAndTranscript
    case summaryOnly
    case transcriptOnly

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .summaryAndTranscript: return "总结 + 完整双语记录"
        case .summaryOnly: return "仅 AI 总结"
        case .transcriptOnly: return "仅完整双语记录"
        }
    }
}

/// Persists topic-based translation sessions as individual JSON files with 0600 permissions.
public final class SessionStore {
    public let directoryURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directoryURL: URL = AppSettings.appSupportDirectory.appendingPathComponent("sessions", isDirectory: true)) {
        self.directoryURL = directoryURL
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public func loadAll() -> [TranslationSessionRecord] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var loaded: [TranslationSessionRecord] = []
        for url in urls where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let record = try? decoder.decode(TranslationSessionRecord.self, from: data) {
                loaded.append(record)
            }
        }
        return loaded.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func save(_ session: TranslationSessionRecord) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let fileURL = fileURL(for: session.id)
        let data = try encoder.encode(session)
        try data.write(to: fileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public func delete(id: UUID) throws {
        let url = fileURL(for: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    public enum SearchHitTarget: Equatable, Sendable {
        case summary(lineIndex: Int)
        case transcript(entryID: UUID)
        case reference
        case title
    }

    public struct SearchMatch: Identifiable, Equatable, Sendable {
        public var id: UUID { session.id }
        public let session: TranslationSessionRecord
        public let matchCount: Int
        public let snippet: String?
        public let hits: [SearchHitTarget]

        public init(
            session: TranslationSessionRecord,
            matchCount: Int,
            snippet: String?,
            hits: [SearchHitTarget] = []
        ) {
            self.session = session
            self.matchCount = matchCount
            self.snippet = snippet
            self.hits = hits
        }
    }

    /// Full-text search across session titles, reference materials, AI summaries, and all bilingual entries,
    /// returning ordered hit targets so the UI can jump directly to each match.
    public static func searchSessions(_ sessions: [TranslationSessionRecord], query: String) -> [SearchMatch] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return sessions.map { SearchMatch(session: $0, matchCount: 0, snippet: nil, hits: []) }
        }

        var results: [SearchMatch] = []
        for session in sessions {
            var hits: [SearchHitTarget] = []
            var firstSnippet: String?

            if let summary = session.summaryMarkdown {
                let lines = summary.components(separatedBy: .newlines)
                for (lineIdx, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(q) {
                    hits.append(.summary(lineIndex: lineIdx))
                    if firstSnippet == nil {
                        firstSnippet = extractSnippet(from: line, query: q, prefix: "总结: ")
                    }
                }
            }

            for entry in session.entries {
                if entry.sourceText.localizedCaseInsensitiveContains(q) {
                    hits.append(.transcript(entryID: entry.id))
                    if firstSnippet == nil {
                        firstSnippet = extractSnippet(from: entry.sourceText, query: q, prefix: "")
                    }
                } else if entry.translatedText.localizedCaseInsensitiveContains(q) {
                    hits.append(.transcript(entryID: entry.id))
                    if firstSnippet == nil {
                        firstSnippet = extractSnippet(from: entry.translatedText, query: q, prefix: "")
                    }
                }
            }

            if session.referenceContext.localizedCaseInsensitiveContains(q) {
                hits.append(.reference)
                if firstSnippet == nil {
                    firstSnippet = extractSnippet(from: session.referenceContext, query: q, prefix: "资料: ")
                }
            }

            if session.title.localizedCaseInsensitiveContains(q), hits.isEmpty {
                hits.append(.title)
            }

            if !hits.isEmpty {
                results.append(
                    SearchMatch(
                        session: session,
                        matchCount: hits.count,
                        snippet: firstSnippet,
                        hits: hits
                    )
                )
            }
        }
        return results
    }

    private static func extractSnippet(from text: String, query: String, prefix: String) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
        guard let range = singleLine.range(of: query, options: .caseInsensitive) else {
            return prefix + String(singleLine.prefix(48))
        }
        let start = singleLine.index(range.lowerBound, offsetBy: -14, limitedBy: singleLine.startIndex) ?? singleLine.startIndex
        let end = singleLine.index(range.upperBound, offsetBy: 28, limitedBy: singleLine.endIndex) ?? singleLine.endIndex
        let lead = start > singleLine.startIndex ? "…" : ""
        let trail = end < singleLine.endIndex ? "…" : ""
        return "\(prefix)\(lead)\(singleLine[start..<end])\(trail)"
    }

    public static func formatExport(
        session: TranslationSessionRecord,
        scope: SessionExportScope,
        asMarkdown: Bool
    ) -> String {
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd HH:mm"
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm:ss"

        if asMarkdown {
            var lines: [String] = [
                "# \(session.title)",
                "",
                "- **创建时间**：\(dateFmt.string(from: session.createdAt))",
                "- **最近更新**：\(dateFmt.string(from: session.updatedAt))",
                "- **对话条数**：\(session.entries.count)",
                ""
            ]

            if scope == .summaryOnly || scope == .summaryAndTranscript {
                lines.append("## AI 会话总结")
                lines.append("")
                if let summary = session.summaryMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !summary.isEmpty {
                    lines.append(summary)
                } else {
                    lines.append("_尚未生成 AI 总结。_")
                }
                lines.append("")
            }

            if scope == .transcriptOnly || scope == .summaryAndTranscript {
                lines.append("## 完整双语记录")
                lines.append("")
                if session.entries.isEmpty {
                    lines.append("_暂无录制记录。_")
                } else {
                    for entry in session.entries {
                        let ts = timeFmt.string(from: entry.timestamp)
                        let speakerPrefix = entry.speaker == .unknown ? "" : "[\(entry.speaker.displayName)] "
                        lines.append("### [\(ts)] \(speakerPrefix)\(entry.directionBadge)")
                        if entry.translatedText.isEmpty {
                            lines.append("- \(entry.sourceText)")
                        } else {
                            lines.append("- **原文**：\(entry.sourceText)")
                            lines.append("- **译文**：\(entry.translatedText)")
                        }
                        lines.append("")
                    }
                }
            }
            return lines.joined(separator: "\n")
        } else {
            var blocks: [String] = [
                "主题：\(session.title)",
                "时间：\(dateFmt.string(from: session.createdAt)) ~ \(dateFmt.string(from: session.updatedAt))（共 \(session.entries.count) 条）"
            ]
            if scope == .summaryOnly || scope == .summaryAndTranscript {
                let summary = session.summaryMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "（尚未生成 AI 总结）"
                blocks.append("=== AI 会话总结 ===\n\(summary)")
            }
            if scope == .transcriptOnly || scope == .summaryAndTranscript {
                let body = session.entries.map { entry in
                    let speakerPrefix = entry.speaker == .unknown ? "" : "[\(entry.speaker.displayName)] "
                    if entry.translatedText.isEmpty {
                        return "[\(timeFmt.string(from: entry.timestamp))] \(speakerPrefix)(\(entry.directionBadge))\n\(entry.sourceText)"
                    }
                    return "[\(timeFmt.string(from: entry.timestamp))] \(speakerPrefix)(\(entry.directionBadge))\n\(entry.sourceText)\n\(entry.translatedText)"
                }.joined(separator: "\n\n")
                blocks.append("=== 完整双语记录 ===\n\(body.isEmpty ? "（暂无录制记录）" : body)")
            }
            return blocks.joined(separator: "\n\n")
        }
    }

    private func fileURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).json")
    }
}
