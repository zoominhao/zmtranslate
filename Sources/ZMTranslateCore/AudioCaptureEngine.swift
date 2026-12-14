import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

public enum AudioCaptureError: LocalizedError {
    case permissionDenied
    case noInputDevice
    case invalidHardwareFormat
    case converterCreationFailed
    case deviceSelectionFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得麦克风权限，请在“系统设置 → 隐私与安全性 → 麦克风”中允许 ZMTranslate。"
        case .noInputDevice:
            return "未检测到可用的音频输入设备。"
        case .invalidHardwareFormat:
            return "音频输入设备格式无效（采样率或声道数为 0）。"
        case .converterCreationFailed:
            return "无法创建 16kHz 音频重采样转换器。"
        case .deviceSelectionFailed(let status):
            return "切换音频输入设备失败（CoreAudio 错误码 \(status)）。"
        }
    }
}

/// Captures microphone audio from a selected CoreAudio input device and resamples to 16kHz mono Float32 PCM.
public final class AudioCaptureEngine {
    private var engine: AVAudioEngine?
    private let targetFormat: AVAudioFormat

    public init() {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
    }

    public static func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    public func start(
        deviceUID: String,
        onSamples: @escaping @Sendable ([Float]) -> Void
    ) throws {
        stop()

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode

        let resolvedID = AudioDeviceManager.resolveDeviceID(forUID: deviceUID)
        guard resolvedID != 0 else {
            throw AudioCaptureError.noInputDevice
        }

        if let audioUnit = inputNode.audioUnit {
            var deviceID = resolvedID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &deviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                throw AudioCaptureError.deviceSelectionFailed(status)
            }
        }

        let hardwareFormat = inputNode.outputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw AudioCaptureError.invalidHardwareFormat
        }

        // Convert from native hardware format (often 48kHz stereo/multi-ch) to 16kHz mono Float32
        guard let converter = AVAudioConverter(from: hardwareFormat, to: targetFormat) else {
            throw AudioCaptureError.converterCreationFailed
        }

        let targetFmt = self.targetFormat
        let ratio = targetFmt.sampleRate / hardwareFormat.sampleRate

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hardwareFormat) { buffer, _ in
            guard buffer.frameLength > 0 else { return }

            let estimatedCapacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: estimatedCapacity) else {
                return
            }

            var provided = false
            var convertError: NSError?
            let status = converter.convert(to: converted, error: &convertError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard status != .error,
                  convertError == nil,
                  converted.frameLength > 0,
                  let channelData = converted.floatChannelData else {
                return
            }

            let count = Int(converted.frameLength)
            let samples = Array(UnsafeBufferPointer(start: channelData[0], count: count))
            onSamples(samples)
        }

        audioEngine.prepare()
        try audioEngine.start()
        self.engine = audioEngine
    }

    public func stop() {
        guard let audioEngine = engine else { return }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        self.engine = nil
    }
}
