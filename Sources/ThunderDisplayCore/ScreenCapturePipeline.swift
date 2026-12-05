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

private struct SendableCapturedBuffer: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
}

/// Captures a specific macOS display (typically a CGVirtualDisplay) using ScreenCaptureKit
/// and feeds GPU frames straight into `TDVideoEncoder`.
public final class TDScreenCapturePipeline: NSObject, @unchecked Sendable, SCStreamOutput, SCStreamDelegate {
    public let streamID: UInt16
    public let displayID: CGDirectDisplayID
    public let encoderConfig: TDEncoderConfig
    public let captureAudio: Bool
    public let showsCursor: Bool

    private let sampleQueue: DispatchQueue
    private let audioQueue: DispatchQueue
    private var stream: SCStream?
    private var encoder: TDVideoEncoder?
    private var losslessEncoder: TDLosslessTileEncoder?
    private var activeFilter: SCContentFilter?
    private var activeStreamConfig: SCStreamConfiguration?
    private let onPackets: @Sendable ([TDPacket]) -> Void
    private let onAudioPacket: (@Sendable (TDPacket) -> Void)?
    private let onError: @Sendable (String) -> Void
    private let onStreamStopped: (@Sendable (UInt16, String) -> Void)?
    private let statsLock = OSAllocatedUnfairLock(initialState: Stats())

    private struct Stats: Sendable {
        var framesCaptured: UInt64 = 0
        var bytesEncoded: UInt64 = 0
        var lastBuffer: SendableCapturedBuffer? = nil
        var isStopping: Bool = false
    }

    public init(
        streamID: UInt16,
        displayID: CGDirectDisplayID,
        encoderConfig: TDEncoderConfig,
        captureAudio: Bool = false,
        showsCursor: Bool = true,
        onPackets: @escaping @Sendable ([TDPacket]) -> Void,
        onAudioPacket: (@Sendable (TDPacket) -> Void)? = nil,
        onError: @escaping @Sendable (String) -> Void,
        onStreamStopped: (@Sendable (UInt16, String) -> Void)? = nil
    ) {
        self.streamID = streamID
        self.displayID = displayID
        self.encoderConfig = encoderConfig
        self.captureAudio = captureAudio
        self.showsCursor = showsCursor
        self.onPackets = onPackets
        self.onAudioPacket = onAudioPacket
        self.onError = onError
        self.onStreamStopped = onStreamStopped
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
        // Virtual displays (especially 3rd/4th displays during batch creation) can take 0.5-3s to appear in ScreenCaptureKit.
        var targetDisplay: SCDisplay?
        for attempt in 0..<30 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if let found = content.displays.first(where: { $0.displayID == displayID }) {
                targetDisplay = found
                break
            }
            if attempt < 29 {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }

        guard let targetDisplay else {
            throw TDScreenCaptureError.displayNotFound(displayID)
        }

        if encoderConfig.qualityProfile.isLosslessTile {
            self.losslessEncoder = TDLosslessTileEncoder(streamID: streamID)
            self.encoder = nil
        } else {
            let enc = try TDVideoEncoder(config: encoderConfig) { [weak self] packets in
                guard let self else { return }
                let byteCount = packets.reduce(0) { $0 + $1.payload.count + TDFrameHeader.byteSize }
                self.statsLock.withLock { st in
                    st.bytesEncoded += UInt64(byteCount)
                }
                self.onPackets(packets)
            }
            self.encoder = enc
            self.losslessEncoder = nil
        }

        let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
        let streamConfig = SCStreamConfiguration()
        streamConfig.width = Int(encoderConfig.width)
        streamConfig.height = Int(encoderConfig.height)
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(encoderConfig.fps))
        streamConfig.pixelFormat = encoderConfig.capturePixelFormat
        streamConfig.colorSpaceName = (encoderConfig.colorSpace == .displayP3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        streamConfig.scalesToFit = false
        streamConfig.showsCursor = showsCursor
        streamConfig.capturesAudio = captureAudio
        if captureAudio {
            streamConfig.sampleRate = 48_000
            streamConfig.channelCount = 2
            streamConfig.excludesCurrentProcessAudio = true
        }
        streamConfig.queueDepth = 2

        self.activeFilter = filter
        self.activeStreamConfig = streamConfig

        let scStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if captureAudio {
            try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try await scStream.startCapture()
        self.stream = scStream

        // Guarantee an initial frame even on a completely static newly-created virtual display
        // where ScreenCaptureKit might not emit a .complete frame until pixel movement occurs.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self else { return }
            let count = self.statsLock.withLock { $0.framesCaptured }
            if count == 0 {
                await self.captureAndEncodeInitialSnapshot()
            }
        }
    }

    private func encodeAndEmit(pixelBuffer: CVPixelBuffer, pts: CMTime) {
        if let lossless = losslessEncoder {
            if let pkt = try? lossless.encode(pixelBuffer: pixelBuffer) {
                let bytes = pkt.payload.count + TDFrameHeader.byteSize
                statsLock.withLock { $0.bytesEncoded += UInt64(bytes) }
                onPackets([pkt])
            }
        } else {
            try? encoder?.encode(pixelBuffer: pixelBuffer, presentationTimeStamp: pts)
        }
    }

    private func captureAndEncodeInitialSnapshot() async {
        guard let filter = activeFilter, let cfg = activeStreamConfig else { return }
        guard encoder != nil || losslessEncoder != nil else { return }
        do {
            let sb = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: cfg)
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            let boxed = SendableCapturedBuffer(pixelBuffer: pb)
            statsLock.withLock { st in
                st.framesCaptured += 1
                st.lastBuffer = boxed
            }
            sampleQueue.async { [weak self] in
                guard let self else { return }
                self.encoder?.forceNextKeyframe()
                self.losslessEncoder?.forceNextFullFrame()
                let nowPTS = CMClockGetTime(CMClockGetHostTimeClock())
                self.encodeAndEmit(pixelBuffer: boxed.pixelBuffer, pts: nowPTS)
            }
        } catch {
            // Non-fatal: normal SCStream frames will still arrive on display activity.
        }
    }

    public func forceKeyframe() {
        encoder?.forceNextKeyframe()
        losslessEncoder?.forceNextFullFrame()
        // If the display is static, immediately re-encode the cached pixel buffer as a keyframe
        // so dedicated video channels and newly attached receivers render instantly without waiting.
        let cached = statsLock.withLock { $0.lastBuffer }
        if let cached, (encoder != nil || losslessEncoder != nil) {
            sampleQueue.async { [weak self] in
                guard let self else { return }
                self.encoder?.forceNextKeyframe()
                self.losslessEncoder?.forceNextFullFrame()
                let nowPTS = CMClockGetTime(CMClockGetHostTimeClock())
                self.encodeAndEmit(pixelBuffer: cached.pixelBuffer, pts: nowPTS)
            }
        } else {
            Task { [weak self] in
                await self?.captureAndEncodeInitialSnapshot()
            }
        }
    }

    public func stop() async {
        statsLock.withLock { $0.isStopping = true }
        if let scStream = stream {
            try? await scStream.stopCapture()
            stream = nil
        }
        statsLock.withLock { $0.lastBuffer = nil }
        activeFilter = nil
        activeStreamConfig = nil
        encoder?.invalidate()
        encoder = nil
        losslessEncoder = nil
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
        let boxed = SendableCapturedBuffer(pixelBuffer: pixelBuffer)
        statsLock.withLock { st in
            st.framesCaptured += 1
            st.lastBuffer = boxed
        }
        encodeAndEmit(pixelBuffer: pixelBuffer, pts: pts)
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let intentionallyStopping = statsLock.withLock { $0.isStopping }
        guard !intentionallyStopping else { return }
        let desc = error.localizedDescription
        onError("Capture stream #\(streamID) stopped: \(desc)")
        onStreamStopped?(streamID, desc)
    }
}
