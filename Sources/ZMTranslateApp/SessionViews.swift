import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZMTranslateCore

enum SessionDetailTab: String, CaseIterable, Identifiable {
    case summary
    case transcript
    case reference
    var id: String { rawValue }
}

/// Dedicated native window for managing topic sessions, editing reference context, generating AI summaries, and exporting reports.
struct SessionManagerView: View {
    @ObservedObject var coordinator: PipelineCoordinator
    @State private var selectedID: UUID?
    @State private var detailTab: SessionDetailTab
    @State private var searchQuery: String = ""
    @State private var activeHitIndex: Int = 0
    @State private var jumpNonce: Int = 0
    @State private var editingTitle: String = ""
    @State private var isRenaming: Bool = false
    @State private var copiedNotice: String?

    init(coordinator: PipelineCoordinator, initialTab: SessionDetailTab = .summary) {
        self.coordinator = coordinator
        _detailTab = State(initialValue: initialTab)
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredMatches: [SessionStore.SearchMatch] {
        SessionStore.searchSessions(coordinator.sessions, query: searchQuery)
    }

    private var selectedMatch: SessionStore.SearchMatch? {
        if let id = selectedID, let match = filteredMatches.first(where: { $0.session.id == id }) {
            return match
        }
        return filteredMatches.first
    }

    private var selectedSession: TranslationSessionRecord? {
        if let match = selectedMatch { return match.session }
        if let id = selectedID { return coordinator.sessions.first(where: { $0.id == id }) }
        return coordinator.sessions.first
    }

    private var currentHitTarget: SessionStore.SearchHitTarget? {
        guard !trimmedQuery.isEmpty, let hits = selectedMatch?.hits, !hits.isEmpty else { return nil }
        let safeIdx = min(max(0, activeHitIndex), hits.count - 1)
        return hits[safeIdx]
    }

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 220, idealWidth: 245, maxWidth: 290)

            detailPane
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 780, minHeight: 540)
        .onAppear {
            if selectedID == nil {
                selectedID = coordinator.activeSessionID ?? coordinator.sessions.first?.id
            }
        }
        .onChange(of: coordinator.activeSessionID) { _, newID in
            if selectedID == nil {
                selectedID = newID
            }
        }
        .onChange(of: searchQuery) { _, _ in
            if !trimmedQuery.isEmpty {
                if let first = filteredMatches.first,
                   !filteredMatches.contains(where: { $0.session.id == selectedID }) {
                    selectedID = first.session.id
                }
                jumpToHit(index: 0)
            }
        }
        .onChange(of: selectedID) { _, _ in
            if !trimmedQuery.isEmpty {
                jumpToHit(index: 0)
            }
        }
    }

    private func jumpToHit(index: Int) {
        guard let hits = selectedMatch?.hits, !hits.isEmpty else { return }
        let wrapped = ((index % hits.count) + hits.count) % hits.count
        activeHitIndex = wrapped
        let target = hits[wrapped]
        switch target {
        case .summary:
            detailTab = .summary
        case .transcript:
            detailTab = .transcript
        case .reference:
            detailTab = .reference
        case .title:
            break
        }
        jumpNonce &+= 1
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("会话主题")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    pickAndImportMediaFile()
                } label: {
                    Image(systemName: "waveform.badge.plus")
                }
                .buttonStyle(.borderless)
                .disabled(coordinator.isImportingMedia)
                .help("导入音视频文件（m4a / mp3 / wav / mp4）离线转写并生成主题")

                Button {
                    let created = coordinator.createSession(title: TranslationSessionRecord.defaultTitle())
                    selectedID = created.id
                    editingTitle = created.title
                    isRenaming = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("新建会话主题")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // Full-text search box across all sessions
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("搜索主题、对话或总结…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            if coordinator.isImportingMedia {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(coordinator.mediaImportProgress)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            } else if let importErr = coordinator.mediaImportError {
                HStack(spacing: 4) {
                    Text(importErr)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        coordinator.mediaImportError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }

            Divider()

            if filteredMatches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: searchQuery.isEmpty ? "folder.badge.plus" : "magnifyingglass")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text(searchQuery.isEmpty ? "暂无会话主题" : "没有匹配的会话")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(searchQuery.isEmpty ? "点击主窗口「开始」或右上角导入录音文件。" : "换个关键词试试。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedID) {
                    ForEach(filteredMatches) { match in
                        let session = match.session
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                if coordinator.isListening && coordinator.activeSessionID == session.id {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 7, height: 7)
                                }
                                Text(session.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                if match.matchCount > 0 {
                                    Text("\(match.matchCount) 命中")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                                }
                                if session.hasReferenceContext {
                                    Image(systemName: "doc.text.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.green)
                                        .help("已录入参考资料")
                                }
                                if session.summaryMarkdown != nil {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.orange)
                                        .help("已生成 AI 总结")
                                }
                            }
                            if let snippet = match.snippet {
                                Text(snippet)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            HStack {
                                Text("\(session.entries.count) 条")
                                Text("·")
                                Text(session.updatedAt.formatted(date: .abbreviated, time: .shortened))
                            }
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .tag(session.id)
                        .contextMenu {
                            Button("继续此主题录制") {
                                selectedID = session.id
                                Task { await coordinator.startRecordingExistingSession(id: session.id) }
                            }
                            Button("编辑参考资料") {
                                selectedID = session.id
                                detailTab = .reference
                            }
                            Button("重命名") {
                                selectedID = session.id
                                editingTitle = session.title
                                isRenaming = true
                            }
                            Divider()
                            Button("删除会话", role: .destructive) {
                                coordinator.deleteSession(id: session.id)
                                if selectedID == session.id {
                                    selectedID = coordinator.sessions.first?.id
                                }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let session = selectedSession {
            VStack(spacing: 0) {
                detailHeader(session)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                Divider()

                if !trimmedQuery.isEmpty, let hits = selectedMatch?.hits, !hits.isEmpty {
                    searchJumpBar(hits: hits)
                    Divider()
                }

                if let err = coordinator.summaryError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            coordinator.summaryError = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
                }

                switch detailTab {
                case .summary:
                    summaryTabContent(session)
                case .transcript:
                    transcriptTabContent(session)
                case .reference:
                    referenceTabContent(session)
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
                Text("选择一个会话主题以查看记录、录入参考资料或生成 AI 总结")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ session: TranslationSessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if isRenaming {
                    TextField("主题名称", text: $editingTitle)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 280)
                        .onSubmit {
                            coordinator.renameSession(id: session.id, newTitle: editingTitle)
                            isRenaming = false
                        }
                    Button("保存") {
                        coordinator.renameSession(id: session.id, newTitle: editingTitle)
                        isRenaming = false
                    }
                    .buttonStyle(.borderedProminent)
                    Button("取消") { isRenaming = false }
                } else {
                    Text(session.title)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Button {
                        editingTitle = session.title
                        isRenaming = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .help("重命名主题")
                }

                Spacer()

                if let notice = copiedNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                Button {
                    if coordinator.isListening && coordinator.activeSessionID == session.id {
                        coordinator.stopListening()
                    } else {
                        Task { await coordinator.startRecordingExistingSession(id: session.id) }
                    }
                } label: {
                    Label(
                        coordinator.isListening && coordinator.activeSessionID == session.id ? "停止录制" : "继续录制",
                        systemImage: coordinator.isListening && coordinator.activeSessionID == session.id ? "stop.fill" : "mic.fill"
                    )
                }
                .buttonStyle(.bordered)

                let isSummarizing = coordinator.summarizingSessionID == session.id
                Button {
                    detailTab = .summary
                    Task { await coordinator.summarizeSession(id: session.id) }
                } label: {
                    if isSummarizing {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text("正在整理…")
                        }
                    } else {
                        Label(
                            session.summaryMarkdown == nil ? "AI 自动整理总结" : "重新生成总结",
                            systemImage: "sparkles"
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSummarizing || session.entries.isEmpty)

                Menu {
                    Button("导出总结 + 完整记录 (Markdown)…") {
                        saveExportFile(session: session, scope: .summaryAndTranscript, asMarkdown: true)
                    }
                    Button("仅导出 AI 总结 (Markdown)…") {
                        saveExportFile(session: session, scope: .summaryOnly, asMarkdown: true)
                    }
                    .disabled(session.summaryMarkdown == nil)
                    Button("仅导出双语记录 (Markdown)…") {
                        saveExportFile(session: session, scope: .transcriptOnly, asMarkdown: true)
                    }
                    Divider()
                    Button("导出总结 + 完整记录 (TXT)…") {
                        saveExportFile(session: session, scope: .summaryAndTranscript, asMarkdown: false)
                    }
                    Divider()
                    Button("复制 AI 总结") {
                        if let text = session.summaryMarkdown {
                            copyWithNotice(text, label: "已复制总结")
                        }
                    }
                    .disabled(session.summaryMarkdown == nil)
                    Button("复制总结 + 完整记录") {
                        let text = coordinator.exportSession(id: session.id, scope: .summaryAndTranscript, asMarkdown: true)
                        copyWithNotice(text, label: "已复制全部")
                    }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .disabled(session.entries.isEmpty && session.summaryMarkdown == nil)
            }

            HStack {
                Picker("", selection: $detailTab) {
                    Text("AI 整理总结").tag(SessionDetailTab.summary)
                    Text("双语记录 (\(session.entries.count))").tag(SessionDetailTab.transcript)
                    Text(session.hasReferenceContext ? "参考资料 ✓" : "参考资料").tag(SessionDetailTab.reference)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 340)

                Spacer()

                Text("创建于 \(session.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tabs

    private func referenceTabContent(_ session: TranslationSessionRecord) -> some View {
        let binding = Binding<String>(
            get: {
                coordinator.sessions.first(where: { $0.id == session.id })?.referenceContext ?? ""
            },
            set: { newValue in
                coordinator.updateSessionReferenceContext(id: session.id, text: newValue)
            }
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("录入本主题的背景资料、专有名词表、议程或文档，实时翻译、回答提示和 AI 总结都会自动参考（修改后自动保存）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    if let imported = ReferenceFileImporter.pickAndReadText() {
                        let existing = binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        binding.wrappedValue = existing.isEmpty ? imported : (existing + "\n\n" + imported)
                    }
                } label: {
                    Label("导入 TXT / MD / PDF", systemImage: "doc.badge.plus")
                }
                .controlSize(.small)

                if session.hasReferenceContext {
                    Button("清空", role: .destructive) {
                        binding.wrappedValue = ""
                    }
                    .controlSize(.small)
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: binding)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
                            )
                    )
                if binding.wrappedValue.isEmpty {
                    Text("示例：\n- 项目名：CloudSync，技术栈：Swift / Go / WebRTC\n- 本次会议目标：评审下周三实时音视频延迟优化方案\n- 关键指标：端到端延迟从 180ms 降到 120ms 以内")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.tertiary)
                        .padding(14)
                        .allowsHitTesting(false)
                }
            }

            HStack {
                Text("字数：\(binding.wrappedValue.count) 字（实时翻译参考前 900 字，回答提示与 AI 总结参考前 4,000 字）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(16)
    }

    private func summaryTabContent(_ session: TranslationSessionRecord) -> some View {
        let isSummarizing = coordinator.summarizingSessionID == session.id
        let displayText: String? = isSummarizing
            ? (coordinator.summaryStreamDraft.isEmpty ? "正在分析本主题全部双语记录并整理要点…" : coordinator.summaryStreamDraft)
            : session.summaryMarkdown

        return Group {
            if let markdown = displayText, !markdown.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if let updated = session.summaryUpdatedAt, !isSummarizing {
                                Text("最近生成：\(updated.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.bottom, 4)
                            }
                            let lines = markdown.components(separatedBy: .newlines)
                            ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                                let isFocusedHit: Bool = {
                                    if case .summary(let hitLine) = currentHitTarget {
                                        return hitLine == idx
                                    }
                                    return false
                                }()
                                Text(highlightedAttributed(line.isEmpty ? " " : line, query: trimmedQuery))
                                    .font(.system(size: 13.5))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, isFocusedHit ? 6 : 0)
                                    .padding(.vertical, isFocusedHit ? 3 : 0)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(isFocusedHit ? Color.yellow.opacity(0.18) : Color.clear)
                                    )
                                    .id("summary-line-\(idx)")
                            }
                        }
                        .padding(18)
                    }
                    .onAppear {
                        scrollSummaryIfNeeded(proxy: proxy)
                    }
                    .onChange(of: jumpNonce) { _, _ in
                        scrollSummaryIfNeeded(proxy: proxy)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text(session.entries.isEmpty ? "该主题还没有录制内容" : "尚未为「\(session.title)」生成 AI 总结")
                        .font(.headline)
                    Text("AI 会结合你录入的参考资料与本主题双语记录，提炼为核心概要、关键讨论要点、待办事项与双语术语。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                    if !session.entries.isEmpty {
                        Button {
                            Task { await coordinator.summarizeSession(id: session.id) }
                        } label: {
                            Label("立即 AI 自动整理总结", systemImage: "sparkles")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func transcriptTabContent(_ session: TranslationSessionRecord) -> some View {
        Group {
            if session.entries.isEmpty {
                VStack(spacing: 8) {
                    Text("该主题暂无双语记录")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(session.entries) { entry in
                                let isFocusedHit: Bool = {
                                    if case .transcript(let hitID) = currentHitTarget {
                                        return hitID == entry.id
                                    }
                                    return false
                                }()
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        if entry.speaker != .unknown {
                                            Text(entry.speaker.displayName)
                                                .font(.system(size: 10, weight: .bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(
                                                    (entry.speaker == .me ? Color.teal : Color.orange).opacity(0.20),
                                                    in: Capsule()
                                                )
                                        }
                                        Text(entry.directionBadge)
                                            .font(.system(size: 10, weight: .semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                                        Text(entry.timestamp, style: .time)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        Text("· \(entry.engineLabel)")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.tertiary)
                                        Spacer()
                                    }
                                    if entry.translatedText.isEmpty {
                                        Text(highlightedAttributed(entry.sourceText, query: trimmedQuery))
                                            .font(.system(size: 14, weight: .medium))
                                            .textSelection(.enabled)
                                    } else {
                                        Text(highlightedAttributed(entry.sourceText, query: trimmedQuery))
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                        Text(highlightedAttributed(entry.translatedText, query: trimmedQuery))
                                            .font(.system(size: 14, weight: .medium))
                                            .textSelection(.enabled)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isFocusedHit ? Color.yellow.opacity(0.16) : Color.secondary.opacity(0.08))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(isFocusedHit ? Color.yellow.opacity(0.75) : Color.clear, lineWidth: 1.5)
                                        )
                                )
                                .id(entry.id)
                            }
                        }
                        .padding(16)
                    }
                    .onAppear {
                        scrollTranscriptIfNeeded(proxy: proxy)
                    }
                    .onChange(of: jumpNonce) { _, _ in
                        scrollTranscriptIfNeeded(proxy: proxy)
                    }
                }
            }
        }
    }

    // MARK: - Search Jump Bar & Highlighting Helpers

    private func searchJumpBar(hits: [SessionStore.SearchHitTarget]) -> some View {
        let safeIdx = min(max(0, activeHitIndex), hits.count - 1)
        let currentLabel: String = switch hits[safeIdx] {
        case .summary: "AI 总结"
        case .transcript: "双语记录"
        case .reference: "参考资料"
        case .title: "主题名称"
        }

        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text("关键词「\(trimmedQuery)」命中 \(safeIdx + 1) / \(hits.count)（\(currentLabel)）")
                .font(.system(size: 11.5, weight: .medium))
            Spacer()
            Button {
                jumpToHit(index: safeIdx - 1)
            } label: {
                Label("上一处", systemImage: "chevron.up")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 11))
            }
            .controlSize(.small)
            .disabled(hits.count <= 1)

            Button {
                jumpToHit(index: safeIdx + 1)
            } label: {
                Label("下一处", systemImage: "chevron.down")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 11))
            }
            .controlSize(.small)
            .disabled(hits.count <= 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.yellow.opacity(0.10))
    }

    private func scrollSummaryIfNeeded(proxy: ScrollViewProxy) {
        guard case .summary(let lineIdx) = currentHitTarget else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.22)) {
                proxy.scrollTo("summary-line-\(lineIdx)", anchor: .center)
            }
        }
    }

    private func scrollTranscriptIfNeeded(proxy: ScrollViewProxy) {
        guard case .transcript(let entryID) = currentHitTarget else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.22)) {
                proxy.scrollTo(entryID, anchor: .center)
            }
        }
    }

    private func highlightedAttributed(_ text: String, query: String) -> AttributedString {
        var attributed = AttributedString(text)
        guard !query.isEmpty else { return attributed }
        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart..<attributed.endIndex].range(of: query, options: .caseInsensitive) {
            attributed[range].backgroundColor = Color.yellow.opacity(0.45)
            attributed[range].foregroundColor = .primary
            searchStart = range.upperBound
        }
        return attributed
    }

    // MARK: - Helpers

    private func pickAndImportMediaFile() {
        let panel = NSOpenPanel()
        panel.title = "选择要离线转写与翻译的音视频文件"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .mpeg4Movie, .quickTimeMovie, .movie]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if let createdID = await coordinator.importMediaFile(url: url) {
                selectedID = createdID
                detailTab = .transcript
            }
        }
    }

    private func copyWithNotice(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedNotice = label
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedNotice == label { copiedNotice = nil }
        }
    }

    private func saveExportFile(
        session: TranslationSessionRecord,
        scope: SessionExportScope,
        asMarkdown: Bool
    ) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let safeTitle = session.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let ext = asMarkdown ? "md" : "txt"
        panel.nameFieldStringValue = "\(safeTitle).\(ext)"

        if panel.runModal() == .OK, let url = panel.url {
            let content = coordinator.exportSession(id: session.id, scope: scope, asMarkdown: asMarkdown)
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
