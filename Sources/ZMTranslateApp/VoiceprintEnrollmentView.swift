import SwiftUI
import ZMTranslateCore

struct VoiceprintEnrollmentView: View {
    @ObservedObject var coordinator: PipelineCoordinator

    enum CaptureMode {
        case enrollChinese
        case enrollEnglish
        case verify
    }

    @State private var activeMode: CaptureMode?

    private let zhPrompt = "你好，这是我的声纹录入样本，今天我们一起讨论项目进度和接下来的计划。"
    private let enPrompt = "Hello everyone, this is my voiceprint sample for real-time bilingual translation."

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header
                    HStack(spacing: 10) {
                        Image(systemName: "waveform.badge.person.crop")
                            .font(.system(size: 24))
                            .foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("我的声纹录入（3D-Speaker CAM++ 中英双语）")
                                .font(.system(size: 15, weight: .semibold))
                            Text("状态：\(coordinator.voiceprintStatus) · 全部向量仅保存在本机，不上传云端")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                    }

                    Divider()

                    // Guidance cards for Chinese + English sample
                    VStack(alignment: .leading, spacing: 10) {
                        Text("推荐录入 1 段中文 + 1 段英文（每段朗读 3–6 秒），之后无论你说中文还是英文都能精准识别：")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        samplePromptRow(
                            title: "中文样本（推荐）",
                            promptText: zhPrompt,
                            mode: .enrollChinese,
                            sampleLabel: "中文样本 \(nextIndex(prefix: "中文"))"
                        )

                        samplePromptRow(
                            title: "英文样本（推荐）",
                            promptText: enPrompt,
                            mode: .enrollEnglish,
                            sampleLabel: "英文样本 \(nextIndex(prefix: "英文"))"
                        )
                    }

                    // Live recording bar
                    if coordinator.isRecordingVoiceprint {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 9, height: 9)
                            Text(String(format: "正在录音 %.1f 秒… 请自然朗读后点击完成", coordinator.voiceprintRecordSec))
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            ProgressView(value: Double(coordinator.voiceprintRecordLevel), total: 1.0)
                                .frame(width: 80)
                            Button("取消") {
                                activeMode = nil
                                coordinator.cancelVoiceprintRecording()
                            }
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.red.opacity(0.12))
                        )
                    }

                    if let feedback = coordinator.voiceprintFeedback {
                        Text(feedback)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(feedback.contains("失败") || feedback.contains("太短") ? .orange : .green)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.secondary.opacity(0.10))
                            )
                    }

                    // Enrolled samples list
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("已录入的声纹样本（\(coordinator.voiceprintProfile.samples.count)）")
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            if coordinator.voiceprintProfile.isEnrolled {
                                Button("清空全部", role: .destructive) {
                                    coordinator.clearVoiceprintProfile()
                                }
                                .controlSize(.small)
                                .disabled(coordinator.isRecordingVoiceprint)
                            }
                        }

                        if coordinator.voiceprintProfile.samples.isEmpty {
                            Text("尚未录入声纹样本。请点击上方「开始录制」录 1 段中文和 1 段英文。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(coordinator.voiceprintProfile.samples) { sample in
                                    HStack {
                                        Image(systemName: "checkmark.seal.fill")
                                            .foregroundStyle(.green)
                                        Text(sample.label)
                                            .font(.system(size: 12.5, weight: .medium))
                                        Text(String(format: "%.1f 秒", sample.durationSec))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text(sample.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                        Button {
                                            coordinator.deleteVoiceprintSample(id: sample.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(coordinator.isRecordingVoiceprint)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(Color.secondary.opacity(0.08))
                                    )
                                }
                            }
                        }
                    }

                    // Threshold tuner right here alongside live verification
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("声纹判定阈值")
                                .font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Text(String(format: "%.2f", coordinator.settings.voiceprintThreshold))
                                .font(.system(size: 12.5, design: .monospaced))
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
                        Text("默认 0.38。容易把对方错认成「我」就调高，短句容易漏认自己就调低（与设置页实时同步）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.secondary.opacity(0.07))
                    )
                }
                .padding(18)
            }

            Divider()

            // Fixed bottom verification footer
            HStack {
                if activeMode == .verify && coordinator.isRecordingVoiceprint {
                    Button("停止并验证相似度") {
                        activeMode = nil
                        Task { await coordinator.stopVoiceprintRecordingAndVerify() }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        activeMode = .verify
                        Task { await coordinator.startVoiceprintRecording() }
                    } label: {
                        Label("试说一句验证声纹", systemImage: "person.wave.2")
                    }
                    .disabled(!coordinator.voiceprintProfile.isEnrolled || coordinator.isRecordingVoiceprint)
                }

                Spacer()

                Text("验证达到阈值即判为「我」")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 480, minHeight: 460)
        .onDisappear {
            if coordinator.isRecordingVoiceprint {
                coordinator.cancelVoiceprintRecording()
            }
        }
    }

    private func samplePromptRow(
        title: String,
        promptText: String,
        mode: CaptureMode,
        sampleLabel: String
    ) -> some View {
        let isThisRecording = coordinator.isRecordingVoiceprint && activeMode == mode
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if isThisRecording {
                    Button("完成并保存") {
                        activeMode = nil
                        Task { await coordinator.stopVoiceprintRecordingAndEnroll(label: sampleLabel) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button("开始录制") {
                        activeMode = mode
                        Task { await coordinator.startVoiceprintRecording() }
                    }
                    .controlSize(.small)
                    .disabled(coordinator.isRecordingVoiceprint)
                }
            }
            Text("「\(promptText)」")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isThisRecording ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07))
        )
    }

    private func nextIndex(prefix: String) -> Int {
        coordinator.voiceprintProfile.samples.filter { $0.label.hasPrefix(prefix) }.count + 1
    }
}
