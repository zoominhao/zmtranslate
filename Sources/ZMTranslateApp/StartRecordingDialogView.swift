import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import ZMTranslateCore

/// Imports plain-text, Markdown, or PDF reference documents via macOS NSOpenPanel.
enum ReferenceFileImporter {
    @MainActor
    static func pickAndReadText() -> String? {
        let panel = NSOpenPanel()
        panel.title = "导入会话参考资料（支持 TXT / Markdown / PDF）"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .pdf, .json]

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return nil }
        var sections: [String] = []
        for url in panel.urls {
            if url.pathExtension.lowercased() == "pdf" {
                if let doc = PDFDocument(url: url), let text = doc.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    sections.append("[\(url.lastPathComponent)]\n\(text)")
                }
            } else if let text = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty {
                sections.append("[\(url.lastPathComponent)]\n\(text)")
            }
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }
}

/// Modal dialog displayed when starting a recording: create a new topic (with optional reference context) or resume an existing one.
struct StartRecordingDialogView: View {
    @ObservedObject var coordinator: PipelineCoordinator
    let onDismiss: () -> Void

    enum StartChoice: String, CaseIterable, Identifiable {
        case newTopic
        case continueExisting
        var id: String { rawValue }
    }

    @State private var choice: StartChoice
    @State private var newTopicTitle: String = ""
    @State private var newReferenceContext: String = ""
    @State private var selectedSessionID: UUID?

    init(coordinator: PipelineCoordinator, onDismiss: @escaping () -> Void) {
        self.coordinator = coordinator
        self.onDismiss = onDismiss
        let hasExisting = !coordinator.sessions.isEmpty
        _choice = State(initialValue: hasExisting ? .continueExisting : .newTopic)
        _selectedSessionID = State(initialValue: coordinator.activeSessionID ?? coordinator.sessions.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(systemName: "mic.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.cyan)
                Text("开始录制 · 选择会话主题")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            if !coordinator.sessions.isEmpty {
                Picker("", selection: $choice) {
                    Text("继续已有主题").tag(StartChoice.continueExisting)
                    Text("新建会话主题").tag(StartChoice.newTopic)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if choice == .newTopic || coordinator.sessions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("主题名称")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField(
                            "例如：周会评审、英语面试、项目同步（留空自动按时间命名）",
                            text: $newTopicTitle
                        )
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            confirmStart()
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("参考资料 / 背景上下文（可选）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                if let imported = ReferenceFileImporter.pickAndReadText() {
                                    if newReferenceContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        newReferenceContext = imported
                                    } else {
                                        newReferenceContext += "\n\n" + imported
                                    }
                                }
                            } label: {
                                Label("导入文件", systemImage: "doc.badge.plus")
                                    .font(.system(size: 11))
                            }
                            .controlSize(.small)
                        }

                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $newReferenceContext)
                                .font(.system(size: 12))
                                .frame(height: 110)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                                        )
                                )
                            if newReferenceContext.isEmpty {
                                Text("可粘贴会议议程、专有名词表、项目背景、简历/文档等；将用于提高术语翻译准确度、生成更贴合的回答提示与 AI 总结。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.tertiary)
                                    .padding(10)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("选择一个历史主题继续追加录制")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)

                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(coordinator.sessions) { session in
                                let isSelected = selectedSessionID == session.id
                                Button {
                                    selectedSessionID = session.id
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isSelected ? .cyan : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 5) {
                                                Text(session.title)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                if session.id == coordinator.sessions.first?.id {
                                                    Text("上次")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background(Color.cyan.opacity(0.18), in: Capsule())
                                                        .foregroundStyle(.cyan)
                                                }
                                                if session.hasReferenceContext {
                                                    Text("含资料")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background(Color.green.opacity(0.16), in: Capsule())
                                                        .foregroundStyle(.green)
                                                }
                                            }
                                            Text("\(session.entries.count) 条记录 · 更新于 \(session.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if session.summaryMarkdown != nil {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.yellow)
                                                .help("已生成 AI 总结")
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.07))
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 200)
                }
            }

            Divider()

            HStack {
                Button("取消") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(choice == .newTopic || coordinator.sessions.isEmpty ? "新建并开始录制" : "继续此主题录制") {
                    confirmStart()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 470)
    }

    private func confirmStart() {
        let currentChoice = coordinator.sessions.isEmpty ? .newTopic : choice
        let title = newTopicTitle
        let refCtx = newReferenceContext
        let existingID = selectedSessionID ?? coordinator.sessions.first?.id
        onDismiss()
        Task {
            switch currentChoice {
            case .newTopic:
                await coordinator.startRecordingNewSession(title: title, referenceContext: refCtx)
            case .continueExisting:
                if let id = existingID {
                    await coordinator.startRecordingExistingSession(id: id)
                } else {
                    await coordinator.startRecordingNewSession(title: title, referenceContext: refCtx)
                }
            }
        }
    }
}
