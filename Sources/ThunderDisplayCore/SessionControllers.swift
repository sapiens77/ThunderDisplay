import Foundation
import AppKit
import CoreGraphics
import Network
import Observation
import os

public struct TDStreamLiveStats: Sendable, Equatable, Identifiable {
    public var id: UInt16 { streamID }
    public let streamID: UInt16
    public let name: String
    public let virtualDisplayID: CGDirectDisplayID
    public let resolutionText: String
    public var profileTag: String
    public var dedicatedChannelBound: Bool
    public var fps: Double
    public var mbps: Double
    public var totalFrames: UInt64
}

/// Deterministic state machine governing Host capture stream recovery across macOS
/// screen lock, display sleep, system wake, session activation, and SCStream termination.
public struct TDHostRecoveryPolicy: Sendable, Equatable {
    public private(set) var isScreenLocked: Bool = false
    public private(set) var pendingRecovery: Bool = false

    public init() {}

    public mutating func handleScreenLocked() {
        isScreenLocked = true
        pendingRecovery = true
    }

    public mutating func handleScreenUnlocked() -> Bool {
        isScreenLocked = false
        pendingRecovery = false
        return true
    }

    public mutating func handleSystemOrDisplayWake() -> Bool {
        if isScreenLocked {
            pendingRecovery = true
            return false
        }
        pendingRecovery = false
        return true
    }

    public mutating func handleSessionBecameActive() -> Bool {
        isScreenLocked = false
        pendingRecovery = false
        return true
    }

    public mutating func handleStreamStoppedBySystem() -> Bool {
        if isScreenLocked {
            pendingRecovery = true
            return false
        }
        return true
    }
}

/// Host Mac session controller: accepts control + per-display dedicated TCP video channels,
/// creates matching virtual displays via CGVirtualDisplay, captures via ScreenCaptureKit,
/// and encodes via VideoToolbox (including HEVC 4:4:4 & 10-bit 4:4:4).
@MainActor
@Observable
public final class TDHostController {
    public var isListening: Bool = false
    public var port: UInt16 {
        didSet { prefs.hostPort = port }
    }
    public var bitrateMbps: Int {
        didSet { prefs.hostBitrateMbps = bitrateMbps }
    }
    public var targetFPS: Int {
        didSet { prefs.hostTargetFPS = targetFPS }
    }
    public var qualityProfile: TDQualityProfile {
        didSet { prefs.hostQualityProfile = qualityProfile }
    }
    public var colorSpace: TDColorSpace {
        didSet { prefs.hostColorSpace = colorSpace }
    }
    public var audioStreamingEnabled: Bool {
        didSet { prefs.hostAudioStreamingEnabled = audioStreamingEnabled }
    }
    public var autoStartOnLaunch: Bool {
        didSet { prefs.hostAutoStartOnLaunch = autoStartOnLaunch }
    }
    public var hardwareCursorRelayEnabled: Bool {
        didSet { prefs.hostHardwareCursorRelay = hardwareCursorRelayEnabled }
    }
    public var launchAtLogin: Bool = false

    public var statusMessage: String = "대기 중"
    public var connectedClientName: String? = nil
    public var clientMonitors: [TDMonitorSpec] = []
    public var activeStreams: [UInt16: TDStreamLiveStats] = [:]
    public var localInterfaces: [TDNetworkInterfaceInfo] = []
    public var screenRecordingGranted: Bool = false
    public var isLocalSelfTestActive: Bool = false
    public var logs: [String] = []

    private static let logger = Logger(subsystem: "io.github.sapiens77.thunderdisplay", category: "host")
    private let prefs: TDUserPreferences
    private var server: TDServer?
    private var activeControlConnection: TDConnection?
    private var pendingConnections: [UUID: TDConnection] = [:]
    private let videoChannelLock = OSAllocatedUnfairLock(initialState: [UInt16: TDConnection]())
    private let virtualDisplayManager = TDVirtualDisplayManager()
    private var capturePipelines: [UInt16: TDScreenCapturePipeline] = [:]
    private let cursorTracker = TDLiveCursorTracker()
    private var hostMouseMonitor: Any?
    private var selfTestWindow: TDDisplayRenderWindow?
    private var statsTimer: Timer?
    private var prevSnapshots: [UInt16: (frames: UInt64, bytes: UInt64, time: Date)] = [:]
    private var recoveryPolicy = TDHostRecoveryPolicy()
    private var recoveryTask: Task<Void, Never>?
    private var activeProvisionTask: Task<Void, Never>?
    private var provisionGeneration: UInt64 = 0
    private var hostWorkspaceObservers: [NSObjectProtocol] = []
    private var hostDistributedObservers: [NSObjectProtocol] = []

    public init(preferences: TDUserPreferences = .shared) {
        self.prefs = preferences
        self.port = preferences.hostPort
        self.bitrateMbps = preferences.hostBitrateMbps
        self.targetFPS = preferences.hostTargetFPS
        self.qualityProfile = preferences.hostQualityProfile
        self.colorSpace = preferences.hostColorSpace
        self.audioStreamingEnabled = preferences.hostAudioStreamingEnabled
        self.autoStartOnLaunch = preferences.hostAutoStartOnLaunch
        self.hardwareCursorRelayEnabled = preferences.hostHardwareCursorRelay
        self.launchAtLogin = TDLoginItemManager.isEnabled
        refreshEnvironment()
        installHostSystemObservers()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try TDLoginItemManager.setEnabled(enabled)
            launchAtLogin = TDLoginItemManager.isEnabled
            appendLog("로그인 시 자동 실행: \(TDLoginItemManager.statusDescription)")
        } catch {
            launchAtLogin = TDLoginItemManager.isEnabled
            appendLog("[Warning] 로그인 항목 변경 실패: \(error.localizedDescription)")
        }
    }

    public func refreshEnvironment() {
        localInterfaces = TDNetworkInterfaceScanner.activeIPv4Interfaces()
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
    }

    public func requestScreenRecordingPermission() {
        let granted = CGRequestScreenCaptureAccess()
        screenRecordingGranted = granted
        if !granted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            appendLog("시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 기록에서 ThunderDisplay를 허용해 주세요.")
        } else {
            appendLog("화면 기록 권한 확인 완료.")
        }
    }

    public func startServer() {
        guard !isListening else { return }
        refreshEnvironment()
        do {
            let srv = try TDServer(port: port, advertiseBonjour: true)
            srv.onStateChange = { [weak self] msg in
                Task { @MainActor in
                    self?.statusMessage = msg
                    self?.appendLog("[Server] \(msg)")
                }
            }
            srv.onNewConnection = { [weak self] conn in
                Task { @MainActor in
                    self?.acceptIncomingConnection(conn)
                }
            }
            srv.start()
            server = srv
            isListening = true
            startStatsTimer()
            appendLog("Host 서버 시작 (포트 \(port), \(qualityProfile.shortTag) \(bitrateMbps)Mbps @\(targetFPS)fps)")
        } catch {
            statusMessage = "서버 시작 실패: \(error.localizedDescription)"
            appendLog("[Error] \(error.localizedDescription)")
        }
    }

    public func stopServer() {
        Task {
            await stopAllStreams()
            closeAllVideoChannels()
            activeControlConnection?.onStateChange = nil
            activeControlConnection?.onPacket = nil
            activeControlConnection?.cancel()
            activeControlConnection = nil
            for (_, p) in pendingConnections { p.cancel() }
            pendingConnections.removeAll()
            server?.stop()
            server = nil
            statsTimer?.invalidate()
            statsTimer = nil
            isListening = false
            connectedClientName = nil
            clientMonitors = []
            statusMessage = "중지됨"
            appendLog("Host 서버 중지.")
        }
    }

    /// Accepts both primary control connections and per-display dedicated video TCP connections.
    private func acceptIncomingConnection(_ conn: TDConnection) {
        let connID = conn.id
        pendingConnections[connID] = conn

        conn.onStateChange = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .failed(let reason):
                    if self.pendingConnections.removeValue(forKey: connID) != nil {
                        self.appendLog("대기 연결 오류: \(reason)")
                    } else if self.activeControlConnection?.id == connID {
                        self.appendLog("Control 연결 오류: \(reason)")
                        await self.handleControlDisconnected(for: connID)
                    } else {
                        self.removeVideoChannel(matching: connID)
                    }
                case .cancelled:
                    if self.pendingConnections.removeValue(forKey: connID) != nil {
                        return
                    } else if self.activeControlConnection?.id == connID {
                        self.appendLog("Control 연결 종료.")
                        await self.handleControlDisconnected(for: connID)
                    } else {
                        self.removeVideoChannel(matching: connID)
                    }
                default:
                    break
                }
            }
        }

        conn.onPacket = { [weak self] packet in
            Task { @MainActor in
                await self?.routeIncomingPacket(packet, from: conn)
            }
        }

        conn.start()
    }

    private func routeIncomingPacket(_ packet: TDPacket, from conn: TDConnection) async {
        let connID = conn.id

        if packet.header.type == .control, let msg = try? TDControlMessage.from(packet: packet) {
            // Check if this socket is binding as a dedicated per-display video channel
            if case .bindVideoStream(let streamID) = msg {
                pendingConnections.removeValue(forKey: connID)
                bindDedicatedVideoChannel(conn, for: streamID)
                return
            }

            // Otherwise, promote pending socket to the active Control connection
            if pendingConnections.removeValue(forKey: connID) != nil {
                if let existing = activeControlConnection, existing.id != connID {
                    appendLog("기존 클라이언트 Control 연결을 교체합니다.")
                    existing.onStateChange = nil
                    existing.onPacket = nil
                    existing.cancel()
                    closeAllVideoChannels()
                }
                activeControlConnection = conn
                statusMessage = "연결됨"
                let hello = TDControlMessage.hello(
                    role: "host",
                    hostName: Host.current().localizedName ?? "Host Mac",
                    version: ThunderDisplayVersion.current,
                    protocolVersion: ThunderDisplayVersion.protocolVersion
                )
                if let pkt = try? hello.toPacket() {
                    conn.send(pkt)
                }
            }

            guard activeControlConnection?.id == connID else { return }
            await handleControlMessage(msg)
            return
        }

        if packet.header.type == .ping {
            let pong = TDPacket(
                type: .pong,
                streamID: packet.header.streamID,
                payload: packet.payload,
                timestampMs: packet.header.timestampMs
            )
            conn.send(pong)
        }
    }

    private func bindDedicatedVideoChannel(_ conn: TDConnection, for streamID: UInt16) {
        let oldConn = videoChannelLock.withLock { map -> TDConnection? in
            let prev = map[streamID]
            map[streamID] = conn
            return prev
        }
        oldConn?.onStateChange = nil
        oldConn?.onPacket = nil
        oldConn?.cancel()

        if var stat = activeStreams[streamID] {
            stat.dedicatedChannelBound = true
            activeStreams[streamID] = stat
        }
        capturePipelines[streamID]?.forceKeyframe()
        appendLog("전용 비디오 채널 바인딩 완료: 스트림 #\(streamID + 1) (독립 TCP)")
    }

    private func removeVideoChannel(matching connID: UUID) {
        let removedIDs = videoChannelLock.withLock { map -> [UInt16] in
            var removed: [UInt16] = []
            for (sid, c) in map where c.id == connID {
                removed.append(sid)
            }
            for sid in removed {
                map.removeValue(forKey: sid)
            }
            return removed
        }
        for sid in removedIDs {
            if var stat = activeStreams[sid] {
                stat.dedicatedChannelBound = false
                activeStreams[sid] = stat
            }
        }
    }

    private func closeAllVideoChannels() {
        let conns = videoChannelLock.withLock { map -> [TDConnection] in
            let vals = Array(map.values)
            map.removeAll()
            return vals
        }
        for c in conns {
            c.onStateChange = nil
            c.onPacket = nil
            c.cancel()
        }
    }

    private func handleControlDisconnected(for connectionID: UUID) async {
        guard activeControlConnection?.id == connectionID else { return }
        await stopAllStreams()
        closeAllVideoChannels()
        activeControlConnection = nil
        connectedClientName = nil
        clientMonitors = []
        if isListening {
            statusMessage = "포트 \(port)에서 Client 연결 대기 중..."
        }
    }

    private func handleControlMessage(_ msg: TDControlMessage) async {
        switch msg {
        case .hello(let role, let hostName, let version, _):
            connectedClientName = "\(hostName) (\(role) v\(version))"
            appendLog("피어 인사 수신: \(hostName) [\(role) v\(version)]")

        case .monitorInventory(let monitors):
            clientMonitors = monitors
            let enabledList = monitors.filter { $0.enabled }
            appendLog("Client 모니터 목록 수신: 총 \(monitors.count)대 중 \(enabledList.count)대 활성화")
            launchSerializedProvision(monitors: enabledList)

        case .requestKeyframe(let streamID):
            capturePipelines[streamID]?.forceKeyframe()

        case .updateConfig(let bitrate, let fps, let hevc, let profile):
            bitrateMbps = bitrate
            targetFPS = fps
            if let profile {
                qualityProfile = profile
            } else {
                qualityProfile = hevc ? .crisp444 : .h264Fast
            }
            appendLog("스트림 설정 업데이트: \(bitrate)Mbps, \(fps)fps, \(qualityProfile.shortTag)")
            let enabledList = clientMonitors.filter { $0.enabled }
            if !enabledList.isEmpty {
                launchSerializedProvision(monitors: enabledList)
            }

        default:
            break
        }
    }

    public func applySettingsAndRestartStreams() {
        let enabledList = clientMonitors.filter { $0.enabled }
        guard !enabledList.isEmpty else { return }
        launchSerializedProvision(monitors: enabledList)
    }

    /// Serializes provisionAndStream calls via a monotonic generation token so overlapping
    /// sleep/wake + monitorInventory bursts can never leave a stale task overwriting live displays or cursorTracker.
    private func launchSerializedProvision(monitors: [TDMonitorSpec]) {
        provisionGeneration &+= 1
        let gen = provisionGeneration
        recoveryTask?.cancel()
        recoveryTask = nil
        activeProvisionTask?.cancel()
        activeProvisionTask = Task { @MainActor [weak self] in
            await self?.provisionAndStream(monitors: monitors, generation: gen)
        }
    }

    private func provisionAndStream(monitors: [TDMonitorSpec], generation: UInt64) async {
        await stopAllStreams(cancelProvision: false)
        guard provisionGeneration == generation, !Task.isCancelled else { return }

        guard TDVirtualDisplayManager.isSupported else {
            appendLog("[Error] 현재 macOS에서 CGVirtualDisplay를 사용할 수 없습니다.")
            return
        }

        if !CGPreflightScreenCaptureAccess() {
            appendLog("[Warning] 화면 기록 권한이 없습니다. 권한 허용 후 다시 시도해 주세요.")
        }

        let controlConn = activeControlConnection
        let channelLock = videoChannelLock
        var createdVirtualMap: [UInt16: CGDirectDisplayID] = [:]
        var provisionedSpecs: [(index: Int, spec: TDMonitorSpec, displayID: CGDirectDisplayID)] = []

        // Phase 1: Batch-create ALL N CGVirtualDisplay instances upfront so macOS WindowServer
        // performs a single display reconfiguration pass instead of N cascading reconfigurations
        // competing with active ScreenCaptureKit streams.
        for (index, spec) in monitors.enumerated() {
            do {
                let vDisp = try virtualDisplayManager.createOrReplaceDisplay(for: spec, colorSpace: colorSpace) { [weak self] terminatedID in
                    Task { @MainActor in
                        self?.appendLog("가상 모니터 #\(terminatedID + 1) 종료됨.")
                    }
                }
                createdVirtualMap[spec.streamID] = vDisp.displayID
                provisionedSpecs.append((index, spec, vDisp.displayID))
                appendLog("가상 모니터 생성: #\(spec.streamID + 1) \(spec.name) [\(spec.summaryLabel), \(colorSpace.shortTag)] (ID=\(vDisp.displayID))")
            } catch {
                appendLog("[Error] 가상 모니터 #\(spec.streamID + 1) 생성 실패: \(error.localizedDescription)")
                let stoppedMsg = TDControlMessage.streamStopped(streamID: spec.streamID, reason: error.localizedDescription)
                if let pkt = try? stoppedMsg.toPacket() {
                    activeControlConnection?.send(pkt)
                }
            }
        }

        // Allow WindowServer to settle all newly created virtual displays together before starting capture.
        if !provisionedSpecs.isEmpty {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard provisionGeneration == generation, !Task.isCancelled else { return }

        // Phase 2: Start ScreenCaptureKit + VideoToolbox pipelines with transient-error retries.
        for item in provisionedSpecs {
            let index = item.index
            let spec = item.spec
            let displayID = item.displayID
            let sid = spec.streamID
            let shouldCaptureAudio = audioStreamingEnabled && index == 0

            let encConfig = TDEncoderConfig(
                streamID: sid,
                width: Int32(spec.pixelWidth),
                height: Int32(spec.pixelHeight),
                fps: targetFPS,
                bitrateMbps: bitrateMbps,
                qualityProfile: qualityProfile,
                colorSpace: colorSpace
            )

            var lastError: Error?
            var startedPipeline: TDScreenCapturePipeline?

            for attempt in 1...3 {
                guard provisionGeneration == generation, !Task.isCancelled else { return }
                let pipeline = TDScreenCapturePipeline(
                    streamID: sid,
                    displayID: displayID,
                    encoderConfig: encConfig,
                    captureAudio: shouldCaptureAudio,
                    showsCursor: !hardwareCursorRelayEnabled,
                    onPackets: { packets in
                        // Route through dedicated per-display TCP socket if bound, else control socket.
                        let targetConn = channelLock.withLock { $0[sid] } ?? controlConn
                        guard let targetConn else { return }
                        for pkt in packets {
                            targetConn.send(pkt)
                        }
                    },
                    onAudioPacket: { audioPkt in
                        controlConn?.send(audioPkt)
                    },
                    onError: { [weak self] errMsg in
                        Task { @MainActor in
                            self?.appendLog("[Capture Error] \(errMsg)")
                        }
                    },
                    onStreamStopped: { [weak self] stoppedSID, reason in
                        Task { @MainActor in
                            self?.handlePipelineStoppedBySystem(streamID: stoppedSID, reason: reason)
                        }
                    }
                )
                do {
                    try await pipeline.start()
                    guard provisionGeneration == generation, !Task.isCancelled else {
                        await pipeline.stop()
                        return
                    }
                    startedPipeline = pipeline
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    await pipeline.stop()
                    guard provisionGeneration == generation, !Task.isCancelled else { return }
                    appendLog("[Retry \(attempt)/3] 모니터 #\(sid + 1) 캡처 시작 대기: \(error.localizedDescription)")
                    if attempt < 3 {
                        try? await Task.sleep(nanoseconds: UInt64(attempt) * 500_000_000)
                    }
                }
            }

            if let pipeline = startedPipeline {
                capturePipelines[sid] = pipeline
                // Ensure a fresh keyframe arrives after dedicated video channel finishes binding.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    self?.capturePipelines[sid]?.forceKeyframe()
                }
                let isDedicated = channelLock.withLock { $0[sid] != nil }
                activeStreams[sid] = TDStreamLiveStats(
                    streamID: sid,
                    name: spec.name,
                    virtualDisplayID: displayID,
                    resolutionText: spec.summaryLabel,
                    profileTag: "\(qualityProfile.shortTag) · \(colorSpace.shortTag)",
                    dedicatedChannelBound: isDedicated,
                    fps: 0,
                    mbps: 0,
                    totalFrames: 0
                )

                let startedMsg = TDControlMessage.streamStarted(
                    streamID: sid,
                    virtualDisplayID: displayID,
                    width: spec.pixelWidth,
                    height: spec.pixelHeight,
                    fps: Double(targetFPS),
                    bitrateMbps: bitrateMbps
                )
                if let pkt = try? startedMsg.toPacket() {
                    activeControlConnection?.send(pkt)
                }
                let audioNote = shouldCaptureAudio ? " + 오디오 48kHz" : ""
                appendLog("스트림 #\(sid + 1) 전송 시작 (\(qualityProfile.shortTag) \(colorSpace.shortTag) \(bitrateMbps)Mbps @\(targetFPS)fps\(audioNote))")
            } else {
                let errDesc = lastError?.localizedDescription ?? "Unknown capture start failure"
                appendLog("[Error] 모니터 #\(sid + 1) 시작 실패: \(errDesc)")
                let stoppedMsg = TDControlMessage.streamStopped(streamID: sid, reason: errDesc)
                if let pkt = try? stoppedMsg.toPacket() {
                    activeControlConnection?.send(pkt)
                }
            }
        }

        guard provisionGeneration == generation, !Task.isCancelled else { return }
        // Start 240Hz + event-driven zero-latency hardware cursor relay if enabled
        if hardwareCursorRelayEnabled && !createdVirtualMap.isEmpty {
            startOrSyncCursorTracker(virtualDisplays: createdVirtualMap, controlConn: controlConn)
            appendLog("⚡ 0.5ms 하드웨어 커서 릴레이 활성화 (\(createdVirtualMap.count)대 모니터)")
        } else {
            cursorTracker.stop()
        }
    }

    private func startOrSyncCursorTracker(
        virtualDisplays: [UInt16: CGDirectDisplayID],
        controlConn: TDConnection?
    ) {
        guard hardwareCursorRelayEnabled, !virtualDisplays.isEmpty, let controlConn else {
            cursorTracker.stop()
            return
        }
        cursorTracker.start(virtualDisplays: virtualDisplays) { pkt in
            controlConn.send(pkt)
        }
        if hostMouseMonitor == nil {
            let tracker = cursorTracker
            hostMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { _ in
                tracker.poke()
            }
        }
    }

    /// 1-second self-healing invariant: ensures the Host cursor tracker stays alive and bound to the
    /// exact current CGVirtualDisplay IDs even across macOS sleep/wake or overlapping reconnects.
    private func syncCursorTrackerWithLiveDisplays() {
        guard hardwareCursorRelayEnabled else {
            if cursorTracker.isActive { cursorTracker.stop() }
            return
        }
        guard let controlConn = activeControlConnection, !activeStreams.isEmpty else { return }
        var liveMap: [UInt16: CGDirectDisplayID] = [:]
        for disp in virtualDisplayManager.activeDisplays {
            liveMap[disp.streamID] = disp.displayID
        }
        guard !liveMap.isEmpty else { return }
        if !cursorTracker.isActive || cursorTracker.trackedDisplays != liveMap {
            startOrSyncCursorTracker(virtualDisplays: liveMap, controlConn: controlConn)
            appendLog("⚡ 커서 트래커 자동 재동기화 (\(liveMap.count)대 활성 가상 모니터)")
        }
    }

    public func toggleLocalSelfTest() {
        if isLocalSelfTestActive {
            Task { await stopLocalSelfTest() }
        } else {
            Task { await startLocalSelfTest() }
        }
    }

    private func startLocalSelfTest() async {
        await stopLocalSelfTest()
        let spec = TDMonitorSpec(
            streamID: 99,
            remoteDisplayID: 0,
            name: "Local SelfTest Virtual",
            pixelWidth: 1920,
            pixelHeight: 1080,
            logicalWidth: 1920,
            logicalHeight: 1080,
            scaleFactor: 1.0,
            refreshRate: 60.0
        )

        do {
            let vDisp = try virtualDisplayManager.createOrReplaceDisplay(for: spec)
            let win = TDDisplayRenderWindow(
                streamID: spec.streamID,
                title: "ThunderDisplay 셀프테스트 (\(qualityProfile.shortTag) 1920×1080)",
                targetScreen: nil,
                fullscreenOverlay: false
            )
            win.setHUDVisible(true)
            win.updateHUDText("⚡ SelfTest · 1920×1080 · \(qualityProfile.shortTag)")
            win.show()
            selfTestWindow = win

            let encConfig = TDEncoderConfig(
                streamID: spec.streamID,
                width: Int32(spec.pixelWidth),
                height: Int32(spec.pixelHeight),
                fps: targetFPS,
                bitrateMbps: min(bitrateMbps, 150),
                qualityProfile: qualityProfile
            )

            let pipeline = TDScreenCapturePipeline(
                streamID: spec.streamID,
                displayID: vDisp.displayID,
                encoderConfig: encConfig,
                onPackets: { [weak win] packets in
                    guard let win else { return }
                    for pkt in packets {
                        switch pkt.header.type {
                        case .videoFormat:
                            win.enqueueVideoFormat(pkt)
                        case .videoFrame:
                            win.enqueueVideoFrame(pkt)
                        case .losslessTileFrame:
                            win.enqueueLosslessTileFrame(pkt)
                        default:
                            break
                        }
                    }
                },
                onError: { [weak self] err in
                    Task { @MainActor in
                        self?.appendLog("[SelfTest Error] \(err)")
                    }
                }
            )
            win.setOnNeedsKeyframe { [weak pipeline] _ in
                pipeline?.forceKeyframe()
            }

            try await pipeline.start()
            capturePipelines[spec.streamID] = pipeline
            isLocalSelfTestActive = true
            startStatsTimer()
            appendLog("로컬 셀프테스트 시작 (\(qualityProfile.shortTag), 1920×1080)")
        } catch {
            appendLog("[SelfTest Error] \(error.localizedDescription)")
            await stopLocalSelfTest()
        }
    }

    private func stopLocalSelfTest() async {
        if let pipe = capturePipelines.removeValue(forKey: 99) {
            await pipe.stop()
        }
        virtualDisplayManager.removeDisplay(streamID: 99)
        selfTestWindow?.close()
        selfTestWindow = nil
        isLocalSelfTestActive = false
        appendLog("로컬 셀프테스트 종료.")
    }

    private func stopAllStreams(cancelProvision: Bool = true) async {
        if cancelProvision {
            provisionGeneration &+= 1
            activeProvisionTask?.cancel()
            activeProvisionTask = nil
        }
        recoveryTask?.cancel()
        recoveryTask = nil
        cursorTracker.stop()
        if let mon = hostMouseMonitor {
            NSEvent.removeMonitor(mon)
            hostMouseMonitor = nil
        }
        let pipes = capturePipelines
        capturePipelines.removeAll()
        for (_, pipe) in pipes {
            await pipe.stop()
        }
        virtualDisplayManager.removeAll()
        activeStreams.removeAll()
        prevSnapshots.removeAll()
        selfTestWindow?.close()
        selfTestWindow = nil
        isLocalSelfTestActive = false
    }

    private func installHostSystemObservers() {
        let dnc = DistributedNotificationCenter.default()
        let lockObs = dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.recoveryPolicy.handleScreenLocked()
                self.recoveryTask?.cancel()
                self.recoveryTask = nil
                self.appendLog("화면 잠금 감지 — 로그인 복귀 시 스트림 자동 재가동 예약")
            }
        }
        let unlockObs = dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.recoveryPolicy.handleScreenUnlocked() {
                    self.scheduleCaptureRecovery(reason: "화면 잠금 해제", delayMs: 450)
                }
            }
        }
        hostDistributedObservers = [lockObs, unlockObs]

        let wsnc = NSWorkspace.shared.notificationCenter
        let screensWakeObs = wsnc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.recoveryPolicy.handleSystemOrDisplayWake() {
                    self.scheduleCaptureRecovery(reason: "디스플레이 깨어남", delayMs: 500)
                }
            }
        }
        let sysWakeObs = wsnc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.recoveryPolicy.handleSystemOrDisplayWake() {
                    self.scheduleCaptureRecovery(reason: "시스템 잠자기 해제", delayMs: 650)
                }
            }
        }
        let sessionActiveObs = wsnc.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.recoveryPolicy.handleSessionBecameActive() {
                    self.scheduleCaptureRecovery(reason: "사용자 세션 복귀", delayMs: 450)
                }
            }
        }
        hostWorkspaceObservers = [screensWakeObs, sysWakeObs, sessionActiveObs]
    }

    private func handlePipelineStoppedBySystem(streamID: UInt16, reason: String) {
        if recoveryPolicy.handleStreamStoppedBySystem() {
            appendLog("스트림 #\(streamID + 1) 시스템 중단 감지 — 자동 복구 예약 (\(reason))")
            scheduleCaptureRecovery(reason: "SCStream 시스템 중단", delayMs: 500)
        } else {
            appendLog("잠금 중 스트림 #\(streamID + 1) 중단 — 잠금 해제 시 자동 복구 대기")
        }
    }

    private func scheduleCaptureRecovery(reason: String, delayMs: UInt64 = 450) {
        let enabledMonitors = clientMonitors.filter { $0.enabled }
        guard activeControlConnection != nil, !enabledMonitors.isEmpty else { return }
        guard !recoveryPolicy.isScreenLocked else { return }

        provisionGeneration &+= 1
        let gen = provisionGeneration
        activeProvisionTask?.cancel()
        activeProvisionTask = nil
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            let retryDelaysNs: [UInt64] = [
                delayMs * 1_000_000,
                1_000_000_000,
                2_000_000_000
            ]
            for (attempt, waitNs) in retryDelaysNs.enumerated() {
                try? await Task.sleep(nanoseconds: waitNs)
                guard let self, !Task.isCancelled, self.provisionGeneration == gen else { return }
                guard !self.recoveryPolicy.isScreenLocked, self.activeControlConnection != nil else { return }

                let ok = await self.recoverCapturePipelinesInPlace(reason: reason, attempt: attempt + 1, generation: gen)
                if ok {
                    return
                }
            }
        }
    }

    private static func isDisplayOnline(_ displayID: CGDirectDisplayID) -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var list = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &list, &count) == .success else { return false }
        return list.prefix(Int(count)).contains(displayID)
    }

    /// Restarts dead ScreenCaptureKit + VideoToolbox pipelines after screen lock/wake
    /// while preserving existing live CGVirtualDisplay instances so user windows never jump!
    private func recoverCapturePipelinesInPlace(reason: String, attempt: Int, generation: UInt64) async -> Bool {
        let monitors = clientMonitors.filter { $0.enabled }
        guard let controlConn = activeControlConnection, !monitors.isEmpty else { return true }
        guard provisionGeneration == generation, !Task.isCancelled else { return true }

        // Stop only capture pipelines; keep live CGVirtualDisplay instances untouched!
        let oldPipes = capturePipelines
        capturePipelines.removeAll()
        for (_, pipe) in oldPipes {
            await pipe.stop()
        }
        guard provisionGeneration == generation, !Task.isCancelled else { return true }

        let channelLock = videoChannelLock
        var liveVirtualMap: [UInt16: CGDirectDisplayID] = [:]
        var allSucceeded = true

        for (index, spec) in monitors.enumerated() {
            do {
                let displayID: CGDirectDisplayID
                if let existing = virtualDisplayManager.display(for: spec.streamID),
                   Self.isDisplayOnline(existing.displayID) {
                    // Preserve existing virtual display -> ZERO window layout disruption!
                    displayID = existing.displayID
                } else {
                    let recreated = try virtualDisplayManager.createOrReplaceDisplay(for: spec, colorSpace: colorSpace) { [weak self] terminatedID in
                        Task { @MainActor in
                            self?.appendLog("가상 모니터 #\(terminatedID + 1) 종료됨.")
                        }
                    }
                    displayID = recreated.displayID
                }
                liveVirtualMap[spec.streamID] = displayID

                let encConfig = TDEncoderConfig(
                    streamID: spec.streamID,
                    width: Int32(spec.pixelWidth),
                    height: Int32(spec.pixelHeight),
                    fps: targetFPS,
                    bitrateMbps: bitrateMbps,
                    qualityProfile: qualityProfile,
                    colorSpace: colorSpace
                )
                let sid = spec.streamID
                let shouldCaptureAudio = audioStreamingEnabled && index == 0
                let pipeline = TDScreenCapturePipeline(
                    streamID: sid,
                    displayID: displayID,
                    encoderConfig: encConfig,
                    captureAudio: shouldCaptureAudio,
                    showsCursor: !hardwareCursorRelayEnabled,
                    onPackets: { packets in
                        let targetConn = channelLock.withLock { $0[sid] } ?? controlConn
                        for pkt in packets {
                            targetConn.send(pkt)
                        }
                    },
                    onAudioPacket: { audioPkt in
                        controlConn.send(audioPkt)
                    },
                    onError: { [weak self] errMsg in
                        Task { @MainActor in
                            self?.appendLog("[Recovery Capture Error] \(errMsg)")
                        }
                    },
                    onStreamStopped: { [weak self] stoppedSID, stopReason in
                        Task { @MainActor in
                            self?.handlePipelineStoppedBySystem(streamID: stoppedSID, reason: stopReason)
                        }
                    }
                )

                try await pipeline.start()
                guard provisionGeneration == generation, !Task.isCancelled else {
                    await pipeline.stop()
                    return true
                }
                capturePipelines[sid] = pipeline
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    self?.capturePipelines[sid]?.forceKeyframe()
                }
            } catch {
                allSucceeded = false
                appendLog("[Warning] 복구 시도 #\(attempt) 스트림 #\(spec.streamID + 1) 실패: \(error.localizedDescription)")
            }
        }

        guard provisionGeneration == generation, !Task.isCancelled else { return true }
        if hardwareCursorRelayEnabled && !liveVirtualMap.isEmpty {
            startOrSyncCursorTracker(virtualDisplays: liveVirtualMap, controlConn: controlConn)
        }

        if allSucceeded {
            appendLog("✅ 화면 복귀 자동 복구 완료 (\(reason)): \(liveVirtualMap.count)대 스트림 재가동 (창 배치 유지)")
        }
        return allSucceeded
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateLiveStats()
            }
        }
    }

    private func updateLiveStats() {
        let now = Date()
        for (streamID, pipe) in capturePipelines {
            let snap = pipe.snapshotStats()
            if let prev = prevSnapshots[streamID] {
                let dt = max(0.1, now.timeIntervalSince(prev.time))
                let dFrames = snap.frames >= prev.frames ? snap.frames - prev.frames : 0
                let dBytes = snap.bytes >= prev.bytes ? snap.bytes - prev.bytes : 0
                let fps = Double(dFrames) / dt
                let mbps = (Double(dBytes) * 8.0) / (dt * 1_000_000.0)
                if var stat = activeStreams[streamID] {
                    stat.fps = fps
                    stat.mbps = mbps
                    stat.totalFrames = snap.frames
                    activeStreams[streamID] = stat
                }
            }
            prevSnapshots[streamID] = (snap.frames, snap.bytes, now)
        }
        syncCursorTrackerWithLiveDisplays()
    }

    private func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"
        Self.logger.notice("\(line, privacy: .public)")
        logs.append(line)
        if logs.count > 120 {
            logs.removeFirst(logs.count - 120)
        }
    }
}

/// Client (Display Hub Mac) session controller with:
/// - Hot-plug physical monitor detection (automatically syncs new/removed monitors with Host Mac)
/// - Dedicated per-display TCP video channels (zero HOL blocking for 3x 4K monitors)
/// - Automatic reconnect + wake-from-sleep recovery
/// - Persisted settings & toggleable mini HUD (Cmd+Opt+Shift+H)
@MainActor
@Observable
public final class TDClientController {
    private enum ConnectionTarget {
        case hostPort(String, UInt16)
        case endpoint(NWEndpoint, String)

        var label: String {
            switch self {
            case .hostPort(let h, let p): return "\(h):\(p)"
            case .endpoint(_, let name): return name
            }
        }

        func makeConnection() -> TDConnection {
            switch self {
            case .hostPort(let h, let p): return TDConnection(host: h, port: p)
            case .endpoint(let ep, _): return TDConnection(endpoint: ep)
            }
        }
    }

    public var localMonitors: [TDMonitorSpec] = []
    public var discoveredPeers: [TDDiscoveredPeer] = []
    public var manualHostIP: String {
        didSet { prefs.clientHostIP = manualHostIP }
    }
    public var port: UInt16 {
        didSet { prefs.clientPort = port }
    }
    public var fullscreenOverlayMode: Bool {
        didSet { prefs.clientFullscreenOverlay = fullscreenOverlayMode }
    }
    public var autoReconnectEnabled: Bool {
        didSet { prefs.clientAutoReconnect = autoReconnectEnabled }
    }
    public var showMiniHUD: Bool {
        didSet {
            prefs.clientShowMiniHUD = showMiniHUD
            for win in renderWindows.values {
                win.setHUDVisible(showMiniHUD)
            }
        }
    }
    public var audioPlaybackEnabled: Bool {
        didSet {
            prefs.clientAudioPlaybackEnabled = audioPlaybackEnabled
            audioPlayer.setEnabled(audioPlaybackEnabled)
        }
    }
    public var autoConnectOnLaunch: Bool {
        didSet { prefs.clientAutoConnectOnLaunch = autoConnectOnLaunch }
    }
    public var metalEDREnabled: Bool {
        didSet { prefs.clientMetalEDREnabled = metalEDREnabled }
    }
    public var launchAtLogin: Bool = false
    public var overlaysVisible: Bool = true

    public var connectionState: TDConnectionState = .idle
    public var isReconnecting: Bool = false
    public var isSessionActive: Bool {
        if isReconnecting { return true }
        if case .idle = connectionState { return false }
        return true
    }
    public var statusMessage: String = "Host 검색 중..."
    public var connectedHostName: String? = nil
    public var rxMbps: Double = 0
    public var rttMs: Double = 0
    public var receivedFrameCounts: [UInt16: UInt64] = [:]
    public var logs: [String] = []

    private static let logger = Logger(subsystem: "io.github.sapiens77.thunderdisplay", category: "client")
    private let prefs: TDUserPreferences
    private var browser: TDPeerBrowser?
    private var controlConnection: TDConnection?
    private var videoConnections: [UInt16: TDConnection] = [:]
    private var renderWindows: [UInt16: TDDisplayRenderWindow] = [:]
    private let fastVideoDispatchLock = OSAllocatedUnfairLock(initialState: FastVideoState())
    private var cursorCoordinator: TDRemoteCursorCoordinator!
    private let audioPlayer = TDAudioPlayer()
    private let sleepPreventer = TDDisplaySleepPreventer()
    private var statsTimer: Timer?
    private var reconnectTask: Task<Void, Never>?
    private var screenChangeDebounceTask: Task<Void, Never>?
    private var lastTarget: ConnectionTarget?
    private var userInitiatedDisconnect: Bool = false

    private var prevTotalRxBytes: UInt64 = 0
    private var prevFrameCounts: [UInt16: UInt64] = [:]
    private var prevStatsTime: Date = Date()
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var screenObserver: Any?
    private var wakeObserver: Any?

    private struct FastVideoState: @unchecked Sendable {
        var windows: [UInt16: TDDisplayRenderWindow] = [:]
        var frameCounts: [UInt16: UInt64] = [:]
    }

    public init(preferences: TDUserPreferences = .shared) {
        self.prefs = preferences
        self.manualHostIP = preferences.clientHostIP
        self.port = preferences.clientPort
        self.fullscreenOverlayMode = preferences.clientFullscreenOverlay
        self.autoReconnectEnabled = preferences.clientAutoReconnect
        self.showMiniHUD = preferences.clientShowMiniHUD
        self.audioPlaybackEnabled = preferences.clientAudioPlaybackEnabled
        self.autoConnectOnLaunch = preferences.clientAutoConnectOnLaunch
        self.metalEDREnabled = preferences.clientMetalEDREnabled
        self.launchAtLogin = TDLoginItemManager.isEnabled
        self.audioPlayer.setEnabled(preferences.clientAudioPlaybackEnabled)

        self.cursorCoordinator = TDRemoteCursorCoordinator(onCursorUpdate: { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let snap = self.cursorCoordinator.takeLatestSnapshot()
                for (sid, win) in self.renderWindows {
                    let showOnThisWindow = snap.isVisible && snap.activeStreamID == sid
                    win.updateRemoteCursor(
                        visible: showOnThisWindow,
                        normalizedX: snap.normalizedX,
                        normalizedY: snap.normalizedY,
                        appearance: snap.appearance
                    )
                }
            }
        })

        rescanPhysicalMonitors()
        startBonjourDiscovery()
        installHotkeys()
        installSystemObservers()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try TDLoginItemManager.setEnabled(enabled)
            launchAtLogin = TDLoginItemManager.isEnabled
            appendLog("로그인 시 자동 실행: \(TDLoginItemManager.statusDescription)")
        } catch {
            launchAtLogin = TDLoginItemManager.isEnabled
            appendLog("[Warning] 로그인 항목 변경 실패: \(error.localizedDescription)")
        }
    }

    public func rescanPhysicalMonitors() {
        let previousEnabled = Dictionary(uniqueKeysWithValues: localMonitors.map { ($0.remoteDisplayID, $0.enabled) })
        var scanned = TDPhysicalDisplayScanner.currentMonitorSpecs()
        for i in scanned.indices {
            if let wasEnabled = previousEnabled[scanned[i].remoteDisplayID] {
                scanned[i].enabled = wasEnabled
            }
        }
        localMonitors = scanned
        appendLog("물리 모니터 \(scanned.count)대 감지됨.")
    }

    public func toggleMonitor(streamID: UInt16) {
        guard let idx = localMonitors.firstIndex(where: { $0.streamID == streamID }) else { return }
        localMonitors[idx].enabled.toggle()
        if case .ready = connectionState {
            rebuildRenderWindowsAndSyncHost()
        }
    }

    public func startBonjourDiscovery() {
        browser?.stop()
        let b = TDPeerBrowser()
        b.onPeersChanged = { [weak self] peers in
            Task { @MainActor in
                self?.discoveredPeers = peers
            }
        }
        b.start()
        browser = b
    }

    public func connect(to peer: TDDiscoveredPeer) {
        if TDNetworkInterfaceScanner.isSelfAddress(peer.name) {
            let msg = "⚠️ 자기 자신(\(peer.name))에는 Display Hub로 연결할 수 없습니다."
            statusMessage = msg
            appendLog(msg)
            return
        }
        userInitiatedDisconnect = false
        let target = ConnectionTarget.endpoint(peer.endpoint, peer.name)
        connect(target: target)
    }

    public func connectManual() {
        let trimmed = manualHostIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            appendLog("Host의 IP 주소(예: 10.99.40.1 또는 169.254.x.x)를 입력해 주세요.")
            return
        }
        if TDNetworkInterfaceScanner.isSelfAddress(trimmed) {
            let msg = "⚠️ 자기 자신(\(trimmed))에는 연결할 수 없습니다! 반대편 Host Mac의 IP를 입력해 주세요."
            statusMessage = msg
            appendLog(msg)
            return
        }
        userInitiatedDisconnect = false
        let target = ConnectionTarget.hostPort(trimmed, port)
        connect(target: target)
    }

    public func disconnect() {
        userInitiatedDisconnect = true
        isReconnecting = false
        reconnectTask?.cancel()
        reconnectTask = nil
        teardownConnectionsAndWindows()
        connectionState = .idle
        connectedHostName = nil
        rxMbps = 0
        rttMs = 0
        statusMessage = "연결 해제됨"
        appendLog("Host 연결 해제.")
    }

    public func toggleOverlaysVisibility() {
        overlaysVisible.toggle()
        for win in renderWindows.values {
            if overlaysVisible {
                win.show()
            } else {
                win.hide()
            }
        }
        appendLog(overlaysVisible ? "전체화면 오버레이 표시" : "전체화면 오버레이 일시 숨김 (로컬 Mac 조작 가능)")
    }

    public func toggleMiniHUD() {
        showMiniHUD.toggle()
        appendLog(showMiniHUD ? "미니 상태 HUD 켜짐" : "미니 상태 HUD 꺼짐")
    }

    private func connect(target: ConnectionTarget) {
        isReconnecting = false
        reconnectTask?.cancel()
        reconnectTask = nil
        teardownConnectionsAndWindows()
        rescanPhysicalMonitors()

        lastTarget = target
        let conn = target.makeConnection()
        let connID = conn.id
        controlConnection = conn
        statusMessage = "\(target.label) 연결 시도 중..."
        appendLog("연결 시도: \(target.label)")

        conn.onStateChange = { [weak self] state in
            Task { @MainActor in
                guard let self, self.controlConnection?.id == connID else { return }
                self.connectionState = state
                switch state {
                case .connecting:
                    self.statusMessage = "\(target.label) 연결 중..."
                case .ready(let remote):
                    self.statusMessage = "연결됨: \(remote)"
                    self.appendLog("Host 연결 완료: \(remote)")
                    self.sleepPreventer.begin()
                    self.sendHelloAndSync()
                    self.startStatsTimer()
                case .failed(let err):
                    self.statusMessage = "연결 실패: \(err)"
                    self.appendLog("[Error] \(err)")
                    self.teardownRenderWindowsAndVideoChannels()
                    self.sleepPreventer.end()
                    self.scheduleAutoReconnectIfNeeded()
                case .cancelled:
                    self.statusMessage = "연결 종료됨"
                    self.teardownRenderWindowsAndVideoChannels()
                    self.sleepPreventer.end()
                    self.scheduleAutoReconnectIfNeeded()
                case .idle:
                    break
                }
            }
        }

        let videoLock = fastVideoDispatchLock
        let audio = audioPlayer
        let cursorCoord = cursorCoordinator!
        conn.onPacket = { [weak self] packet in
            switch packet.header.type {
            case .videoFormat:
                let win = videoLock.withLock { $0.windows[packet.header.streamID] }
                win?.enqueueVideoFormat(packet)
            case .videoFrame:
                let sid = packet.header.streamID
                let win = videoLock.withLock { st -> TDDisplayRenderWindow? in
                    st.frameCounts[sid, default: 0] += 1
                    return st.windows[sid]
                }
                win?.enqueueVideoFrame(packet)
            case .losslessTileFrame:
                let sid = packet.header.streamID
                let win = videoLock.withLock { st -> TDDisplayRenderWindow? in
                    st.frameCounts[sid, default: 0] += 1
                    return st.windows[sid]
                }
                win?.enqueueLosslessTileFrame(packet)
            case .audioFrame:
                audio.enqueueAudioPacket(packet)
            case .cursorState:
                if let cursor = try? TDCursorStatePayload.deserialize(from: packet.payload) {
                    cursorCoord.apply(streamID: packet.header.streamID, state: cursor)
                }
            case .cursorImage:
                if let imgPayload = try? TDCursorImagePayload.deserialize(from: packet.payload) {
                    cursorCoord.applyCursorImage(imgPayload)
                }
            default:
                Task { @MainActor in
                    self?.handleControlOrPingPacket(packet)
                }
            }
        }

        conn.start()
    }

    private func scheduleAutoReconnectIfNeeded() {
        guard autoReconnectEnabled, !userInitiatedDisconnect, let target = lastTarget else {
            isReconnecting = false
            return
        }
        reconnectTask?.cancel()
        isReconnecting = true
        statusMessage = "2초 후 자동 재연결 대기 중..."
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled, !self.userInitiatedDisconnect else { return }
            self.isReconnecting = false
            self.appendLog("자동 재연결 시도: \(target.label)")
            self.connect(target: target)
        }
    }

    private func sendHelloAndSync() {
        guard let conn = controlConnection else { return }
        let hello = TDControlMessage.hello(
            role: "client",
            hostName: Host.current().localizedName ?? "Display-Hub",
            version: ThunderDisplayVersion.current,
            protocolVersion: ThunderDisplayVersion.protocolVersion
        )
        if let pkt = try? hello.toPacket() {
            conn.send(pkt)
        }
        rebuildRenderWindowsAndSyncHost()
    }

    private func rebuildRenderWindowsAndSyncHost() {
        teardownRenderWindowsAndVideoChannels()
        let enabledMonitors = localMonitors.filter { $0.enabled }

        for spec in enabledMonitors {
            let screen = TDPhysicalDisplayScanner.screen(for: spec.remoteDisplayID)
            let connRef = controlConnection
            let win = TDDisplayRenderWindow(
                streamID: spec.streamID,
                title: "Host → #\(spec.streamID + 1) \(spec.name)",
                targetScreen: screen,
                fullscreenOverlay: fullscreenOverlayMode,
                useMetalEDR: metalEDREnabled,
                onNeedsKeyframe: { sid in
                    guard let connRef else { return }
                    if let pkt = try? TDControlMessage.requestKeyframe(streamID: sid).toPacket() {
                        connRef.send(pkt)
                    }
                }
            )
            win.setHUDVisible(showMiniHUD)
            win.updateHUDText("⚡ TD #\(spec.streamID + 1) · \(spec.pixelWidth)×\(spec.pixelHeight) · 대기 중")
            if overlaysVisible {
                win.show()
            }
            renderWindows[spec.streamID] = win
        }

        let snapshotWindows = renderWindows
        fastVideoDispatchLock.withLock { st in
            st.windows = snapshotWindows
            st.frameCounts.removeAll()
        }
        var displayMap: [UInt16: CGDirectDisplayID] = [:]
        for (sid, win) in renderWindows {
            if let dispID = win.targetDisplayID {
                displayMap[sid] = dispID
            }
        }
        cursorCoordinator.updateDisplayMap(displayMap)
        if fullscreenOverlayMode && overlaysVisible {
            cursorCoordinator.parkLocalCursorAtCorner()
            TDDisplayRenderWindow.applyGlobalCursorVisibility(false)
        }

        // Open dedicated per-display TCP video connections to eliminate HOL blocking for multi-monitor 4K
        if let target = lastTarget {
            for spec in enabledMonitors {
                openDedicatedVideoChannel(for: spec.streamID, target: target)
            }
        }

        let inv = TDControlMessage.monitorInventory(monitors: localMonitors)
        if let pkt = try? inv.toPacket() {
            controlConnection?.send(pkt)
            appendLog("활성 물리 모니터 \(enabledMonitors.count)대 스펙 전송 (독립 비디오 채널 \(enabledMonitors.count)개 요청)")
        }
    }

    private func openDedicatedVideoChannel(for streamID: UInt16, target: ConnectionTarget) {
        let vConn = target.makeConnection()
        let videoLock = fastVideoDispatchLock

        vConn.onStateChange = { [weak self] state in
            if case .ready = state {
                if let bindPkt = try? TDControlMessage.bindVideoStream(streamID: streamID).toPacket() {
                    vConn.send(bindPkt)
                }
                Task { @MainActor in
                    self?.appendLog("전용 비디오 채널 #\(streamID + 1) 연결 완료")
                }
            }
        }

        vConn.onPacket = { packet in
            switch packet.header.type {
            case .videoFormat:
                let win = videoLock.withLock { $0.windows[packet.header.streamID] }
                win?.enqueueVideoFormat(packet)
            case .videoFrame:
                let sid = packet.header.streamID
                let win = videoLock.withLock { st -> TDDisplayRenderWindow? in
                    st.frameCounts[sid, default: 0] += 1
                    return st.windows[sid]
                }
                win?.enqueueVideoFrame(packet)
            case .losslessTileFrame:
                let sid = packet.header.streamID
                let win = videoLock.withLock { st -> TDDisplayRenderWindow? in
                    st.frameCounts[sid, default: 0] += 1
                    return st.windows[sid]
                }
                win?.enqueueLosslessTileFrame(packet)
            default:
                break
            }
        }

        videoConnections[streamID] = vConn
        vConn.start()
    }

    private func handleControlOrPingPacket(_ packet: TDPacket) {
        switch packet.header.type {
        case .control:
            if let msg = try? TDControlMessage.from(packet: packet) {
                switch msg {
                case .hello(_, let hostName, let version, _):
                    connectedHostName = "\(hostName) (v\(version))"
                    appendLog("Host 확인: \(hostName) v\(version)")
                case .streamStarted(let sid, let vID, let w, let h, let fps, let mbps):
                    appendLog("스트림 #\(sid + 1) 시작됨: 가상ID=\(vID), \(w)×\(h) @\(Int(fps))fps (\(mbps)Mbps)")
                case .streamStopped(let sid, let reason):
                    appendLog("스트림 #\(sid + 1) 중지됨: \(reason)")
                default:
                    break
                }
            }
        case .pong:
            let nowMs = TDMonotonicClock.milliseconds()
            let diff = nowMs &- packet.header.timestampMs
            if diff < 10_000 {
                rttMs = Double(diff)
            }
        default:
            break
        }
    }

    private func teardownConnectionsAndWindows() {
        controlConnection?.onStateChange = nil
        controlConnection?.onPacket = nil
        controlConnection?.cancel()
        controlConnection = nil
        teardownRenderWindowsAndVideoChannels()
        audioPlayer.stop()
        sleepPreventer.end()
        statsTimer?.invalidate()
        statsTimer = nil
    }

    private func teardownRenderWindowsAndVideoChannels() {
        for (_, vc) in videoConnections {
            vc.onStateChange = nil
            vc.onPacket = nil
            vc.cancel()
        }
        videoConnections.removeAll()

        fastVideoDispatchLock.withLock { st in
            st.windows.removeAll()
            st.frameCounts.removeAll()
        }
        cursorCoordinator.reset()
        cursorCoordinator.updateDisplayMap([:])
        for win in renderWindows.values {
            win.close()
        }
        TDDisplayRenderWindow.applyGlobalCursorVisibility(true)
        renderWindows.removeAll()
        receivedFrameCounts.removeAll()
        prevFrameCounts.removeAll()
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        prevTotalRxBytes = 0
        prevFrameCounts.removeAll()
        prevStatsTime = Date()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateClientStatsAndHUD()
            }
        }
    }

    private func updateClientStatsAndHUD() {
        guard let controlConn = controlConnection else { return }
        var totalRx = controlConn.snapshotCounters().receivedBytes
        for vc in videoConnections.values {
            totalRx += vc.snapshotCounters().receivedBytes
        }

        let now = Date()
        let dt = max(0.1, now.timeIntervalSince(prevStatsTime))
        let deltaBytes = totalRx >= prevTotalRxBytes ? totalRx - prevTotalRxBytes : 0
        rxMbps = (Double(deltaBytes) * 8.0) / (dt * 1_000_000.0)
        prevTotalRxBytes = totalRx
        prevStatsTime = now

        let currentCounts = fastVideoDispatchLock.withLock { $0.frameCounts }
        receivedFrameCounts = currentCounts

        for spec in localMonitors where spec.enabled {
            let sid = spec.streamID
            let cur = currentCounts[sid] ?? 0
            let prev = prevFrameCounts[sid] ?? 0
            let fps = Double(cur >= prev ? cur - prev : 0) / dt
            let text = String(
                format: "⚡ TD #%d · %d×%d · %.0f fps · %.1f Mbps · %.1f ms",
                Int(sid) + 1, spec.pixelWidth, spec.pixelHeight, fps, rxMbps, rttMs
            )
            renderWindows[sid]?.updateHUDText(text)
        }
        prevFrameCounts = currentCounts

        let ping = TDPacket(type: .ping, payload: Data())
        controlConn.send(ping)
    }

    private func installHotkeys() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            let mods = event.modifierFlags.intersection([.command, .option, .shift])
            if mods == [.command, .option, .shift] {
                if event.keyCode == 53 { // Esc
                    Task { @MainActor in
                        self?.toggleOverlaysVisibility()
                    }
                } else if event.keyCode == 4 { // H
                    Task { @MainActor in
                        self?.toggleMiniHUD()
                    }
                }
            }
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handler(event)
            return event
        }
    }

    private func installSystemObservers() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleScreenHotplugSync()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.appendLog("시스템 잠자기 해제 감지 — 디스플레이 및 연결 상태 재동기화")
                if case .ready = self.connectionState {
                    self.scheduleScreenHotplugSync()
                } else {
                    self.scheduleAutoReconnectIfNeeded()
                }
            }
        }
    }

    private func scheduleScreenHotplugSync() {
        screenChangeDebounceTask?.cancel()
        screenChangeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            let beforeSignature = self.localMonitors.map {
                "\($0.remoteDisplayID):\($0.pixelWidth)x\($0.pixelHeight)@\($0.scaleFactor)"
            }
            self.rescanPhysicalMonitors()
            let afterSignature = self.localMonitors.map {
                "\($0.remoteDisplayID):\($0.pixelWidth)x\($0.pixelHeight)@\($0.scaleFactor)"
            }
            if beforeSignature != afterSignature {
                self.appendLog("모니터 핫플러그 변경 감지 (\(beforeSignature.count)대 → \(afterSignature.count)대) — 자동 재동기화!")
                if case .ready = self.connectionState {
                    self.rebuildRenderWindowsAndSyncHost()
                }
            }
        }
    }

    private func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"
        Self.logger.notice("\(line, privacy: .public)")
        logs.append(line)
        if logs.count > 120 {
            logs.removeFirst(logs.count - 120)
        }
    }
}
