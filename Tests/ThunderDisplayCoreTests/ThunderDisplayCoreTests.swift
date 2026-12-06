import XCTest
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
@testable import ThunderDisplayCore

final class ThunderDisplayCoreTests: XCTestCase {

    func testVersionMetadata() {
        XCTAssertEqual(ThunderDisplayVersion.current, "0.4.9")
        XCTAssertEqual(ThunderDisplayVersion.protocolVersion, 1)
        XCTAssertEqual(ThunderDisplayVersion.bonjourServiceType, "_thunderdisplay._tcp")
        // Verify odd encoder dimensions are normalized to even for NV12/HEVC compatibility.
        let cfg = TDEncoderConfig(streamID: 0, width: 1601, height: 1067, qualityProfile: .crisp444, colorSpace: .displayP3)
        XCTAssertEqual(cfg.width, 1600)
        XCTAssertEqual(cfg.height, 1066)
        XCTAssertEqual(cfg.capturePixelFormat, kCVPixelFormatType_32BGRA)
        XCTAssertEqual(cfg.colorSpace, .displayP3)
        let cfg10 = TDEncoderConfig(streamID: 1, width: 1920, height: 1080, qualityProfile: .studio44410)
        XCTAssertEqual(cfg10.capturePixelFormat, kCVPixelFormatType_ARGB2101010LEPacked)
    }

    func testBitExactLosslessLZ4TileRoundTripAndDiff() throws {
        let width = 1280
        let height = 720
        let rowBytes = width * 4

        var pb: CVPixelBuffer?
        let rc = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
        XCTAssertEqual(rc, kCVReturnSuccess)
        let srcPB = try XCTUnwrap(pb)

        // Fill Frame 1 with synthetic gradient + sharp high-frequency text-like bars
        var expectedBytes = [UInt8](repeating: 0, count: rowBytes * height)
        CVPixelBufferLockBaseAddress(srcPB, [])
        let srcBase = CVPixelBufferGetBaseAddress(srcPB)!.assumingMemoryBound(to: UInt8.self)
        let srcStride = CVPixelBufferGetBytesPerRow(srcPB)
        for y in 0..<height {
            for x in 0..<width {
                let b = UInt8((x * 3 + y) & 0xFF)
                let g = UInt8(((x ^ y) & 1 == 0) ? 240 : 16)
                let r = UInt8((y * 2) & 0xFF)
                let a: UInt8 = 255
                let sOff = y * srcStride + x * 4
                let eOff = y * rowBytes + x * 4
                srcBase[sOff] = b; srcBase[sOff + 1] = g; srcBase[sOff + 2] = r; srcBase[sOff + 3] = a
                expectedBytes[eOff] = b; expectedBytes[eOff + 1] = g; expectedBytes[eOff + 2] = r; expectedBytes[eOff + 3] = a
            }
        }
        CVPixelBufferUnlockBaseAddress(srcPB, [])

        let encoder = TDLosslessTileEncoder(streamID: 0, tileSize: 64)
        let assembler = TDLosslessTileAssembler()

        // 1. Full frame bit-exact verification
        let t0 = DispatchTime.now().uptimeNanoseconds
        let fullPkt = try XCTUnwrap(try encoder.encode(pixelBuffer: srcPB))
        let assembled1 = try assembler.assemble(packet: fullPkt)
        let fullMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
        XCTAssertTrue(assembled1.isFullFrame)
        XCTAssertEqual(fullPkt.header.type, .losslessTileFrame)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(assembled1.pixelBuffer))

        // Compare every single byte of all 921,600 pixels (3.68 MB) for 0-bit error!
        CVPixelBufferLockBaseAddress(assembled1.pixelBuffer, .readOnly)
        let dstBase = CVPixelBufferGetBaseAddress(assembled1.pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        let dstStride = CVPixelBufferGetBytesPerRow(assembled1.pixelBuffer)
        expectedBytes.withUnsafeBytes { expRaw in
            let expPtr = expRaw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                XCTAssertEqual(memcmp(dstBase + y * dstStride, expPtr + y * rowBytes, rowBytes), 0, "Row \(y) must match bit-for-bit")
            }
        }
        CVPixelBufferUnlockBaseAddress(assembled1.pixelBuffer, .readOnly)

        // 2. Partial diff frame (modify only 1 tile at top-left 64x64)
        CVPixelBufferLockBaseAddress(srcPB, [])
        for y in 4..<40 {
            for x in 4..<40 {
                let sOff = y * srcStride + x * 4
                let eOff = y * rowBytes + x * 4
                srcBase[sOff] = 0x11; srcBase[sOff + 1] = 0x99; srcBase[sOff + 2] = 0xEE; srcBase[sOff + 3] = 0xFF
                expectedBytes[eOff] = 0x11; expectedBytes[eOff + 1] = 0x99; expectedBytes[eOff + 2] = 0xEE; expectedBytes[eOff + 3] = 0xFF
            }
        }
        CVPixelBufferUnlockBaseAddress(srcPB, [])

        let t1 = DispatchTime.now().uptimeNanoseconds
        let diffPkt = try XCTUnwrap(try encoder.encode(pixelBuffer: srcPB))
        let assembled2 = try assembler.assemble(packet: diffPkt)
        let diffMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000_000.0
        XCTAssertFalse(assembled2.isFullFrame)
        XCTAssertEqual(assembled2.tileCount, 1, "Only the single modified 64x64 tile should be transmitted")
        XCTAssertLessThan(diffPkt.payload.count, 16_500)

        CVPixelBufferLockBaseAddress(assembled2.pixelBuffer, .readOnly)
        let dstBase2 = CVPixelBufferGetBaseAddress(assembled2.pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        let dstStride2 = CVPixelBufferGetBytesPerRow(assembled2.pixelBuffer)
        expectedBytes.withUnsafeBytes { expRaw in
            let expPtr = expRaw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                XCTAssertEqual(memcmp(dstBase2 + y * dstStride2, expPtr + y * rowBytes, rowBytes), 0, "Post-diff row \(y) must match bit-for-bit")
            }
        }
        CVPixelBufferUnlockBaseAddress(assembled2.pixelBuffer, .readOnly)

        // 3. Unchanged frame emits nil (0 bytes sent)
        XCTAssertNil(try encoder.encode(pixelBuffer: srcPB))

        print(String(format: "[BENCH-LOSSLESS] 1280x720 Full=%.2fms (%d bytes), 1-Tile Diff=%.2fms (%d bytes) -> 0-bit exact!",
                     fullMs, fullPkt.payload.count, diffMs, diffPkt.payload.count))
    }

    @MainActor
    func testMetalEDR10BitPixelFormatSupport() {
        XCTAssertEqual(TDMetalSurfaceView.metalPixelFormat(for: kCVPixelFormatType_32BGRA), .bgra8Unorm)
        XCTAssertEqual(TDMetalSurfaceView.metalPixelFormat(for: kCVPixelFormatType_ARGB2101010LEPacked), .bgr10a2Unorm)
        XCTAssertEqual(TDMetalSurfaceView.metalPixelFormat(for: kCVPixelFormatType_64RGBAHalf), .rgba16Float)
        let isCI = ProcessInfo.processInfo.environment["CI"] == "true"
        let metalView = TDMetalSurfaceView(frame: NSRect(x: 0, y: 0, width: 320, height: 180), edrEnabled: true)
        if !isCI {
            XCTAssertNotNil(metalView, "Apple Silicon Metal EDR surface view must initialize cleanly")
            XCTAssertTrue(metalView?.edrEnabled == true)
        }
    }

    func testCursorStatePayloadRoundTrip() throws {
        let original = TDCursorStatePayload(visible: true, style: 2, normalizedX: 0.37525, normalizedY: 0.8125)
        let bytes = original.serialize()
        XCTAssertEqual(bytes.count, TDCursorStatePayload.byteSize)

        let decoded = try TDCursorStatePayload.deserialize(from: bytes)
        XCTAssertEqual(decoded.visible, true)
        XCTAssertEqual(decoded.style, 2)
        XCTAssertEqual(decoded.normalizedX, 0.37525, accuracy: 0.00001)
        XCTAssertEqual(decoded.normalizedY, 0.8125, accuracy: 0.00001)

        let pkt = TDPacket(type: .cursorState, streamID: 1, payload: bytes)
        let hdr = try TDFrameHeader.deserialize(from: pkt.header.serialize())
        XCTAssertEqual(hdr.type, .cursorState)
        XCTAssertEqual(hdr.streamID, 1)
    }

    func testAudioPacketPayloadRoundTripAndPCMBuffer() throws {
        // Synthesize 480 stereo frames (10ms @ 48kHz) of 16-bit PCM sine wave
        let frameCount = 480
        var samples = [Int16](repeating: 0, count: frameCount * 2)
        for i in 0..<frameCount {
            let v = Int16(sin(Double(i) * 0.1) * 16000.0)
            samples[i * 2] = v
            samples[i * 2 + 1] = -v
        }
        let pcmData = samples.withUnsafeBytes { Data($0) }
        let payload = TDAudioPacketPayload(
            sampleRate: 48_000,
            channels: 2,
            bitsPerSample: 16,
            frameCount: UInt16(frameCount),
            pcmData: pcmData
        )

        let wire = payload.serialize()
        let decoded = try TDAudioPacketPayload.deserialize(from: wire)
        XCTAssertEqual(decoded, payload)

        let pcmBuf = try XCTUnwrap(decoded.toPCMBuffer())
        XCTAssertEqual(Int(pcmBuf.frameLength), frameCount)
        XCTAssertEqual(pcmBuf.format.channelCount, 2)
        XCTAssertEqual(pcmBuf.format.sampleRate, 48_000)

        let packet = TDPacket(type: .audioFrame, streamID: 0, payload: wire)
        let headerRoundTrip = try TDFrameHeader.deserialize(from: packet.header.serialize())
        XCTAssertEqual(headerRoundTrip.type, .audioFrame)
    }

    func testPortraitMonitorRotationMetadata() throws {
        let portrait = TDMonitorSpec(
            streamID: 1,
            remoteDisplayID: 202,
            name: "Portrait Coding Monitor",
            pixelWidth: 1080,
            pixelHeight: 1920,
            logicalWidth: 1080,
            logicalHeight: 1920,
            scaleFactor: 1.0,
            refreshRate: 60.0,
            sizeMillimetersWidth: 527.0,
            sizeMillimetersHeight: 296.0,
            rotationDegrees: 90
        )
        XCTAssertTrue(portrait.isPortrait)
        XCTAssertTrue(portrait.summaryLabel.contains("90°"))
        let pkt = try TDControlMessage.monitorInventory(monitors: [portrait]).toPacket()
        let decoded = try TDControlMessage.from(packet: pkt)
        XCTAssertEqual(decoded, .monitorInventory(monitors: [portrait]))
    }

    func testDedicatedVideoStreamBindingControlMessage() throws {
        let bind = TDControlMessage.bindVideoStream(streamID: 2)
        let pkt = try bind.toPacket()
        let decoded = try TDControlMessage.from(packet: pkt)
        XCTAssertEqual(decoded, bind)
    }

    func testUserPreferencesPersistence() {
        let suite = "com.thunderdisplay.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = TDUserPreferences(defaults: defaults)
        XCTAssertEqual(prefs.hostQualityProfile, .crisp444)
        XCTAssertEqual(prefs.hostBitrateMbps, 150)
        XCTAssertTrue(prefs.clientAutoReconnect)

        prefs.hostQualityProfile = .studio44410
        prefs.hostColorSpace = .sRGB
        prefs.hostAudioStreamingEnabled = true
        prefs.hostAutoStartOnLaunch = true
        prefs.hostBitrateMbps = 220
        prefs.clientHostIP = "10.99.40.1"
        prefs.clientShowMiniHUD = true
        prefs.clientAudioPlaybackEnabled = true
        prefs.clientAutoConnectOnLaunch = true

        let reloaded = TDUserPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.hostQualityProfile, .studio44410)
        XCTAssertEqual(reloaded.hostColorSpace, .sRGB)
        XCTAssertTrue(reloaded.hostAudioStreamingEnabled)
        XCTAssertTrue(reloaded.hostAutoStartOnLaunch)
        XCTAssertEqual(reloaded.hostBitrateMbps, 220)
        XCTAssertEqual(reloaded.clientHostIP, "10.99.40.1")
        XCTAssertTrue(reloaded.clientShowMiniHUD)
        XCTAssertTrue(reloaded.clientAudioPlaybackEnabled)
        XCTAssertTrue(reloaded.clientAutoConnectOnLaunch)
    }

    func testHardwareHEVC444EncodeDecodeToIOSurface() throws {
        // Skip hardware-only VideoToolbox/Metal tests on virtualized CI runners without physical media engines.
        let isCI = ProcessInfo.processInfo.environment["CI"] == "true"
        for profile in [TDQualityProfile.crisp444, TDQualityProfile.studio44410] {
            let width: Int32 = 640
            let height: Int32 = 360
            let collectedBox = OSAllocatedUnfairLock(initialState: [TDPacket]())

            let config = TDEncoderConfig(
                streamID: 0,
                width: width,
                height: height,
                fps: 60,
                bitrateMbps: 150,
                qualityProfile: profile
            )

            let encoder: TDVideoEncoder
            do {
                encoder = try TDVideoEncoder(config: config) { pkts in
                    collectedBox.withLock { $0.append(contentsOf: pkts) }
                }
            } catch {
                if isCI {
                    throw XCTSkip("Hardware VideoToolbox encoder unavailable in CI VM: \(error.localizedDescription)")
                }
                throw error
            }

            for frameIdx in 0..<3 {
                var pb: CVPixelBuffer?
                let st = CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    Int(width),
                    Int(height),
                    kCVPixelFormatType_32BGRA,
                    nil,
                    &pb
                )
                XCTAssertEqual(st, kCVReturnSuccess)
                let buf = try XCTUnwrap(pb)
                CVPixelBufferLockBaseAddress(buf, [])
                if let base = CVPixelBufferGetBaseAddress(buf) {
                    let bpr = CVPixelBufferGetBytesPerRow(buf)
                    memset(base, Int32(30 + frameIdx * 50), bpr * Int(height))
                }
                CVPixelBufferUnlockBaseAddress(buf, [])
                try encoder.encode(pixelBuffer: buf, presentationTimeStamp: CMTime(value: CMTimeValue(frameIdx), timescale: 60))
            }
            encoder.flush()
            encoder.invalidate()

            let packets = collectedBox.withLock { $0 }
            let fmtPkts = packets.filter { $0.header.type == .videoFormat }
            let vidPkts = packets.filter { $0.header.type == .videoFrame }
            XCTAssertGreaterThanOrEqual(fmtPkts.count, 1, "Profile \(profile.rawValue) must emit format packet")
            XCTAssertEqual(vidPkts.count, 3, "Profile \(profile.rawValue) must emit 3 video frames")

            let decoder = TDHardwareVideoDecoder()
            defer { decoder.invalidate() }
            let fmtPayload = try TDVideoFormatPayload.deserialize(from: fmtPkts[0].payload)
            try decoder.updateFormat(from: fmtPayload)

            let t0 = DispatchTime.now().uptimeNanoseconds
            var decodedCount = 0
            for vp in vidPkts {
                if let outPB = try decoder.decode(packet: vp) {
                    XCTAssertNotNil(CVPixelBufferGetIOSurface(outPB))
                    decodedCount += 1
                }
            }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            print(String(format: "[BENCH-444] %@ decoded %d BGRA->IOSurface frames in %.2f ms", profile.shortTag, decodedCount, ms))
            XCTAssertEqual(decodedCount, 3)
        }
    }

    func testFrameHeaderRoundTripAndValidation() throws {
        let header = TDFrameHeader(
            type: .videoFrame,
            flags: [.keyframe, .hevc],
            streamID: 2,
            payloadLength: 1_048_576,
            timestampMs: 987_654
        )
        let bytes = header.serialize()
        XCTAssertEqual(bytes.count, TDFrameHeader.byteSize)

        let decoded = try TDFrameHeader.deserialize(from: bytes)
        XCTAssertEqual(decoded, header)

        // Truncated header
        XCTAssertThrowsError(try TDFrameHeader.deserialize(from: Data([0x54, 0x44]))) { error in
            XCTAssertEqual(error as? TDProtocolError, .truncatedHeader)
        }

        // Invalid magic
        var badMagic = bytes
        badMagic[0] = 0x00
        XCTAssertThrowsError(try TDFrameHeader.deserialize(from: badMagic))
    }

    func testControlMessageRoundTripForThreeExternalMonitors() throws {
        let monitors = [
            TDMonitorSpec(
                streamID: 0,
                remoteDisplayID: 101,
                name: "Hub TB-1 4K",
                pixelWidth: 3840,
                pixelHeight: 2160,
                logicalWidth: 1920,
                logicalHeight: 1080,
                scaleFactor: 2.0,
                refreshRate: 60.0
            ),
            TDMonitorSpec(
                streamID: 1,
                remoteDisplayID: 102,
                name: "Hub TB-2 QHD",
                pixelWidth: 2560,
                pixelHeight: 1440,
                logicalWidth: 2560,
                logicalHeight: 1440,
                scaleFactor: 1.0,
                refreshRate: 60.0
            ),
            TDMonitorSpec(
                streamID: 2,
                remoteDisplayID: 103,
                name: "Hub HDMI FHD",
                pixelWidth: 1920,
                pixelHeight: 1080,
                logicalWidth: 1920,
                logicalHeight: 1080,
                scaleFactor: 1.0,
                refreshRate: 60.0
            )
        ]

        XCTAssertTrue(monitors[0].isHiDPI)
        XCTAssertFalse(monitors[1].isHiDPI)

        let msg = TDControlMessage.monitorInventory(monitors: monitors)
        let packet = try msg.toPacket()
        XCTAssertEqual(packet.header.type, .control)

        let decoded = try TDControlMessage.from(packet: packet)
        XCTAssertEqual(decoded, msg)
    }

    func testVideoFormatPayloadRoundTrip() throws {
        let vps = Data([0x40, 0x01, 0x0C, 0x01])
        let sps = Data([0x42, 0x01, 0x01, 0x02, 0x03])
        let pps = Data([0x44, 0x01, 0xC1, 0x72])
        let original = TDVideoFormatPayload(
            codec: .hevc,
            width: 3840,
            height: 2160,
            nalUnitHeaderLength: 4,
            parameterSets: [vps, sps, pps]
        )

        let serialized = original.serialize()
        let decoded = try TDVideoFormatPayload.deserialize(from: serialized)
        XCTAssertEqual(decoded, original)
    }

    @MainActor
    func testVirtualDisplayRuntimeSupport() {
        XCTAssertTrue(TDVirtualDisplayManager.isSupported, "CGVirtualDisplay runtime classes must exist on macOS")
    }

    func testHardwareHEVCEncodeAndSampleBufferRebuild() throws {
        let width: Int32 = 640
        let height: Int32 = 360
        let collectedBox = OSAllocatedUnfairLock(initialState: [TDPacket]())

        let config = TDEncoderConfig(
            streamID: 1,
            width: width,
            height: height,
            fps: 60,
            bitrateMbps: 20,
            codec: .hevc
        )

        let encoder: TDVideoEncoder
        do {
            encoder = try TDVideoEncoder(config: config) { packets in
                collectedBox.withLock { $0.append(contentsOf: packets) }
            }
        } catch {
            if ProcessInfo.processInfo.environment["CI"] == "true" {
                throw XCTSkip("Hardware VideoToolbox encoder unavailable in CI VM: \(error.localizedDescription)")
            }
            throw error
        }

        // Feed 3 synthetic NV12 frames into Apple Silicon hardware VideoToolbox encoder.
        for frameIdx in 0..<3 {
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                Int(width),
                Int(height),
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                nil,
                &pixelBuffer
            )
            XCTAssertEqual(status, kCVReturnSuccess)
            let pb = try XCTUnwrap(pixelBuffer)

            CVPixelBufferLockBaseAddress(pb, [])
            if let yPlane = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
                let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
                memset(yPlane, Int32(40 + frameIdx * 40), bytesPerRow * Int(height))
            }
            if let uvPlane = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
                let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
                memset(uvPlane, 128, bytesPerRow * Int(height / 2))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])

            try encoder.encode(
                pixelBuffer: pb,
                presentationTimeStamp: CMTime(value: CMTimeValue(frameIdx), timescale: 60)
            )
        }
        encoder.flush()
        encoder.invalidate()

        let packets = collectedBox.withLock { $0 }

        let formatPackets = packets.filter { $0.header.type == .videoFormat }
        let framePackets = packets.filter { $0.header.type == .videoFrame }
        XCTAssertGreaterThanOrEqual(formatPackets.count, 1, "Expected at least one HEVC format description packet")
        XCTAssertEqual(framePackets.count, 3, "Expected 3 encoded HEVC frames")
        XCTAssertTrue(framePackets.first?.header.flags.contains(.keyframe) == true)
        XCTAssertTrue(framePackets.first?.header.flags.contains(.hevc) == true)

        // Rebuild CMSampleBuffers on the receiver side and validate format dimensions & flags.
        let rebuilder = TDVideoSampleRebuilder()
        let formatPayload = try TDVideoFormatPayload.deserialize(from: formatPackets[0].payload)
        XCTAssertEqual(formatPayload.codec, .hevc)
        XCTAssertEqual(formatPayload.width, UInt32(width))
        XCTAssertEqual(formatPayload.height, UInt32(height))
        XCTAssertGreaterThanOrEqual(formatPayload.parameterSets.count, 3)

        try rebuilder.updateFormat(from: formatPayload)

        var rebuiltCount = 0
        for fp in framePackets {
            if let sb = try rebuilder.buildSampleBuffer(from: fp) {
                XCTAssertTrue(CMSampleBufferIsValid(sb))
                rebuiltCount += 1
            }
        }
        XCTAssertEqual(rebuiltCount, 3, "All 3 encoded frames must rebuild into valid CMSampleBuffers")

        // Also validate full hardware decode to IOSurface-backed CVPixelBuffer (v0.1.1 zero-stutter path).
        let decoder = TDHardwareVideoDecoder()
        defer { decoder.invalidate() }
        try decoder.updateFormat(from: formatPayload)

        let decodeStart = DispatchTime.now().uptimeNanoseconds
        var decodedSurfaces = 0
        for fp in framePackets {
            if let decodedPB = try decoder.decode(packet: fp) {
                XCTAssertEqual(CVPixelBufferGetWidth(decodedPB), Int(width))
                XCTAssertEqual(CVPixelBufferGetHeight(decodedPB), Int(height))
                XCTAssertNotNil(CVPixelBufferGetIOSurface(decodedPB), "Decoded CVPixelBuffer must be IOSurface-backed for zero-copy CALayer display")
                decodedSurfaces += 1
            }
        }
        let decodeMs = Double(DispatchTime.now().uptimeNanoseconds - decodeStart) / 1_000_000.0
        print(String(format: "[BENCH] Hardware decoded %d HEVC frames to IOSurface in %.2f ms (%.2f ms/frame)", decodedSurfaces, decodeMs, decodeMs / Double(max(1, decodedSurfaces))))
        XCTAssertEqual(decodedSurfaces, 3)
    }

    func testTCPLoopbackMultiStreamTransport() throws {
        let serverReadyExp = expectation(description: "Server ready")
        let allReceivedExp = expectation(description: "All 3 stream packets + control received")

        let server = try TDServer(port: 0, advertiseBonjour: false)
        struct ServerTestState: Sendable {
            var packets: [TDPacket] = []
            var peer: TDConnection? = nil
        }
        let serverState = OSAllocatedUnfairLock(initialState: ServerTestState())

        server.onStateChange = { state in
            if state.hasPrefix("Listening") {
                serverReadyExp.fulfill()
            }
        }

        server.onNewConnection = { peer in
            serverState.withLock { $0.peer = peer }
            peer.onPacket = { packet in
                let count = serverState.withLock { st -> Int in
                    st.packets.append(packet)
                    return st.packets.count
                }
                if count == 4 {
                    allReceivedExp.fulfill()
                }
            }
            peer.start()
        }

        server.start()
        wait(for: [serverReadyExp], timeout: 5.0)
        XCTAssertGreaterThan(server.listeningPort, 0)

        let client = TDConnection(host: "127.0.0.1", port: server.listeningPort)
        let clientReadyExp = expectation(description: "Client connected")
        client.onStateChange = { state in
            if case .ready = state {
                clientReadyExp.fulfill()
            }
        }
        client.start()
        wait(for: [clientReadyExp], timeout: 5.0)

        let controlPkt = try TDControlMessage.hello(
            role: "client",
            hostName: "display-hub-mac",
            version: ThunderDisplayVersion.current,
            protocolVersion: 1
        ).toPacket()
        client.send(controlPkt)

        // Simulate 3 concurrent display streams (streamID 0, 1, 2)
        for sid in UInt16(0)..<UInt16(3) {
            let fakeFrame = Data(repeating: UInt8(0xA0 + sid), count: 4096)
            client.send(TDPacket(type: .videoFrame, flags: [.keyframe, .hevc], streamID: sid, payload: fakeFrame))
        }

        wait(for: [allReceivedExp], timeout: 5.0)

        let (finalPackets, peerToCancel) = serverState.withLock { ($0.packets, $0.peer) }

        XCTAssertEqual(finalPackets.count, 4)
        let videoStreamIDs = Set(finalPackets.filter { $0.header.type == .videoFrame }.map { $0.header.streamID })
        XCTAssertEqual(videoStreamIDs, Set([0, 1, 2]))

        client.cancel()
        peerToCancel?.cancel()
        server.stop()
    }

    @MainActor
    func testLiveFiveDisplaysAndRealCapturePipeline() async throws {
        guard ProcessInfo.processInfo.environment["TD_RUN_LIVE_DISPLAY_TEST"] == "1" else {
            throw XCTSkip("Set TD_RUN_LIVE_DISPLAY_TEST=1 to run live virtual display & ScreenCaptureKit test.")
        }

        func onlineDisplayIDs() -> [CGDirectDisplayID] {
            var count: UInt32 = 0
            CGGetOnlineDisplayList(0, nil, &count)
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            var actual: UInt32 = 0
            CGGetOnlineDisplayList(count, &ids, &actual)
            return Array(ids.prefix(Int(actual)))
        }

        let initialDisplays = onlineDisplayIDs()
        print("[LIVE] Initial online displays (\(initialDisplays.count)): \(initialDisplays)")

        let manager = TDVirtualDisplayManager()
        defer { manager.removeAll() }

        let virtualSpecs = [
            TDMonitorSpec(
                streamID: 0, remoteDisplayID: 1, name: "Hub-TB1",
                pixelWidth: 3840, pixelHeight: 2160, logicalWidth: 1920, logicalHeight: 1080,
                scaleFactor: 2.0, refreshRate: 60.0
            ),
            TDMonitorSpec(
                streamID: 1, remoteDisplayID: 2, name: "Hub-TB2",
                pixelWidth: 2560, pixelHeight: 1440, logicalWidth: 2560, logicalHeight: 1440,
                scaleFactor: 1.0, refreshRate: 60.0
            ),
            TDMonitorSpec(
                streamID: 2, remoteDisplayID: 3, name: "Hub-HDMI",
                pixelWidth: 1920, pixelHeight: 1080, logicalWidth: 1920, logicalHeight: 1080,
                scaleFactor: 1.0, refreshRate: 60.0
            )
        ]

        var createdIDs: [CGDirectDisplayID] = []
        for spec in virtualSpecs {
            let inst = try manager.createOrReplaceDisplay(for: spec)
            XCTAssertNotEqual(inst.displayID, kCGNullDirectDisplay)
            createdIDs.append(inst.displayID)
            print("[LIVE] Created virtual display #\(spec.streamID + 1) (\(spec.summaryLabel)) -> CGDisplayID=\(inst.displayID)")
        }

        try await Task.sleep(nanoseconds: 600_000_000)
        let expandedDisplays = onlineDisplayIDs()
        print("[LIVE] Expanded online displays (\(expandedDisplays.count) total): \(expandedDisplays)")
        XCTAssertEqual(expandedDisplays.count, initialDisplays.count + 3, "Expected +3 virtual displays online")
        for cid in createdIDs {
            XCTAssertTrue(expandedDisplays.contains(cid))
        }

        // Capture virtual display #3 (1920x1080) with ScreenCaptureKit -> VideoToolbox HEVC -> Rebuilder
        let capturedPackets = OSAllocatedUnfairLock(initialState: [TDPacket]())
        let encConfig = TDEncoderConfig(
            streamID: 2,
            width: 1920,
            height: 1080,
            fps: 60,
            bitrateMbps: 80,
            codec: .hevc
        )
        let pipeline = TDScreenCapturePipeline(
            streamID: 2,
            displayID: createdIDs[2],
            encoderConfig: encConfig,
            onPackets: { pkts in
                capturedPackets.withLock { $0.append(contentsOf: pkts) }
            },
            onError: { err in
                print("[LIVE] Capture error: \(err)")
            }
        )

        try await pipeline.start()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        await pipeline.stop()

        let allPkts = capturedPackets.withLock { $0 }
        let fmtPkts = allPkts.filter { $0.header.type == .videoFormat }
        let vidPkts = allPkts.filter { $0.header.type == .videoFrame }
        let stats = pipeline.snapshotStats()
        print("[LIVE] Captured frames=\(stats.frames), encodedBytes=\(stats.bytes), formatPkts=\(fmtPkts.count), videoPkts=\(vidPkts.count)")

        XCTAssertGreaterThanOrEqual(fmtPkts.count, 1, "Must emit HEVC format packet from live virtual display")
        XCTAssertGreaterThanOrEqual(vidPkts.count, 1, "Must emit encoded HEVC frame(s) from live virtual display")

        let rebuilder = TDVideoSampleRebuilder()
        let fmtPayload = try TDVideoFormatPayload.deserialize(from: fmtPkts[0].payload)
        try rebuilder.updateFormat(from: fmtPayload)
        var rebuilt = 0
        for vp in vidPkts {
            if let sb = try rebuilder.buildSampleBuffer(from: vp), CMSampleBufferIsValid(sb) {
                rebuilt += 1
            }
        }
        print("[LIVE] Rebuilt valid CMSampleBuffers: \(rebuilt)")
        XCTAssertGreaterThanOrEqual(rebuilt, 1)

        manager.removeAll()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let finalDisplays = onlineDisplayIDs()
        print("[LIVE] After cleanup online displays (\(finalDisplays.count)): \(finalDisplays)")
        for cid in createdIDs {
            XCTAssertFalse(finalDisplays.contains(cid), "Virtual display \(cid) must be torn down after removeAll()")
        }
    }

    func testRemoteCursorCoordinatorMultiMonitorAndStaleHideSafety() {
        // Verify deterministic Retina 2x vector cursor sprite generation (works even on headless/mouse-less Macs)
        let arrowImage = TDRemoteCursorSprite.makeArrowCursorImage(scale: 2.0)
        XCTAssertNotNil(arrowImage, "Retina vector arrow cursor CGImage must always render")
        XCTAssertEqual(arrowImage?.width, 56)
        XCTAssertEqual(arrowImage?.height, 56)
        XCTAssertEqual(TDRemoteCursorSprite.layerAnchorPoint.x, 4.0 / 28.0, accuracy: 0.0001)
        XCTAssertEqual(TDRemoteCursorSprite.layerAnchorPoint.y, 24.0 / 28.0, accuracy: 0.0001)

        let warpedPoints = OSAllocatedUnfairLock(initialState: [CGPoint]())
        let updateTriggerCount = OSAllocatedUnfairLock(initialState: 0)

        let boundsMap: [CGDirectDisplayID: CGRect] = [
            101: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            102: CGRect(x: -1600, y: 0, width: 1600, height: 1066)
        ]

        let coordinator = TDRemoteCursorCoordinator(
            warpCursor: { pt in
                warpedPoints.withLock { $0.append(pt) }
            },
            boundsForDisplay: { dispID in
                boundsMap[dispID] ?? .zero
            },
            onCursorUpdate: {
                updateTriggerCount.withLock { $0 += 1 }
            }
        )
        coordinator.updateDisplayMap([0: 101, 1: 102])

        // 0. Startup park places local OS cursor at primary Display Hub corner once
        coordinator.parkLocalCursorAtCorner()
        let pPark = warpedPoints.withLock { $0.last! }
        XCTAssertEqual(pPark.x, 1919.0, accuracy: 0.01)
        XCTAssertEqual(pPark.y, 1079.0, accuracy: 0.01)

        // 1. Burst updates coalesce into 1 MainActor trigger (Latest-Cursor-Wins)
        coordinator.apply(streamID: 0, state: TDCursorStatePayload(visible: true, normalizedX: 0.2, normalizedY: 0.3))
        coordinator.apply(streamID: 0, state: TDCursorStatePayload(visible: true, normalizedX: 0.5, normalizedY: 0.5))
        XCTAssertEqual(updateTriggerCount.withLock { $0 }, 1)
        let snap1 = coordinator.takeLatestSnapshot()
        XCTAssertTrue(snap1.isVisible)
        XCTAssertEqual(snap1.activeStreamID, 0)
        XCTAssertEqual(snap1.normalizedX, 0.5, accuracy: 0.001)
        XCTAssertEqual(snap1.normalizedY, 0.5, accuracy: 0.001)

        // 2. Move directly to monitor #2 (stream 1)
        coordinator.apply(streamID: 1, state: TDCursorStatePayload(visible: true, normalizedX: 0.25, normalizedY: 0.75))
        XCTAssertEqual(updateTriggerCount.withLock { $0 }, 2)
        let snap2 = coordinator.takeLatestSnapshot()
        XCTAssertTrue(snap2.isVisible)
        XCTAssertEqual(snap2.activeStreamID, 1)
        XCTAssertEqual(snap2.normalizedX, 0.25, accuracy: 0.001)
        XCTAssertEqual(snap2.normalizedY, 0.75, accuracy: 0.001)

        // 3. Stale hide packet for old monitor #1 must be ignored completely!
        coordinator.apply(streamID: 0, state: TDCursorStatePayload(visible: false, normalizedX: 1.0, normalizedY: 1.0))
        XCTAssertTrue(coordinator.isVisible)
        XCTAssertEqual(coordinator.activeStreamID, 1)
        XCTAssertEqual(updateTriggerCount.withLock { $0 }, 2)

        // 4. Out-of-bounds clamping stays strictly inside [0, 1]
        coordinator.apply(streamID: 1, state: TDCursorStatePayload(visible: true, normalizedX: 1.5, normalizedY: -0.3))
        let snapClamped = coordinator.takeLatestSnapshot()
        XCTAssertEqual(snapClamped.normalizedX, 1.0, accuracy: 0.0001)
        XCTAssertEqual(snapClamped.normalizedY, 0.0, accuracy: 0.0001)

        // 5. Leave monitor #2 back to Host Mac -> hides GPU cursor overlay
        coordinator.apply(streamID: 1, state: TDCursorStatePayload(visible: false, normalizedX: 1.0, normalizedY: 1.0))
        let snapHidden = coordinator.takeLatestSnapshot()
        XCTAssertFalse(snapHidden.isVisible)
        XCTAssertNil(snapHidden.activeStreamID)
    }

    func testHostRecoveryPolicyLockUnlockAndStreamStop() {
        var policy = TDHostRecoveryPolicy()
        XCTAssertFalse(policy.isScreenLocked)
        XCTAssertFalse(policy.pendingRecovery)

        // 1. Screen locks -> stream stops & display wakes while STILL locked must defer recovery
        policy.handleScreenLocked()
        XCTAssertTrue(policy.isScreenLocked)
        XCTAssertTrue(policy.pendingRecovery)
        XCTAssertFalse(policy.handleStreamStoppedBySystem(), "Must not restart SCStream while locked")
        XCTAssertFalse(policy.handleSystemOrDisplayWake(), "Display wake at login window must wait for unlock")
        XCTAssertTrue(policy.pendingRecovery)

        // 2. User logs back in -> unlock immediately triggers recovery
        XCTAssertTrue(policy.handleScreenUnlocked())
        XCTAssertFalse(policy.isScreenLocked)
        XCTAssertFalse(policy.pendingRecovery)

        // 3. Unexpected SCStream termination while unlocked triggers immediate recovery
        XCTAssertTrue(policy.handleStreamStoppedBySystem())

        // 4. Display wake without lock screen triggers immediate recovery
        XCTAssertTrue(policy.handleSystemOrDisplayWake())

        // 5. Session became active clears lock state and triggers recovery
        policy.handleScreenLocked()
        XCTAssertTrue(policy.handleSessionBecameActive())
        XCTAssertFalse(policy.isScreenLocked)
    }

    func testSelfAddressLoopbackGuard() {
        let fakeLocalIPs = ["10.99.40.1", "192.168.0.10"]
        let fakeHostNames = ["Host-Mac.local", "Host-Mac"]

        XCTAssertTrue(TDNetworkInterfaceScanner.isSelfAddress("127.0.0.1", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
        XCTAssertTrue(TDNetworkInterfaceScanner.isSelfAddress("localhost", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
        XCTAssertTrue(TDNetworkInterfaceScanner.isSelfAddress("::1", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
        XCTAssertTrue(TDNetworkInterfaceScanner.isSelfAddress("10.99.40.1", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
        XCTAssertTrue(TDNetworkInterfaceScanner.isSelfAddress(" 10.99.40.1 ", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
        XCTAssertTrue(TDNetworkInterfaceScanner.isSelfAddress("host-mac.local", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))

        XCTAssertFalse(TDNetworkInterfaceScanner.isSelfAddress("10.99.40.2", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
        XCTAssertFalse(TDNetworkInterfaceScanner.isSelfAddress("192.168.0.25", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
        XCTAssertFalse(TDNetworkInterfaceScanner.isSelfAddress("Display-Hub.local", localIPs: fakeLocalIPs, localHostNames: fakeHostNames))
    }

    func testCursorImagePayloadRoundTripAndDynamicCoordinatorAppearance() throws {
        // Generate a real 2x PNG from our vector cursor sprite to test full wire round-trip + PNG decode
        guard let cg = TDRemoteCursorSprite.makeArrowCursorImage(scale: 2.0) else {
            XCTFail("Failed to synthesize test cursor CGImage")
            return
        }
        let pngBuf = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(pngBuf, "public.png" as CFString, 1, nil) else {
            XCTFail("Failed to create PNG destination")
            return
        }
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let payload = TDCursorImagePayload(
            seed: 42_007,
            pointWidth: 32.0,
            pointHeight: 32.0,
            hotSpotX: 16.0,
            hotSpotY: 16.0,
            pngData: pngBuf as Data
        )
        let wire = payload.serialize()
        let decoded = try TDCursorImagePayload.deserialize(from: wire)
        XCTAssertEqual(decoded.seed, 42_007)
        XCTAssertEqual(decoded.pointWidth, 32.0, accuracy: 0.02)
        XCTAssertEqual(decoded.pointHeight, 32.0, accuracy: 0.02)
        XCTAssertEqual(decoded.hotSpotX, 16.0, accuracy: 0.02)
        XCTAssertEqual(decoded.hotSpotY, 16.0, accuracy: 0.02)
        XCTAssertEqual(decoded.pngData, pngBuf as Data)

        let updateCount = OSAllocatedUnfairLock(initialState: 0)
        let coordinator = TDRemoteCursorCoordinator(onCursorUpdate: {
            updateCount.withLock { $0 += 1 }
        })
        coordinator.updateDisplayMap([0: 101])
        coordinator.apply(streamID: 0, state: TDCursorStatePayload(visible: true, normalizedX: 0.5, normalizedY: 0.5))
        _ = coordinator.takeLatestSnapshot()

        // Applying a new cursor image while visible must immediately trigger a GPU layer swap
        coordinator.applyCursorImage(decoded)
        XCTAssertEqual(updateCount.withLock { $0 }, 2)
        let snap = coordinator.takeLatestSnapshot()
        XCTAssertEqual(snap.appearance?.seed, 42_007)
        XCTAssertEqual(snap.appearance?.cgImage.width, 56)
        XCTAssertEqual(snap.appearance?.cgImage.height, 56)
        // Crosshair hotspot (16, 16) in 32x32 -> exact (0.5, 0.5) CALayer anchorPoint!
        XCTAssertEqual(snap.appearance?.layerAnchorPoint.x ?? -1, 0.5, accuracy: 0.001)
        XCTAssertEqual(snap.appearance?.layerAnchorPoint.y ?? -1, 0.5, accuracy: 0.001)

        // Verify visible-pixel guard rejects completely transparent cursor images (e.g. transient wake frames)
        XCTAssertTrue(TDSystemCursorCapture.hasVisiblePixels(in: cg))
        let cs = CGColorSpaceCreateDeviceRGB()
        if let emptyCtx = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let emptyCG = emptyCtx.makeImage() {
            XCTAssertFalse(TDSystemCursorCapture.hasVisiblePixels(in: emptyCG), "Transparent cursor image must be rejected")
        }

        // Verify tracker display map updates cleanly
        let tracker = TDLiveCursorTracker()
        XCTAssertFalse(tracker.isActive)
        tracker.start(virtualDisplays: [0: 214, 1: 215]) { _ in }
        XCTAssertTrue(tracker.isActive)
        XCTAssertEqual(tracker.trackedDisplays, [0: 214, 1: 215])
        tracker.updateVirtualDisplays([0: 220, 1: 221, 2: 222])
        XCTAssertEqual(tracker.trackedDisplays, [0: 220, 1: 221, 2: 222])
        tracker.stop()
        XCTAssertFalse(tracker.isActive)
    }
}
