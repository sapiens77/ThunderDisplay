import Foundation
import AVFoundation
import CoreMedia
import os

/// Compact lossless 16-bit interleaved PCM audio frame payload (48kHz stereo = ~1.54 Mbps).
/// Wire layout: [sampleRate:4B][channels:1B][bitsPerSample:1B][frameCount:2B][pcmBytes...]
public struct TDAudioPacketPayload: Sendable, Equatable {
    public static let headerSize = 8
    public let sampleRate: UInt32
    public let channels: UInt8
    public let bitsPerSample: UInt8
    public let frameCount: UInt16
    public let pcmData: Data

    public init(
        sampleRate: UInt32 = 48_000,
        channels: UInt8 = 2,
        bitsPerSample: UInt8 = 16,
        frameCount: UInt16,
        pcmData: Data
    ) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerSample = bitsPerSample
        self.frameCount = frameCount
        self.pcmData = pcmData
    }

    public func serialize() -> Data {
        var data = Data(capacity: Self.headerSize + pcmData.count)
        data.appendBigEndian(sampleRate)
        data.append(channels)
        data.append(bitsPerSample)
        data.appendBigEndian(frameCount)
        data.append(pcmData)
        return data
    }

    public static func deserialize(from data: Data) throws -> TDAudioPacketPayload {
        guard data.count >= Self.headerSize else {
            throw TDProtocolError.invalidVideoFormatPayload
        }
        let sampleRate = data.readBigEndianUInt32(at: 0)
        let channels = data[data.startIndex + 4]
        let bits = data[data.startIndex + 5]
        let frames = data.readBigEndianUInt16(at: 6)
        let pcm = Data(data[(data.startIndex + Self.headerSize)...])
        return TDAudioPacketPayload(
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bits,
            frameCount: frames,
            pcmData: pcm
        )
    }

    /// Converts a ScreenCaptureKit audio CMSampleBuffer (Float32 planar or interleaved)
    /// into a compact interleaved 16-bit PCM `TDAudioPacketPayload`.
    public static func from(sampleBuffer: CMSampleBuffer) -> TDAudioPacketPayload? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        let asbd = asbdPtr.pointee
        let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numFrames > 0, numFrames <= Int(UInt16.max) else { return nil }

        let channels = max(1, min(2, Int(asbd.mChannelsPerFrame)))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        guard isFloat, asbd.mBitsPerChannel == 32 else { return nil }

        var blockBuffer: CMBlockBuffer?
        let listSize = MemoryLayout<AudioBufferList>.size + max(0, channels - 1) * MemoryLayout<AudioBuffer>.size
        let rawList = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawList.deallocate() }
        let ablPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: listSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        var pcmInt16 = [Int16](repeating: 0, count: numFrames * channels)

        if isNonInterleaved && buffers.count >= channels {
            for ch in 0..<channels {
                guard let mData = buffers[ch].mData else { continue }
                let floats = mData.assumingMemoryBound(to: Float.self)
                for f in 0..<numFrames {
                    let clamped = max(-1.0, min(1.0, floats[f]))
                    pcmInt16[f * channels + ch] = Int16(clamped * 32767.0)
                }
            }
        } else if let mData = buffers.first?.mData {
            let floats = mData.assumingMemoryBound(to: Float.self)
            let totalSamples = numFrames * channels
            for i in 0..<totalSamples {
                let clamped = max(-1.0, min(1.0, floats[i]))
                pcmInt16[i] = Int16(clamped * 32767.0)
            }
        } else {
            return nil
        }

        let pcmData = pcmInt16.withUnsafeBytes { Data($0) }
        return TDAudioPacketPayload(
            sampleRate: UInt32(asbd.mSampleRate.rounded()),
            channels: UInt8(channels),
            bitsPerSample: 16,
            frameCount: UInt16(numFrames),
            pcmData: pcmData
        )
    }

    /// Converts this PCM payload into an `AVAudioPCMBuffer` ready for `AVAudioPlayerNode`.
    public func toPCMBuffer() -> AVAudioPCMBuffer? {
        guard channels >= 1, channels <= 2, frameCount > 0, sampleRate > 0 else { return nil }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRate),
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else {
            return nil
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let chCount = Int(channels)
        let fCount = Int(frameCount)
        let expectedBytes = fCount * chCount * MemoryLayout<Int16>.size
        guard pcmData.count >= expectedBytes, let floatChannelData = buffer.floatChannelData else {
            return nil
        }

        pcmData.withUnsafeBytes { raw in
            let int16Ptr = raw.bindMemory(to: Int16.self)
            for ch in 0..<chCount {
                let dst = floatChannelData[ch]
                for f in 0..<fCount {
                    dst[f] = Float(int16Ptr[f * chCount + ch]) / 32767.0
                }
            }
        }
        return buffer
    }
}

/// Ultra-low-latency system audio receiver & player on the Display Hub Mac via `AVAudioEngine`.
public final class TDAudioPlayer: @unchecked Sendable {
    private let audioQueue = DispatchQueue(label: "com.thunderdisplay.audio.player", qos: .userInteractive)
    private let stateLock = OSAllocatedUnfairLock(initialState: State())
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var currentSampleRate: UInt32 = 0
    private var currentChannels: UInt8 = 0

    private struct State {
        var isEnabled: Bool = false
        var queuedBuffers: Int = 0
    }

    public init() {}

    public func setEnabled(_ enabled: Bool) {
        stateLock.withLock { $0.isEnabled = enabled }
        if !enabled {
            stop()
        }
    }

    public func enqueueAudioPacket(_ packet: TDPacket) {
        let enabled = stateLock.withLock { $0.isEnabled }
        guard enabled else { return }

        audioQueue.async { [weak self] in
            guard let self else { return }
            guard let payload = try? TDAudioPacketPayload.deserialize(from: packet.payload),
                  let pcmBuffer = payload.toPCMBuffer() else {
                return
            }
            self.schedule(buffer: pcmBuffer, sampleRate: payload.sampleRate, channels: payload.channels)
        }
    }

    private func schedule(buffer: AVAudioPCMBuffer, sampleRate: UInt32, channels: UInt8) {
        let queued = stateLock.withLock { $0.queuedBuffers }
        // Drop excess audio buffers if > 8 queued (~160ms) to keep lip-sync tight.
        if queued >= 8 { return }

        if engine == nil || currentSampleRate != sampleRate || currentChannels != channels {
            setupEngine(sampleRate: sampleRate, channels: channels)
        }
        guard let engine, let playerNode else { return }
        if !engine.isRunning {
            try? engine.start()
        }
        if !playerNode.isPlaying {
            playerNode.play()
        }

        stateLock.withLock { $0.queuedBuffers += 1 }
        playerNode.scheduleBuffer(buffer) { [weak self] in
            self?.stateLock.withLock { st in
                if st.queuedBuffers > 0 { st.queuedBuffers -= 1 }
            }
        }
    }

    private func setupEngine(sampleRate: UInt32, channels: UInt8) {
        teardownEngine()
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRate),
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else {
            return
        }
        let eng = AVAudioEngine()
        let node = AVAudioPlayerNode()
        eng.attach(node)
        eng.connect(node, to: eng.mainMixerNode, format: format)
        do {
            try eng.start()
            node.play()
            self.engine = eng
            self.playerNode = node
            self.currentSampleRate = sampleRate
            self.currentChannels = channels
        } catch {
            teardownEngine()
        }
    }

    public func stop() {
        audioQueue.async { [weak self] in
            self?.teardownEngine()
        }
    }

    private func teardownEngine() {
        playerNode?.stop()
        engine?.stop()
        playerNode = nil
        engine = nil
        currentSampleRate = 0
        currentChannels = 0
        stateLock.withLock { $0.queuedBuffers = 0 }
    }

    deinit {
        playerNode?.stop()
        engine?.stop()
    }
}
