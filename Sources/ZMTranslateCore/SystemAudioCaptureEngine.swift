import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

public enum SystemAudioCaptureError: LocalizedError {
    case noDisplayFound
    case permissionDenied(String)
    case startFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noDisplayFound:
            return "未检测到可用于捕获系统音频的显示器。"
        case .permissionDenied(let detail):
            return "未获得“屏幕与系统音频录制”权限，请在“系统设置 → 隐私与安全性 → 屏幕与系统音频录制”中允许 ZMTranslate。（\(detail)）"
        case .startFailed(let detail):
            return "启动系统音频采集失败：\(detail)"
        }
    }
}

/// Captures macOS system playback audio natively via ScreenCaptureKit (no BlackHole required)
/// and delivers 16kHz mono Float32 PCM samples.
public final class SystemAudioCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let sampleQueue = DispatchQueue(label: "com.zmtranslate.system-audio", qos: .userInteractive)
    private var stream: SCStream?
    private var onSamples: (@Sendable ([Float]) -> Void)?
    private var converter: AVAudioConverter?
    private var lastSourceFormat: AVAudioFormat?
    private let targetFormat: AVAudioFormat

    public override init() {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
        super.init()
    }

    public func start(onSamples: @escaping @Sendable ([Float]) -> Void) async throws {
        await stop()
        self.onSamples = onSamples

        let shareable: SCShareableContent
        do {
            shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw SystemAudioCaptureError.permissionDenied(error.localizedDescription)
        }

        guard let display = shareable.displays.first else {
            throw SystemAudioCaptureError.noDisplayFound
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        // Minimal dummy video settings so CPU/GPU video overhead stays near zero
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            try await scStream.startCapture()
        } catch {
            throw SystemAudioCaptureError.startFailed(error.localizedDescription)
        }
        self.stream = scStream
    }

    public func stop() async {
        let existing = stream
        stream = nil
        onSamples = nil
        converter = nil
        lastSourceFormat = nil
        if let existing {
            try? await existing.stopCapture()
        }
    }

    public func stopDetached() {
        let existing = stream
        stream = nil
        onSamples = nil
        converter = nil
        lastSourceFormat = nil
        if let existing {
            Task {
                try? await existing.stopCapture()
            }
        }
    }

    // MARK: - SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio,
              CMSampleBufferIsValid(sampleBuffer),
              let callback = onSamples,
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return
        }

        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0 else { return }

        var asbd = asbdPtr.pointee
        guard let srcFormat = AVAudioFormat(streamDescription: &asbd) else { return }

        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return
        }
        srcBuffer.frameLength = AVAudioFrameCount(frameCount)

        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: srcBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return }

        if lastSourceFormat != srcFormat || converter == nil {
            lastSourceFormat = srcFormat
            converter = AVAudioConverter(from: srcFormat, to: targetFormat)
        }
        guard let activeConverter = converter else { return }

        let ratio = targetFormat.sampleRate / max(1.0, srcFormat.sampleRate)
        let capacity = AVAudioFrameCount(ceil(Double(frameCount) * ratio)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return
        }

        var provided = false
        var convertError: NSError?
        let status = activeConverter.convert(to: converted, error: &convertError) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return srcBuffer
        }

        guard status != .error,
              convertError == nil,
              converted.frameLength > 0,
              let chData = converted.floatChannelData else {
            return
        }

        let samples = Array(UnsafeBufferPointer(start: chData[0], count: Int(converted.frameLength)))
        callback(samples)
    }
}
