import Foundation
import CoreGraphics
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import os

public enum TDScreenCaptureError: Error, LocalizedError {
    case displayNotFound(CGDirectDisplayID)
    case permissionDenied

    public var errorDescription: String? {
        switch self {
        case .displayNotFound(let id):
            return "Display ID \(id) did not appear in ScreenCaptureKit shareable content."
        case .permissionDenied:
            return "Screen Recording permission is required. Enable ThunderDisplay in System Settings > Privacy & Security > Screen & System Audio Recording."
        }
    }
}

/// Captures a specific macOS display (typically a CGVirtualDisplay) using ScreenCaptureKit
/// and feeds NV12 GPU frames straight into `TDVideoEncoder`.
public final class TDScreenCapturePipeline: NSObject, @unchecked Sendable, SCStreamOutput, SCStreamDelegate {
    public let streamID: UInt16
    public let displayID: CGDirectDisplayID
    public let encoderConfig: TDEncoderConfig
    public let captureAudio: Bool

    private let sampleQueue: DispatchQueue
    private let audioQueue: DispatchQueue
    private var stream: SCStream?
    private var encoder: TDVideoEncoder?
    private let onPackets: @Sendable ([TDPacket]) -> Void
    private let onAudioPacket: (@Sendable (TDPacket) -> Void)?
    private let onError: @Sendable (String) -> Void
    private let statsLock = OSAllocatedUnfairLock(initialState: Stats())

    private struct Stats {
        var framesCaptured: UInt64 = 0
        var bytesEncoded: UInt64 = 0
    }

    public init(
        streamID: UInt16,
        displayID: CGDirectDisplayID,
        encoderConfig: TDEncoderConfig,
        captureAudio: Bool = false,
        onPackets: @escaping @Sendable ([TDPacket]) -> Void,
        onAudioPacket: (@Sendable (TDPacket) -> Void)? = nil,
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.streamID = streamID
        self.displayID = displayID
        self.encoderConfig = encoderConfig
        self.captureAudio = captureAudio
        self.onPackets = onPackets
        self.onAudioPacket = onAudioPacket
        self.onError = onError
        self.sampleQueue = DispatchQueue(
            label: "com.thunderdisplay.capture.stream.\(streamID)",
            qos: .userInteractive
        )
        self.audioQueue = DispatchQueue(
            label: "com.thunderdisplay.capture.audio.\(streamID)",
            qos: .userInteractive
        )
        super.init()
    }

    public func start() async throws {
        // Virtual displays can take 100-500ms to register with WindowServer after creation.
        var targetDisplay: SCDisplay?
        for attempt in 0..<12 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if let found = content.displays.first(where: { $0.displayID == displayID }) {
                targetDisplay = found
                break
            }
            if attempt < 11 {
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        guard let targetDisplay else {
            throw TDScreenCaptureError.displayNotFound(displayID)
        }

        let enc = try TDVideoEncoder(config: encoderConfig) { [weak self] packets in
            guard let self else { return }
            let byteCount = packets.reduce(0) { $0 + $1.payload.count + TDFrameHeader.byteSize }
            self.statsLock.withLock { st in
                st.bytesEncoded += UInt64(byteCount)
            }
            self.onPackets(packets)
        }
        self.encoder = enc

        let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
        let streamConfig = SCStreamConfiguration()
        streamConfig.width = Int(encoderConfig.width)
        streamConfig.height = Int(encoderConfig.height)
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(encoderConfig.fps))
        streamConfig.pixelFormat = encoderConfig.capturePixelFormat
        streamConfig.colorSpaceName = (encoderConfig.colorSpace == .displayP3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        streamConfig.scalesToFit = false
        streamConfig.showsCursor = true
        streamConfig.capturesAudio = captureAudio
        if captureAudio {
            streamConfig.sampleRate = 48_000
            streamConfig.channelCount = 2
            streamConfig.excludesCurrentProcessAudio = true
        }
        streamConfig.queueDepth = 5

        let scStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if captureAudio {
            try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try await scStream.startCapture()
        self.stream = scStream
    }

    public func forceKeyframe() {
        encoder?.forceNextKeyframe()
    }

    public func stop() async {
        if let scStream = stream {
            try? await scStream.stopCapture()
            stream = nil
        }
        encoder?.invalidate()
        encoder = nil
    }

    public func snapshotStats() -> (frames: UInt64, bytes: UInt64) {
        statsLock.withLock { ($0.framesCaptured, $0.bytesEncoded) }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        if type == .audio {
            if let audioPayload = TDAudioPacketPayload.from(sampleBuffer: sampleBuffer) {
                let pkt = TDPacket(
                    type: .audioFrame,
                    streamID: streamID,
                    payload: audioPayload.serialize()
                )
                onAudioPacket?(pkt)
            }
            return
        }

        guard type == .screen else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let frameStatus = SCFrameStatus(rawValue: statusRaw),
              frameStatus == .complete
        else {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        statsLock.withLock { $0.framesCaptured += 1 }
        try? encoder?.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts)
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onError("Capture stream #\(streamID) stopped: \(error.localizedDescription)")
    }
}
