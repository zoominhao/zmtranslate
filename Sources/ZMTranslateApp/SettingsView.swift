import SwiftUI
import ZMTranslateCore

struct SettingsView: View {
    @ObservedObject var coordinator: PipelineCoordinator
    let onOpenVoiceprint: () -> Void
    @State private var testResultMessage: String?
    @State private var testIsError = false
    @State private var isTesting = false
    @State private var revealAPIKey = false
    @State private var showAddProfileRow = false
    @State private var newProfileName = ""

    var body: some View {
        Form {
            Section("翻译引擎") {
                Picker("翻译服务", selection: Binding(
                    get: { coordinator.settings.engineKind },
                    set: {
                        coordinator.settings.engineKind = $0
                        coordinator.saveSettings()
                    }
                )) {
                    ForEach(TranslationEngineKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                if coordinator.settings.engineKind == .openAICompatible {
                    openAICompatibleSection
                }

                if coordinator.settings.engineKind == .appleSystem {
                    Text("Apple 原生翻译需提前在“系统设置 → 通用 → 语言与地区 → 翻译语言”中下载中文和英文语言包。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        runEngineTest()
                    } label: {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("测试当前翻译引擎")
                        }
                    }
                    .disabled(isTesting)

                    if let msg = testResultMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(testIsError ? .red : .green)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill((testIsError ? Color.red : Color.green).opacity(0.08))
                            )
                    }
                }
            }

            Section("声纹区分「我 / 对方」与提问回答提示") {
                Toggle("自动识别说话人并弹出对方提问回答提示", isOn: Binding(
                    get: { coordinator.settings.enableSpeakerAndCoach },
                    set: {
                        coordinator.settings.enableSpeakerAndCoach = $0
                        coordinator.saveSettings()
                    }
                ))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("我的声纹（3D-Speaker CAM++ 中英双语）")
                        Text(coordinator.voiceprintStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(coordinator.voiceprintProfile.isEnrolled ? "管理 / 验证声纹…" : "录入我的声纹…") {
                        onOpenVoiceprint()
                    }
                    .buttonStyle(.borderedProminent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("声纹匹配阈值")
                        Spacer()
                        Text(String(format: "%.2f", coordinator.settings.voiceprintThreshold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(coordinator.settings.voiceprintThreshold) },
                            set: {
                                coordinator.settings.voiceprintThreshold = Float($0)
                                coordinator.saveSettings()
                            }
                        ),
                        in: 0.25...0.65,
                        step: 0.01
                    )
                    Text("默认 0.38。容易把对方错认成「我」就调高，短句容易漏认自己就调低。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                TextField(
                    "我的背景/角色（可选，如：软件工程师，负责后端架构与跨团队协作）",
                    text: Binding(
                        get: { coordinator.settings.userProfileContext },
                        set: {
                            coordinator.settings.userProfileContext = $0
                            coordinator.saveSettings()
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
            }

            Section("全局常用术语表（所有会话自动共享）") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("填写项目名、人名、技术缩写等专有名词，所有会话的实时翻译、回答提示和 AI 总结都会自动参考，无需每次重复录入。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: Binding(
                        get: { coordinator.settings.globalGlossary },
                        set: {
                            coordinator.settings.globalGlossary = $0
                            coordinator.saveSettings()
                        }
                    ))
                    .font(.system(size: 12.5))
                    .frame(height: 82)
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
                    Text("示例：Kubernetes / GraphQL / WebRTC / SLA / RPC = Remote Procedure Call")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Section("本地语音识别（Whisper Metal GPU）") {
                if coordinator.availableModels.isEmpty {
                    Text("未在本地发现 ggml-*.bin 模型文件。")
                        .foregroundStyle(.orange)
                } else {
                    Picker("本地模型", selection: Binding(
                        get: { coordinator.settings.whisperModelPath },
                        set: { coordinator.switchModel(to: $0) }
                    )) {
                        ForEach(coordinator.availableModels) { model in
                            Text("\(model.name) (\(model.formattedSize))").tag(model.path)
                        }
                    }
                }

                HStack {
                    Text("状态：\(coordinator.serverStatus.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新模型列表") {
                        coordinator.refreshModels()
                    }
                }
            }

            Section("语音检测与实时分句（VAD）") {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("收音灵敏度阈值")
                        Spacer()
                        Text(String(format: "%.3f", coordinator.settings.vadThreshold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(coordinator.settings.vadThreshold) },
                            set: {
                                coordinator.settings.vadThreshold = Float($0)
                                coordinator.saveSettings()
                            }
                        ),
                        in: 0.005...0.050,
                        step: 0.001
                    )
                    Text("环境越安静可调低，背景噪音大时适当调高。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("停顿断句时长")
                        Spacer()
                        Text(String(format: "%.2f 秒", coordinator.settings.silenceTimeoutSec))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { coordinator.settings.silenceTimeoutSec },
                            set: {
                                coordinator.settings.silenceTimeoutSec = $0
                                coordinator.saveSettings()
                            }
                        ),
                        in: 0.4...1.8,
                        step: 0.05
                    )
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("边说边出预览间隔")
                        Spacer()
                        Text(String(format: "%.2f 秒", coordinator.settings.partialIntervalSec))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { coordinator.settings.partialIntervalSec },
                            set: {
                                coordinator.settings.partialIntervalSec = $0
                                coordinator.saveSettings()
                            }
                        ),
                        in: 0.5...2.0,
                        step: 0.05
                    )
                }
            }

            Section("悬浮窗外观") {
                Toggle("窗口始终置顶", isOn: Binding(
                    get: { coordinator.settings.alwaysOnTop },
                    set: {
                        coordinator.settings.alwaysOnTop = $0
                        coordinator.saveSettings()
                    }
                ))

                Toggle("同时显示原文与译文", isOn: Binding(
                    get: { coordinator.settings.showOriginalText },
                    set: {
                        coordinator.settings.showOriginalText = $0
                        coordinator.saveSettings()
                    }
                ))

                HStack {
                    Text("字号")
                    Spacer()
                    Text("\(Int(coordinator.settings.fontSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { coordinator.settings.fontSize },
                        set: {
                            coordinator.settings.fontSize = $0
                            coordinator.saveSettings()
                        }
                    ),
                    in: 13...26,
                    step: 1
                )

                HStack {
                    Text("窗口不透明度")
                    Spacer()
                    Text("\(Int(coordinator.settings.windowOpacity * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { coordinator.settings.windowOpacity },
                        set: {
                            coordinator.settings.windowOpacity = $0
                            coordinator.saveSettings()
                        }
                    ),
                    in: 0.55...1.0,
                    step: 0.02
                )
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 600)
    }

    @ViewBuilder
    private var openAICompatibleSection: some View {
        HStack(spacing: 6) {
            Picker("配置方案", selection: Binding<UUID?>(
                get: { coordinator.settings.selectedProfileID },
                set: { newID in
                    coordinator.settings.selectProfile(newID)
                    coordinator.saveSettings()
                }
            )) {
                Text("直接填写（未保存方案）").tag(UUID?.none)
                ForEach(coordinator.settings.customProfiles) { profile in
                    Text(profile.name).tag(Optional(profile.id))
                }
            }

            Button {
                showAddProfileRow.toggle()
            } label: {
                Image(systemName: "plus")
            }
            .help("将当前网关、Key 和模型保存为一个新的配置方案")

            if coordinator.settings.selectedProfileID != nil {
                Button {
                    coordinator.settings.deleteSelectedProfile()
                    coordinator.saveSettings()
                } label: {
                    Image(systemName: "trash")
                }
                .help("删除当前选中的配置方案")
            }
        }

        if showAddProfileRow {
            HStack(spacing: 6) {
                TextField("方案名称（如：OpenAI / DeepSeek / 自定义代理）", text: $newProfileName)
                    .textFieldStyle(.roundedBorder)
                Button("保存") {
                    coordinator.settings.saveCurrentAsProfile(named: newProfileName)
                    coordinator.saveSettings()
                    newProfileName = ""
                    showAddProfileRow = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }

        TextField("Base URL", text: Binding(
            get: { coordinator.settings.openAIBaseURL },
            set: {
                coordinator.settings.openAIBaseURL = $0
                coordinator.settings.syncActiveProfileFromFields()
                coordinator.saveSettings()
            }
        ))
        .textFieldStyle(.roundedBorder)

        HStack(spacing: 6) {
            Group {
                if revealAPIKey {
                    TextField("API Key", text: Binding(
                        get: { coordinator.settings.openAIAPIKey },
                        set: {
                            coordinator.settings.openAIAPIKey = $0
                            coordinator.settings.syncActiveProfileFromFields()
                            coordinator.saveSettings()
                        }
                    ))
                } else {
                    SecureField("API Key", text: Binding(
                        get: { coordinator.settings.openAIAPIKey },
                        set: {
                            coordinator.settings.openAIAPIKey = $0
                            coordinator.settings.syncActiveProfileFromFields()
                            coordinator.saveSettings()
                        }
                    ))
                }
            }
            .textFieldStyle(.roundedBorder)

            Button {
                revealAPIKey.toggle()
            } label: {
                Image(systemName: revealAPIKey ? "eye.slash" : "eye")
            }
            .help(revealAPIKey ? "隐藏 API Key" : "显示 API Key")
        }

        HStack(spacing: 6) {
            TextField("Model", text: Binding(
                get: { coordinator.settings.openAIModel },
                set: {
                    coordinator.settings.openAIModel = $0
                    coordinator.settings.syncActiveProfileFromFields()
                    coordinator.saveSettings()
                }
            ))
            .textFieldStyle(.roundedBorder)

            Menu("常用模型") {
                ForEach(coordinator.settings.openAIPresetModels, id: \.self) { preset in
                    Button {
                        coordinator.settings.openAIModel = preset
                        coordinator.settings.syncActiveProfileFromFields()
                        coordinator.saveSettings()
                    } label: {
                        HStack {
                            Text(preset)
                            if coordinator.settings.openAIModel == preset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                let trimmedModel = coordinator.settings.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedModel.isEmpty && !coordinator.settings.openAIPresetModels.contains(trimmedModel) {
                    Divider()
                    Button("将「\(trimmedModel)」加入常用模型") {
                        coordinator.settings.openAIPresetModels.append(trimmedModel)
                        coordinator.settings.syncActiveProfileFromFields()
                        coordinator.saveSettings()
                    }
                }
            }
            .fixedSize()
        }

        Text("支持 OpenAI、DeepSeek（https://api.deepseek.com/v1）、OpenRouter 及自定义 OpenAI 兼容代理，可保存多套配置方案一键切换。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func runEngineTest() {
        isTesting = true
        testResultMessage = nil
        Task {
            let result = await coordinator.testTranslationEngine()
            isTesting = false
            switch result {
            case .success(let output):
                testIsError = false
                testResultMessage = output
            case .failure(let error):
                testIsError = true
                testResultMessage = error.localizedDescription
            }
        }
    }
}
