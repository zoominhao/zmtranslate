import AppKit
import SwiftUI
import ZMTranslateCore

struct MainOverlayView: View {
    @ObservedObject var coordinator: PipelineCoordinator
    let onRequestStartRecording: () -> Void
    let onOpenSessions: (SessionDetailTab) -> Void
    let onOpenVoiceprint: () -> Void
    let onOpenSettings: () -> Void
    let onToggleCompact: () -> Void
    let onHideOverlay: () -> Void

    @State private var copiedEntryID: UUID?
    @State private var copiedSuggestionID: UUID?
    @State private var customReplyIdea: String = ""
    @State private var isHoveringCompact = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(0.42))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )

            if coordinator.settings.compactMode {
                compactSubtitleContent
            } else {
                expandedContent
            }
        }
        .preferredColorScheme(.dark)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Expanded Mode

    private var expandedContent: some View {
        VStack(spacing: 0) {
            headerToolbar
                .padding(.horizontal, 12)
                .padding(.vertical, 9)

            Divider().overlay(Color.white.opacity(0.08))

            sessionTopicBar
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

            Divider().overlay(Color.white.opacity(0.10))

            if let error = coordinator.lastError {
                errorBanner(error)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if coordinator.entries.isEmpty && coordinator.liveDraft == nil {
                            emptyPlaceholder
                        }

                        ForEach(coordinator.entries) { entry in
                            transcriptRow(entry)
                                .id(entry.id)
                        }

                        if let draft = coordinator.liveDraft {
                            liveDraftCard(draft)
                                .id("live-draft")
                        }
                    }
                    .padding(12)
                }
                .onChange(of: coordinator.entries.count) { _, _ in
                    scrollToBottom(proxy: proxy)
                }
                .onChange(of: coordinator.liveDraft?.sourceText) { _, _ in
                    scrollToBottom(proxy: proxy)
                }
                .onChange(of: coordinator.liveDraft?.translatedText) { _, _ in
                    scrollToBottom(proxy: proxy)
                }
            }

            if coordinator.isGeneratingReplyHint || coordinator.activeReplyHint != nil {
                Divider().overlay(Color.white.opacity(0.08))
                replyHintBanner
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }

            Divider().overlay(Color.white.opacity(0.08))
            statusFooter
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.18)) {
            if coordinator.liveDraft != nil {
                proxy.scrollTo("live-draft", anchor: .bottom)
            } else if let last = coordinator.entries.last {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private var sessionTopicBar: some View {
        HStack(spacing: 8) {
            if coordinator.sessions.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.45))
                    Text("暂无会话主题")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
            } else {
                Menu {
                    ForEach(coordinator.sessions.prefix(15)) { session in
                        Button {
                            coordinator.selectSession(id: session.id)
                        } label: {
                            HStack {
                                Text("\(session.title) (\(session.entries.count) 条)")
                                if coordinator.activeSessionID == session.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.cyan.opacity(0.9))
                        Text(coordinator.activeSession?.title ?? "选择主题")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                            .lineLimit(1)
                        if let count = coordinator.activeSession?.entries.count, count > 0 {
                            Text("(\(count))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.07), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .help("快速切换已有会话主题")
            }

            Spacer(minLength: 4)

            Button {
                onOpenSessions(.summary)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.stack.fill")
                        .font(.system(size: 10))
                    Text("会话管理")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.cyan)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.cyan.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("打开会话管理面板（参考资料、AI 总结与导出）")
        }
    }

    private var headerToolbar: some View {
        HStack(spacing: 8) {
            // Start / Stop button + waveform meter
            Button(action: {
                if coordinator.isListening {
                    coordinator.stopListening()
                } else {
                    onRequestStartRecording()
                }
            }) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(coordinator.isListening ? Color.red : Color.green)
                        .frame(width: 8, height: 8)
                        .shadow(color: (coordinator.isListening ? Color.red : Color.green).opacity(0.8), radius: 4)
                    Text(coordinator.isListening ? "停止" : "开始")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(coordinator.isListening ? Color.red.opacity(0.24) : Color.green.opacity(0.22))
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    coordinator.isListening ? Color.red.opacity(0.55) : Color.green.opacity(0.5),
                                    lineWidth: 1
                                )
                        )
                )
            }
            .buttonStyle(.plain)

            if coordinator.isListening {
                AudioLevelBars(level: coordinator.audioLevel, isActive: true)
                    .frame(width: 24, height: 14)
            }

            // 4-mode translation policy selector
            Menu {
                ForEach(TranslationPolicy.allCases) { policy in
                    Button {
                        coordinator.settings.translationPolicy = policy
                        coordinator.settings.translationEnabled = (policy != .none)
                        coordinator.saveSettings()
                    } label: {
                        HStack {
                            Text(policy.menuTitle)
                            if coordinator.settings.translationPolicy == policy {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(coordinator.settings.translationPolicy.shortLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("选择翻译模式：中英互转 / 仅英→中 / 仅中→英 / 不翻译")

            // Audio source mode (Mic / Dual-Track System Audio / System Only) + Mic device switcher
            Menu {
                Section("声音来源") {
                    ForEach(AudioSourceMode.allCases) { mode in
                        Button {
                            coordinator.selectAudioSourceMode(mode)
                        } label: {
                            HStack {
                                Text(mode.menuTitle)
                                if coordinator.settings.audioSourceMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if coordinator.settings.audioSourceMode != .systemOnly {
                    Divider()
                    Section("麦克风设备") {
                        Button {
                            coordinator.selectInputDevice(uid: "")
                        } label: {
                            HStack {
                                Text("系统默认麦克风")
                                if coordinator.settings.selectedDeviceUID.isEmpty {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        ForEach(coordinator.inputDevices) { device in
                            Button {
                                coordinator.selectInputDevice(uid: device.uid)
                            } label: {
                                HStack {
                                    Text(device.isDefault ? "\(device.name)（默认）" : device.name)
                                    if coordinator.settings.selectedDeviceUID == device.uid {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: coordinator.settings.audioSourceMode.iconName)
                    .font(.system(size: 12))
                    .foregroundStyle(coordinator.settings.audioSourceMode == .micOnly ? .white.opacity(0.85) : .cyan)
                    .frame(width: 26, height: 24)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("声音来源：\(coordinator.settings.audioSourceMode.shortLabel) · 麦克风：\(currentDeviceDisplayName)")

            Spacer(minLength: 4)

            // Compact subtitle bar toggle
            iconButton(
                systemName: "rectangle.bottomthird.inset.filled",
                help: "切换紧凑字幕条模式",
                action: onToggleCompact
            )

            // Always on top pin
            iconButton(
                systemName: coordinator.settings.alwaysOnTop ? "pin.fill" : "pin.slash",
                tint: coordinator.settings.alwaysOnTop ? .yellow : .white.opacity(0.75),
                help: coordinator.settings.alwaysOnTop ? "已置顶（点击取消）" : "窗口置顶",
                action: {
                    coordinator.settings.alwaysOnTop.toggle()
                    coordinator.saveSettings()
                }
            )

            iconButton(systemName: "gearshape.fill", help: "设置", action: onOpenSettings)
            iconButton(systemName: "xmark", help: "隐藏悬浮窗（菜单栏可重新打开）", action: onHideOverlay)
        }
    }

    private func iconButton(
        systemName: String,
        tint: Color = .white.opacity(0.85),
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 24)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)
            Spacer()
            Button {
                coordinator.lastError = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.18))
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: coordinator.isListening ? "waveform" : "mic.badge.plus")
                .font(.system(size: 28))
                .foregroundStyle(coordinator.isListening ? .cyan : .white.opacity(0.45))
            Text(coordinator.isListening ? "正在监听麦克风，请直接开口说中文或英文…" : "点击左上角“开始”即可实时中英互转")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
            Text("输入设备：\(currentDeviceDisplayName) · 引擎：\(coordinator.settings.engineKind.shortName)")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }

    private func transcriptRow(_ entry: TranscriptEntry) -> some View {
        let isMe = entry.speaker == .me
        let isOther = entry.speaker == .other
        let rowFill: Color = isMe
            ? Color.teal.opacity(0.14)
            : (isOther ? Color.indigo.opacity(0.14) : Color.white.opacity(0.06))
        let speakerBg: Color = isMe
            ? Color.teal.opacity(0.30)
            : (isOther ? Color.orange.opacity(0.26) : Color.white.opacity(0.12))
        let speakerFg: Color = isMe
            ? Color(red: 0.45, green: 0.96, blue: 0.88)
            : (isOther ? Color(red: 1.0, green: 0.82, blue: 0.48) : .white.opacity(0.65))
        let scoreHelp = entry.voiceprintScore.map { String(format: "声纹相似度 %.2f · 点击切换「我 / 对方」", $0) }
            ?? "点击切换「我 / 对方」"

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    coordinator.toggleEntrySpeaker(entryID: entry.id)
                } label: {
                    Text(entry.speaker.displayName)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(speakerBg, in: Capsule())
                        .foregroundStyle(speakerFg)
                }
                .buttonStyle(.plain)
                .help(scoreHelp)

                Text(entry.directionBadge)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        entry.sourceLanguage == .zh ? Color.cyan.opacity(0.22) : Color.indigo.opacity(0.28),
                        in: Capsule()
                    )
                    .foregroundStyle(entry.sourceLanguage == .zh ? .cyan : Color(red: 0.72, green: 0.78, blue: 1.0))

                Text(entry.timestamp, style: .time)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))

                Spacer()

                if !isMe {
                    Button {
                        coordinator.requestReplyHint(for: entry.id)
                    } label: {
                        Image(systemName: "lightbulb.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.yellow.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("生成针对这句话的回答提示")
                }

                Button {
                    let clip = entry.translatedText.isEmpty
                        ? entry.sourceText
                        : "\(entry.sourceText)\n\(entry.translatedText)"
                    copyToPasteboard(clip)
                    copiedEntryID = entry.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        if copiedEntryID == entry.id { copiedEntryID = nil }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                        if copiedEntryID == entry.id {
                            Text("已复制")
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(copiedEntryID == entry.id ? .green : .white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }

            if entry.translatedText.isEmpty {
                Text(entry.sourceText)
                    .font(.system(size: coordinator.settings.fontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
            } else {
                if coordinator.settings.showOriginalText {
                    Text(entry.sourceText)
                        .font(.system(size: max(12, coordinator.settings.fontSize - 2)))
                        .foregroundStyle(.white.opacity(0.68))
                        .textSelection(.enabled)
                }

                Text(entry.translatedText)
                    .font(.system(size: coordinator.settings.fontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(rowFill)
        )
    }

    private var replyHintBanner: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.max.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.yellow)
                if coordinator.isGeneratingReplyHint {
                    Text("正在思考回答建议…")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.yellow)
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                } else if let hint = coordinator.activeReplyHint {
                    Text(hint.questionIntent.isEmpty ? "💡 回答提示" : "对方提问：\(hint.questionIntent)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.52))
                        .lineLimit(2)
                }
                Spacer()
                Button {
                    coordinator.dismissReplyHint()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .buttonStyle(.plain)
                .help("关闭回答提示")
            }

            if let hint = coordinator.activeReplyHint, !coordinator.isGeneratingReplyHint {
                ForEach(hint.suggestions) { suggestion in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(suggestion.style)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.yellow.opacity(0.20), in: Capsule())
                                .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.52))
                            Spacer()
                            Button {
                                copyToPasteboard(suggestion.en.isEmpty ? suggestion.zh : suggestion.en)
                                copiedSuggestionID = suggestion.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                    if copiedSuggestionID == suggestion.id { copiedSuggestionID = nil }
                                }
                            } label: {
                                HStack(spacing: 2) {
                                    Image(systemName: copiedSuggestionID == suggestion.id ? "checkmark" : "doc.on.doc")
                                    Text(copiedSuggestionID == suggestion.id ? "已复制" : "复制英文")
                                }
                                .font(.system(size: 10))
                                .foregroundStyle(copiedSuggestionID == suggestion.id ? .green : .white.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                        }
                        if !suggestion.en.isEmpty {
                            Text(suggestion.en)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.white)
                                .textSelection(.enabled)
                        }
                        if !suggestion.zh.isEmpty {
                            Text(suggestion.zh)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.70))
                                .textSelection(.enabled)
                        }
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                }

                // Quick tone adjustments + free-form Chinese idea -> spoken English input
                HStack(spacing: 6) {
                    ForEach(ReplyToneStyle.allCases) { tone in
                        Button {
                            coordinator.regenerateReplyHint(tone: tone)
                        } label: {
                            Text(tone.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.86))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(coordinator.isGeneratingReplyHint)
                    }
                    Spacer()
                }

                HStack(spacing: 6) {
                    TextField("输入中文想法，回车生成地道英文口语…", text: $customReplyIdea)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.28))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                                )
                        )
                        .onSubmit {
                            submitCustomReplyIdea()
                        }

                    Button {
                        submitCustomReplyIdea()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(customReplyIdea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .white.opacity(0.28) : .yellow)
                    }
                    .buttonStyle(.plain)
                    .disabled(customReplyIdea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || coordinator.isGeneratingReplyHint)
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.yellow.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.yellow.opacity(0.30), lineWidth: 1)
                )
        )
    }

    private func liveDraftCard(_ draft: LiveDraft) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.cyan)
                    .frame(width: 6, height: 6)
                Text("实时预览 · \(draft.directionBadge)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.cyan)
                if draft.isTranslating {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                }
                Spacer()
            }

            if !draft.translationEnabled {
                Text(draft.sourceText)
                    .font(.system(size: coordinator.settings.fontSize, weight: .semibold))
                    .foregroundStyle(Color(red: 0.56, green: 0.93, blue: 1.0))
            } else {
                if coordinator.settings.showOriginalText {
                    Text(draft.sourceText)
                        .font(.system(size: max(12, coordinator.settings.fontSize - 2)))
                        .foregroundStyle(.white.opacity(0.76))
                }

                if !draft.translatedText.isEmpty {
                    Text(draft.translatedText)
                        .font(.system(size: coordinator.settings.fontSize, weight: .semibold))
                        .foregroundStyle(Color(red: 0.56, green: 0.93, blue: 1.0))
                } else {
                    Text("正在翻译…")
                        .font(.system(size: max(12, coordinator.settings.fontSize - 2)))
                        .foregroundStyle(.white.opacity(0.45))
                        .italic()
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.cyan.opacity(0.11))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.cyan.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private var statusFooter: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)
            Text(coordinator.serverStatus.label)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)

            Spacer()

            Button(action: onOpenVoiceprint) {
                HStack(spacing: 4) {
                    Image(systemName: coordinator.voiceprintProfile.isEnrolled ? "person.wave.2.fill" : "waveform.badge.plus")
                        .font(.system(size: 10))
                    Text(coordinator.voiceprintProfile.isEnrolled
                         ? "声纹(\(coordinator.voiceprintProfile.samples.count))"
                         : "录入声纹")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(coordinator.voiceprintProfile.isEnrolled ? .teal : .yellow)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (coordinator.voiceprintProfile.isEnrolled ? Color.teal : Color.yellow).opacity(0.14),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help("录入或验证你的声纹，精准区分「我」与「对方」")

            Text(coordinator.settings.translationPolicy == .none
                 ? "不翻译"
                 : "\(coordinator.settings.translationPolicy.shortLabel): \(activeTranslatorFooterLabel)")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    // MARK: - Compact Subtitle Bar Mode

    private var compactSubtitleContent: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button(action: {
                    if coordinator.isListening {
                        coordinator.stopListening()
                    } else {
                        onRequestStartRecording()
                    }
                }) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(coordinator.isListening ? Color.red : Color.green)
                            .frame(width: 7, height: 7)
                        Text(coordinator.isListening ? "监听中" : "已暂停")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)

                if coordinator.isListening {
                    AudioLevelBars(level: coordinator.audioLevel, isActive: true)
                        .frame(width: 22, height: 12)
                }

                Text(coordinator.settings.translationPolicy.shortLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))

                Spacer()

                if isHoveringCompact {
                    iconButton(systemName: "rectangle.stack.fill", tint: .cyan, help: "会话管理", action: { onOpenSessions(.summary) })
                    iconButton(systemName: "rectangle.expand.vertical", help: "展开历史记录视图", action: onToggleCompact)
                    iconButton(systemName: "gearshape.fill", help: "设置", action: onOpenSettings)
                    iconButton(systemName: "xmark", help: "隐藏", action: onHideOverlay)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            VStack(spacing: 4) {
                if let draft = coordinator.liveDraft {
                    if !draft.translationEnabled {
                        Text(draft.sourceText)
                            .font(.system(size: coordinator.settings.fontSize + 2, weight: .semibold))
                            .foregroundStyle(Color(red: 0.56, green: 0.93, blue: 1.0))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    } else {
                        if coordinator.settings.showOriginalText {
                            Text(draft.sourceText)
                                .font(.system(size: max(12, coordinator.settings.fontSize - 2)))
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(1)
                        }
                        Text(draft.translatedText.isEmpty ? "正在翻译…" : draft.translatedText)
                            .font(.system(size: coordinator.settings.fontSize + 2, weight: .semibold))
                            .foregroundStyle(Color(red: 0.56, green: 0.93, blue: 1.0))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                } else if let latest = coordinator.entries.last {
                    if latest.translatedText.isEmpty {
                        Text(latest.sourceText)
                            .font(.system(size: coordinator.settings.fontSize + 2, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    } else {
                        if coordinator.settings.showOriginalText {
                            Text(latest.sourceText)
                                .font(.system(size: max(12, coordinator.settings.fontSize - 2)))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                        Text(latest.translatedText)
                            .font(.system(size: coordinator.settings.fontSize + 2, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                } else {
                    Text(coordinator.isListening ? "等待语音输入…" : "点击左上角开始录制")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHoveringCompact = hovering
            }
        }
    }

    // MARK: - Helpers

    private var statusDotColor: Color {
        switch coordinator.serverStatus {
        case .ready: return .green
        case .starting: return .yellow
        case .error: return .red
        case .stopped: return .gray
        }
    }

    private var activeTranslatorFooterLabel: String {
        coordinator.settings.activeTranslatorLabel
    }

    private var currentDeviceDisplayName: String {
        if coordinator.settings.selectedDeviceUID.isEmpty {
            return coordinator.inputDevices.first(where: \.isDefault)?.name ?? "系统默认麦克风"
        }
        return coordinator.inputDevices.first(where: { $0.uid == coordinator.settings.selectedDeviceUID })?.name ?? "系统默认麦克风"
    }

    private func submitCustomReplyIdea() {
        let idea = customReplyIdea.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idea.isEmpty else { return }
        customReplyIdea = ""
        coordinator.generateReplyFromUserIdea(idea)
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct AudioLevelBars: View {
    let level: Float
    let isActive: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { idx in
                let threshold = Float(idx + 1) * 0.2
                let barHeight: CGFloat = isActive && level >= threshold * 0.55
                    ? CGFloat(min(1.0, max(0.25, Double(level) * (1.2 - Double(idx) * 0.12))))
                    : 0.2
                Capsule()
                    .fill(isActive && level >= threshold * 0.55 ? Color.cyan : Color.white.opacity(0.22))
                    .frame(width: 3, height: max(3, 14 * barHeight))
            }
        }
        .animation(.linear(duration: 0.08), value: level)
    }
}
