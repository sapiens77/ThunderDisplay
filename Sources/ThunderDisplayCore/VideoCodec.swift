import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox
import os

public enum TDVideoCodecError: Error, LocalizedError {
    case compressionSessionCreationFailed(OSStatus)
    case encodingFailed(OSStatus)
    case formatDescriptionCreationFailed(OSStatus)
    case sampleBufferCreationFailed(OSStatus)
    case missingFormatDescription

    public var errorDescription: String? {
        switch self {
        case .compressionSessionCreationFailed(let s):
            return "VTCompressionSession creation failed (OSStatus=\(s))"
        case .encodingFailed(let s):
            return "VideoToolbox encoding failed (OSStatus=\(s))"
        case .formatDescriptionCreationFailed(let s):
            return "CMVideoFormatDescription creation failed (OSStatus=\(s))"
        case .sampleBufferCreationFailed(let s):
            return "CMSampleBuffer creation failed (OSStatus=\(s))"
        case .missingFormatDescription:
            return "No video format description received yet for this stream."
        }
    }
}

public struct TDEncoderConfig: Sendable, Equatable {
    public var streamID: UInt16
    public var width: Int32
    public var height: Int32
    public var fps: Int
    public var bitrateMbps: Int
    public var qualityProfile: TDQualityProfile
    public var colorSpace: TDColorSpace
    public var codec: TDVideoCodec { qualityProfile.codec }

    public var capturePixelFormat: OSType {
        switch qualityProfile {
        case .losslessLZ4, .crisp444:
            return kCVPixelFormatType_32BGRA
        case .studio44410:
            return kCVPixelFormatType_ARGB2101010LEPacked
        case .vivid10Bit:
            return kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case .balanced, .h264Fast:
            return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
    }

    public init(
        streamID: UInt16,
        width: Int32,
        height: Int32,
        fps: Int = 60,
        bitrateMbps: Int = 150,
        qualityProfile: TDQualityProfile = .crisp444,
        colorSpace: TDColorSpace = .displayP3
    ) {
        self.streamID = streamID
        // Ensure even dimensions required by NV12/HEVC hardware encoders.
        self.width = max(64, width & ~1)
        self.height = max(64, height & ~1)
        self.fps = max(15, min(120, fps))
        self.bitrateMbps = max(10, min(400, bitrateMbps))
        self.qualityProfile = qualityProfile
        self.colorSpace = colorSpace
    }

    public init(
        streamID: UInt16,
        width: Int32,
        height: Int32,
        fps: Int = 60,
        bitrateMbps: Int = 100,
        codec: TDVideoCodec
    ) {
        self.init(
            streamID: streamID,
            width: width,
            height: height,
            fps: fps,
            bitrateMbps: bitrateMbps,
            qualityProfile: codec == .hevc ? .balanced : .h264Fast
        )
    }
}

/// Hardware low-latency HEVC / H.264 encoder powered by Apple Silicon VideoToolbox.
public final class TDVideoEncoder: @unchecked Sendable {
    public let config: TDEncoderConfig
    private var session: VTCompressionSession?
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let onPackets: @Sendable ([TDPacket]) -> Void

    private struct State {
        var forceKeyframeNext: Bool = true
        var lastFormatPayload: Data?
        var encodedFrameCount: UInt64 = 0
        var isInvalidated: Bool = false
    }

    public init(config: TDEncoderConfig, onPackets: @escaping @Sendable ([TDPacket]) -> Void) throws {
        self.config = config
        self.onPackets = onPackets

        let codecType: CMVideoCodecType = (config.codec == .hevc) ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]

        var createdSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: config.width,
            height: config.height,
            codecType: codecType,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &createdSession
        )

        guard status == noErr, let session = createdSession else {
            throw TDVideoCodecError.compressionSessionCreationFailed(status)
        }
        self.session = session
        configureSession(session)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    private func configureSession(_ session: VTCompressionSession) {
        let bitrateBps = config.bitrateMbps * 1_000_000
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        // Critical for zero-stutter live display: disable lookahead frame buffering completely.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: config.fps))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrateBps))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: config.fps * 5))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 5.0))

        // Signal Display P3 or Rec.709 colorimetry in the bitstream.
        if config.colorSpace == .displayP3 {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_P3_D65)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        } else {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        }

        switch config.qualityProfile {
        case .losslessLZ4, .crisp444:
            let rc = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: "HEVC_Main444_AutoLevel" as CFString)
            if rc != noErr {
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
            }
        case .studio44410:
            let rc = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: "HEVC_Main44410_AutoLevel" as CFString)
            if rc != noErr {
                let fallback10 = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main10_AutoLevel)
                if fallback10 != noErr {
                    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
                }
            }
        case .vivid10Bit:
            let rc = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main10_AutoLevel)
            if rc != noErr {
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
            }
        case .balanced:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        case .h264Fast:
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        }
    }

    public func forceNextKeyframe() {
        lock.withLock { $0.forceKeyframeNext = true }
    }

    public func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime) throws {
        guard let session else { return }
        let (isInvalidated, shouldForceKey) = lock.withLock { st -> (Bool, Bool) in
            if st.isInvalidated { return (true, false) }
            let force = st.forceKeyframeNext
            st.forceKeyframeNext = false
            return (false, force)
        }
        guard !isInvalidated else { return }

        var frameProps: CFDictionary?
        if shouldForceKey {
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
        }

        let captureTimestampMs = TDMonotonicClock.milliseconds()
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: CMTime(value: 1, timescale: CMTimeScale(config.fps)),
            frameProperties: frameProps,
            infoFlagsOut: nil
        ) { [weak self] encodeStatus, _, sampleBuffer in
            guard let self, encodeStatus == noErr, let sampleBuffer else { return }
            self.handleEncodedSampleBuffer(sampleBuffer, timestampMs: captureTimestampMs)
        }

        if status != noErr {
            throw TDVideoCodecError.encodingFailed(status)
        }
    }

    public func flush() {
        guard let session else { return }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    public func invalidate() {
        lock.withLock { $0.isInvalidated = true }
        if let session {
            VTCompressionSessionInvalidate(session)
            self.session = nil
        }
    }

    deinit {
        invalidate()
    }

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer, timestampMs: UInt32) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let isKeyframe = Self.isKeyframe(sampleBuffer)

        var packets: [TDPacket] = []

        if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            if let formatPayload = Self.extractFormatPayload(from: formatDesc, codec: config.codec, is10Bit: config.qualityProfile.is10Bit) {
                let serialized = formatPayload.serialize()
                let shouldEmitFormat: Bool = lock.withLock { st in
                    let changed = st.lastFormatPayload != serialized
                    if changed { st.lastFormatPayload = serialized }
                    return isKeyframe || changed
                }
                if shouldEmitFormat {
                    let flags: TDFrameFlags = (config.codec == .hevc) ? [.hevc] : []
                    packets.append(
                        TDPacket(
                            type: .videoFormat,
                            flags: flags,
                            streamID: config.streamID,
                            payload: serialized,
                            timestampMs: timestampMs
                        )
                    )
                }
            }
        }

        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, totalLength > 0 else { return }

        var frameData = Data(count: totalLength)
        let copyStatus = frameData.withUnsafeMutableBytes { dest -> OSStatus in
            guard let base = dest.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: totalLength, destination: base)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        var flags: TDFrameFlags = []
        if isKeyframe { flags.insert(.keyframe) }
        if config.codec == .hevc { flags.insert(.hevc) }

        packets.append(
            TDPacket(
                type: .videoFrame,
                flags: flags,
                streamID: config.streamID,
                payload: frameData,
                timestampMs: timestampMs
            )
        )

        lock.withLock { $0.encodedFrameCount += 1 }
        onPackets(packets)
    }

    private static func isKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first
        else {
            return true
        }
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            return !notSync
        }
        return true
    }

    public static func extractFormatPayload(from formatDesc: CMFormatDescription, codec: TDVideoCodec, is10Bit: Bool = false) -> TDVideoFormatPayload? {
        let dims = CMVideoFormatDescriptionGetDimensions(formatDesc)
        var parameterSets: [Data] = []
        var nalHeaderLen: Int32 = 4

        if codec == .hevc {
            var count: Int = 0
            let countStatus = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: &nalHeaderLen
            )
            guard countStatus == noErr, count > 0 else { return nil }
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size: Int = 0
                let rc = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: i,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if rc == noErr, let ptr, size > 0 {
                    parameterSets.append(Data(bytes: ptr, count: size))
                }
            }
        } else {
            var count: Int = 0
            let countStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &count,
                nalUnitHeaderLengthOut: &nalHeaderLen
            )
            guard countStatus == noErr, count > 0 else { return nil }
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size: Int = 0
                let rc = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: i,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if rc == noErr, let ptr, size > 0 {
                    parameterSets.append(Data(bytes: ptr, count: size))
                }
            }
        }

        guard !parameterSets.isEmpty else { return nil }
        return TDVideoFormatPayload(
            codec: codec,
            width: UInt32(max(0, dims.width)),
            height: UInt32(max(0, dims.height)),
            nalUnitHeaderLength: UInt8(max(1, nalHeaderLen)),
            parameterSets: parameterSets,
            is10Bit: is10Bit
        )
    }
}

/// Rebuilds `CMSampleBuffer` instances from received `.videoFormat` and `.videoFrame` packets
/// so they can be directly enqueued into `AVSampleBufferDisplayLayer` for hardware zero-copy rendering.
public final class TDVideoSampleRebuilder: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var formatDescription: CMVideoFormatDescription?
        var waitingForKeyframe: Bool = true
        var frameIndex: Int64 = 0
    }

    public init() {}

    public func reset() {
        lock.withLock { st in
            st.waitingForKeyframe = true
        }
    }

    public func updateFormat(from payload: TDVideoFormatPayload) throws {
        let desc = try Self.makeFormatDescription(from: payload)
        lock.withLock { st in
            st.formatDescription = desc
            st.waitingForKeyframe = true
        }
    }

    public func buildSampleBuffer(from packet: TDPacket) throws -> CMSampleBuffer? {
        let isKey = packet.header.flags.contains(.keyframe)
        let stateSnapshot: (CMVideoFormatDescription?, Bool, Int64) = lock.withLock { st in
            if st.waitingForKeyframe {
                guard isKey else { return (st.formatDescription, false, st.frameIndex) }
                st.waitingForKeyframe = false
            }
            let idx = st.frameIndex
            st.frameIndex += 1
            return (st.formatDescription, true, idx)
        }

        guard let formatDesc = stateSnapshot.0 else {
            throw TDVideoCodecError.missingFormatDescription
        }
        guard stateSnapshot.1 else {
            // Waiting for first keyframe after format change or reset.
            return nil
        }

        let payload = packet.payload
        guard !payload.isEmpty else { return nil }

        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: payload.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: payload.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw TDVideoCodecError.sampleBufferCreationFailed(createStatus)
        }

        let replaceStatus = payload.withUnsafeBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: payload.count
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else {
            throw TDVideoCodecError.sampleBufferCreationFailed(replaceStatus)
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 60),
            presentationTimeStamp: CMTime(value: stateSnapshot.2, timescale: 60),
            decodeTimeStamp: .invalid
        )
        var sampleSize = payload.count
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sampleBuffer else {
            throw TDVideoCodecError.sampleBufferCreationFailed(sbStatus)
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !isKey {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }
        return sampleBuffer
    }

    public static func makeFormatDescription(from payload: TDVideoFormatPayload) throws -> CMVideoFormatDescription {
        guard !payload.parameterSets.isEmpty else {
            throw TDProtocolError.invalidVideoFormatPayload
        }

        let sizes = payload.parameterSets.map { $0.count }
        var pointers: [UnsafePointer<UInt8>] = []
        pointers.reserveCapacity(payload.parameterSets.count)

        // Allocate temporary contiguous copies to guarantee stable pointers across the C call.
        var buffers: [UnsafeMutablePointer<UInt8>] = []
        defer {
            for buf in buffers { buf.deallocate() }
        }
        for ps in payload.parameterSets {
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: ps.count)
            ps.copyBytes(to: buf, count: ps.count)
            buffers.append(buf)
            pointers.append(UnsafePointer(buf))
        }

        var formatDesc: CMVideoFormatDescription?
        let status: OSStatus
        if payload.codec == .hevc {
            status = pointers.withUnsafeBufferPointer { ptrBuf in
                sizes.withUnsafeBufferPointer { sizeBuf in
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: payload.parameterSets.count,
                        parameterSetPointers: ptrBuf.baseAddress!,
                        parameterSetSizes: sizeBuf.baseAddress!,
                        nalUnitHeaderLength: Int32(payload.nalUnitHeaderLength),
                        extensions: nil,
                        formatDescriptionOut: &formatDesc
                    )
                }
            }
        } else {
            status = pointers.withUnsafeBufferPointer { ptrBuf in
                sizes.withUnsafeBufferPointer { sizeBuf in
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: payload.parameterSets.count,
                        parameterSetPointers: ptrBuf.baseAddress!,
                        parameterSetSizes: sizeBuf.baseAddress!,
                        nalUnitHeaderLength: Int32(payload.nalUnitHeaderLength),
                        formatDescriptionOut: &formatDesc
                    )
                }
            }
        }

        guard status == noErr, let formatDesc else {
            throw TDVideoCodecError.formatDescriptionCreationFailed(status)
        }
        return formatDesc
    }
}

/// Dedicated Apple Silicon hardware decoder (`VTDecompressionSession`) producing IOSurface-backed
/// `CVPixelBuffer` frames synchronously in ~1ms with zero playback-clock buffering.
/// Supports 10-bit (`ARGB2101010LEPacked`) Metal/EDR output with automatic 8-bit `32BGRA` fallback.
public final class TDHardwareVideoDecoder: @unchecked Sendable {
    private let rebuilder = TDVideoSampleRebuilder()
    private var session: VTDecompressionSession?
    private var activeFormatDesc: CMVideoFormatDescription?
    public var prefer10BitOutput: Bool

    public init(prefer10BitOutput: Bool = true) {
        self.prefer10BitOutput = prefer10BitOutput
    }

    public func updateFormat(from payload: TDVideoFormatPayload) throws {
        let newDesc = try TDVideoSampleRebuilder.makeFormatDescription(from: payload)
        try rebuilder.updateFormat(from: payload)

        if let existing = session,
           VTDecompressionSessionCanAcceptFormatDescription(existing, formatDescription: newDesc) {
            activeFormatDesc = newDesc
            return
        }

        invalidate()

        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true
        ]

        // Use native 10-bit RGB10A2 output specifically for 10-bit HEVC streams (zero 8-bit conversion penalty!).
        let candidateFormats: [OSType] = (prefer10BitOutput && payload.is10Bit && payload.codec == .hevc)
            ? [kCVPixelFormatType_ARGB2101010LEPacked, kCVPixelFormatType_32BGRA]
            : [kCVPixelFormatType_32BGRA]

        var created: VTDecompressionSession?
        var lastStatus: OSStatus = noErr
        for pixFmt in candidateFormats {
            let destAttrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: pixFmt,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true
            ]
            lastStatus = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                formatDescription: newDesc,
                decoderSpecification: decoderSpec as CFDictionary,
                imageBufferAttributes: destAttrs as CFDictionary,
                outputCallback: nil,
                decompressionSessionOut: &created
            )
            if lastStatus == noErr, created != nil {
                break
            }
        }

        guard lastStatus == noErr, let created else {
            throw TDVideoCodecError.formatDescriptionCreationFailed(lastStatus)
        }

        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        self.session = created
        self.activeFormatDesc = newDesc
    }

    public func reset() {
        rebuilder.reset()
    }

    /// Synchronously decodes a single compressed packet into an IOSurface-backed `CVPixelBuffer`.
    /// Must be called on a dedicated serial background queue.
    public func decode(packet: TDPacket) throws -> CVPixelBuffer? {
        guard let session else {
            throw TDVideoCodecError.missingFormatDescription
        }
        guard let sampleBuffer = try rebuilder.buildSampleBuffer(from: packet) else {
            return nil
        }

        nonisolated(unsafe) var decodedBuffer: CVPixelBuffer?
        nonisolated(unsafe) var decodeErr: OSStatus = noErr

        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [], // Synchronous low-latency decode: callback executes inline before returning.
            infoFlagsOut: nil
        ) { cbStatus, _, imageBuffer, _, _ in
            decodeErr = cbStatus
            if cbStatus == noErr, let imageBuffer {
                decodedBuffer = imageBuffer
            }
        }

        if status != noErr {
            rebuilder.reset()
            throw TDVideoCodecError.encodingFailed(status)
        }
        if decodeErr != noErr {
            rebuilder.reset()
            throw TDVideoCodecError.encodingFailed(decodeErr)
        }
        return decodedBuffer
    }

    public func invalidate() {
        if let session {
            VTDecompressionSessionInvalidate(session)
            self.session = nil
        }
        activeFormatDesc = nil
    }

    deinit {
        invalidate()
    }
}
