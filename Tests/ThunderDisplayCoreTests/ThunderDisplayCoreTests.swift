import XCTest
import CoreMedia
import CoreVideo
import Foundation
import os
@testable import ThunderDisplayCore

final class ThunderDisplayCoreTests: XCTestCase {

    func testVersionMetadata() {
        XCTAssertEqual(ThunderDisplayVersion.current, "0.3.1")
        XCTAssertEqual(ThunderDisplayVersion.protocolVersion, 1)
        XCTAssertEqual(ThunderDisplayVersion.bonjourServiceType, "_thunderdisplay._tcp")
        // Verify odd encoder dimensions are normalized to even for NV12/HEVC compatibility.
        let cfg = TDEncoderConfig(streamID: 0, width: 1601, height: 1067, qualityProfile: .crisp444, colorSpace: .displayP3)
        XCTAssertEqual(cfg.width, 1600)
        XCTAssertEqual(cfg.height, 1066)
        XCTAssertEqual(cfg.capturePixelFormat, kCVPixelFormatType_32BGRA)
        XCTAssertEqual(cfg.colorSpace, .displayP3)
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

            let encoder = try TDVideoEncoder(config: config) { pkts in
                collectedBox.withLock { $0.append(contentsOf: pkts) }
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

        let encoder = try TDVideoEncoder(config: config) { packets in
            collectedBox.withLock { $0.append(contentsOf: packets) }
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
}
