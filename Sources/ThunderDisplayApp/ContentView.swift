import SwiftUI
import ThunderDisplayCore

struct ContentView: View {
    @Binding var selectedMode: TDAppMode
    var hostController: TDHostController
    var clientController: TDClientController

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if selectedMode == .host {
                        HostDashboardView(
                            controller: hostController,
                            isClientActive: clientController.isSessionActive,
                            onDisconnectClient: { clientController.disconnect() }
                        )
                    } else {
                        ClientDashboardView(
                            controller: clientController,
                            isHostRunning: hostController.isListening,
                            onStopHost: { hostController.stopServer() }
                        )
                    }
                }
                .padding(20)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 14) {
            ThunderDisplayLogoView(size: 38)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("ThunderDisplay")
                        .font(.title2.bold())
                    Text("v\(ThunderDisplayVersion.current)")
                        .font(.caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.18), in: Capsule())
                }
                Text("Thunderbolt Bridge 초저지연 멀티 가상 모니터 확장 (Host Mac ↔ Display Hub Mac)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("모드", selection: $selectedMode) {
                ForEach(TDAppMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 340)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
    }
}

private struct HostDashboardView: View {
    @Bindable var controller: TDHostController
    let isClientActive: Bool
    let onDisconnectClient: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isClientActive {
                HStack(spacing: 12) {
                    Label("현재 Display Hub 모드가 활성화되어 있어 Host 서버 시작이 잠겨 있습니다.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout.bold())
                    Spacer()
                    Button("Display Hub 연결 중지") {
                        onDisconnectClient()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }
                .padding(12)
                .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }

            // 1. Permission & Virtual Display Support banner
            HStack(spacing: 12) {
                Label(
                    TDVirtualDisplayManager.isSupported ? "CGVirtualDisplay 지원됨" : "CGVirtualDisplay 미지원",
                    systemImage: TDVirtualDisplayManager.isSupported ? "checkmark.seal.fill" : "xmark.octagon.fill"
                )
                .foregroundStyle(TDVirtualDisplayManager.isSupported ? .green : .red)

                Divider().frame(height: 16)

                Label(
                    controller.screenRecordingGranted ? "화면 기록 권한 허용됨" : "화면 기록 권한 필요",
                    systemImage: controller.screenRecordingGranted ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(controller.screenRecordingGranted ? .green : .orange)

                Spacer()

                if !controller.screenRecordingGranted {
                    Button("권한 허용 열기") {
                        controller.requestScreenRecordingPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }

                Button("새로고침") {
                    controller.refreshEnvironment()
                }
            }
            .padding(12)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            // 2. Host Control & Stream Quality
            GroupBox("Host 송신 서버 제어") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Button(controller.isListening ? "Host 서버 중지" : "Host 서버 시작") {
                            if controller.isListening {
                                controller.stopServer()
                            } else {
                                controller.startServer()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(controller.isListening ? .red : .accentColor)
                        .disabled(!controller.isListening && isClientActive)

                        Button(controller.isLocalSelfTestActive ? "로컬 셀프테스트 중지" : "가상 모니터 1대 로컬 셀프테스트") {
                            controller.toggleLocalSelfTest()
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Text(controller.statusMessage)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 16) {
                            Picker("화질 프로파일", selection: $controller.qualityProfile) {
                                ForEach(TDQualityProfile.allCases) { profile in
                                    Text(profile.displayName).tag(profile)
                                }
                            }
                            .frame(maxWidth: 310)

                            Picker("색공간", selection: $controller.colorSpace) {
                                ForEach(TDColorSpace.allCases) { cs in
                                    Text(cs.displayName).tag(cs)
                                }
                            }
                            .frame(maxWidth: 190)

                            Picker("FPS", selection: $controller.targetFPS) {
                                Text("60 fps").tag(60)
                                Text("90 fps").tag(90)
                                Text("120 fps").tag(120)
                            }
                            .frame(width: 105)

                            Spacer()

                            if !controller.activeStreams.isEmpty {
                                Button("설정 즉시 적용") {
                                    controller.applySettingsAndRestartStreams()
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        HStack {
                            Text("비트레이트:")
                            Slider(value: Binding(
                                get: { Double(controller.bitrateMbps) },
                                set: { controller.bitrateMbps = Int($0) }
                            ), in: 20...350, step: 10)
                            .frame(width: 220)
                            Text("\(controller.bitrateMbps) Mbps")
                                .font(.body.monospacedDigit().bold())
                                .frame(width: 78, alignment: .trailing)
                            Text(controller.qualityProfile.isLosslessTile
                                 ? "(⚡ 100% 무손실 LZ4 타일 모드: 비트레이트 무제한)"
                                 : "(TB4 150~250 Mbps 권장 · Wi-Fi 25~40 Mbps)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 16) {
                            Toggle("⚡ 0.5ms 하드웨어 커서 릴레이", isOn: $controller.hardwareCursorRelayEnabled)
                            Toggle("🔊 시스템 오디오 (48kHz)", isOn: $controller.audioStreamingEnabled)
                            Toggle("실행 시 Host 자동 시작", isOn: $controller.autoStartOnLaunch)
                            Toggle("로그인 시 자동 실행", isOn: Binding(
                                get: { controller.launchAtLogin },
                                set: { controller.setLaunchAtLogin($0) }
                            ))
                        }
                    }
                }
                .padding(8)
            }

            // 3. Network Interfaces (Thunderbolt Bridge highlighted)
            GroupBox("네트워크 인터페이스 (Display Hub에서 아래 IP로 연결하거나 Bonjour 자동 탐색)") {
                VStack(alignment: .leading, spacing: 6) {
                    if controller.localInterfaces.isEmpty {
                        Text("활성 IPv4 인터페이스가 없습니다.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(controller.localInterfaces) { iface in
                            HStack {
                                Text(iface.displayLabel)
                                    .font(.body.monospaced())
                                    .foregroundStyle(iface.isThunderboltBridge ? .primary : .secondary)
                                Spacer()
                                if iface.isThunderboltBridge {
                                    Text("권장 (초고속 직결)")
                                        .font(.caption.bold())
                                        .foregroundStyle(.green)
                                }
                                Button("IP 복사") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(iface.address, forType: .string)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                .padding(8)
            }

            // 4. Connected Client & Active Virtual Displays
            GroupBox("활성 가상 모니터 스트림 (\(controller.activeStreams.count)대)") {
                VStack(alignment: .leading, spacing: 8) {
                    if let clientName = controller.connectedClientName {
                        Text("연결된 출력 허브: \(clientName)")
                            .font(.callout.bold())
                            .foregroundStyle(.green)
                    } else {
                        Text("Display Hub Mac이 연결되면 물려 있는 물리 모니터 스펙대로 가상 모니터가 자동 생성됩니다.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(controller.activeStreams.values.sorted(by: { $0.streamID < $1.streamID })) { stat in
                        HStack {
                            Image(systemName: "display")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading) {
                                HStack(spacing: 6) {
                                    Text("가상 모니터 #\(stat.streamID + 1) — \(stat.name)")
                                        .font(.headline)
                                    Text(stat.profileTag)
                                        .font(.caption2.monospaced().bold())
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(.blue.opacity(0.18), in: Capsule())
                                    if stat.dedicatedChannelBound {
                                        Text("⚡ 독립 채널")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(.green.opacity(0.16), in: Capsule())
                                    }
                                }
                                Text("\(stat.resolutionText)  |  CGDisplayID: \(stat.virtualDisplayID)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(String(format: "%.1f fps  |  %.1f Mbps", stat.fps, stat.mbps))
                                    .font(.callout.monospacedDigit().bold())
                                Text("누적 프레임: \(stat.totalFrames)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(8)
            }

            LogConsoleView(logs: controller.logs)
        }
    }
}

private struct ClientDashboardView: View {
    @Bindable var controller: TDClientController
    let isHostRunning: Bool
    let onStopHost: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isHostRunning {
                HStack(spacing: 12) {
                    Label("현재 이 Mac은 [Host Mac (Sender)] 서버 실행 중입니다. 자기 연결 루프 방지를 위해 Display Hub 연결이 잠겨 있습니다.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout.bold())
                    Spacer()
                    Button("Host 서버 중지") {
                        onStopHost()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }
                .padding(12)
                .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }

            // 1. Host Connection Panel
            GroupBox("Host Mac 연결") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        TextField("Host IP (예: 10.99.40.1 또는 169.254.x.x)", text: $controller.manualHostIP)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())

                        TextField("포트", value: $controller.port, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)

                        if controller.isSessionActive {
                            Button("연결 중지") {
                                controller.disconnect()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        } else {
                            Button("수동 연결") {
                                controller.connectManual()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isHostRunning)
                        }
                    }

                    if !controller.discoveredPeers.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("자동 검색된 Host Mac (Bonjour):")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(controller.discoveredPeers) { peer in
                                HStack {
                                    Image(systemName: "desktopcomputer")
                                    Text(peer.name)
                                        .font(.body.bold())
                                    Spacer()
                                    Button("원클릭 연결") {
                                        controller.connect(to: peer)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(isHostRunning || controller.isSessionActive)
                                }
                                .padding(6)
                                .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }

                    HStack(spacing: 16) {
                        Toggle("전체화면 오버레이", isOn: $controller.fullscreenOverlayMode)
                        Toggle("자동 재연결", isOn: $controller.autoReconnectEnabled)
                        Toggle("미니 상태 HUD", isOn: $controller.showMiniHUD)
                        Toggle("🔊 Host 오디오 재생", isOn: $controller.audioPlaybackEnabled)

                        Spacer()

                        if case .ready = controller.connectionState {
                            Button(controller.overlaysVisible ? "오버레이 일시 숨김" : "오버레이 다시 표시") {
                                controller.toggleOverlaysVisibility()
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    HStack(spacing: 18) {
                        Toggle("Metal 10-bit EDR/HDR", isOn: $controller.metalEDREnabled)
                        Toggle("앱 실행 시 자동 연결", isOn: $controller.autoConnectOnLaunch)
                        Toggle("로그인 시 자동 실행", isOn: Binding(
                            get: { controller.launchAtLogin },
                            set: { controller.setLaunchAtLogin($0) }
                        ))
                        Spacer()
                    }

                    HStack {
                        Text("상태: \(controller.statusMessage)")
                            .font(.callout.monospaced())
                        Spacer()
                        if case .ready = controller.connectionState {
                            Text(String(format: "수신 %.1f Mbps  |  RTT %.1f ms", controller.rxMbps, controller.rttMs))
                                .font(.callout.monospacedDigit().bold())
                                .foregroundStyle(.green)
                        }
                    }

                    Text("단축키: ⌘+⌥+⇧+Esc (오버레이 토글)  |  ⌘+⌥+⇧+H (미니 HUD 토글)  |  모니터 추가 연결 시 자동 핫플러그 확장")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            // 2. Local Physical Monitors on Display Hub Mac
            GroupBox("이 Mac(Display Hub)에 연결된 물리 모니터 (\(controller.localMonitors.count)대)") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("체크된 모니터들이 Host Mac의 확장 가상 모니터로 1:1 매핑됩니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("모니터 재스캔") {
                            controller.rescanPhysicalMonitors()
                        }
                    }

                    ForEach(controller.localMonitors) { monitor in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { monitor.enabled },
                                set: { _ in controller.toggleMonitor(streamID: monitor.streamID) }
                            )) {
                                VStack(alignment: .leading) {
                                    Text("모니터 #\(monitor.streamID + 1) — \(monitor.name)")
                                        .font(.headline)
                                    Text("\(monitor.summaryLabel)  |  DisplayID: \(monitor.remoteDisplayID)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let count = controller.receivedFrameCounts[monitor.streamID], count > 0 {
                                Text("수신 \(count) frames")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.green)
                            }
                        }
                        .padding(8)
                        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(8)
            }

            LogConsoleView(logs: controller.logs)
        }
    }
}

struct ThunderDisplayLogoView: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let s = min(w, h) / 100.0

            // Squircle dark obsidian background
            let rect = CGRect(x: 1 * s, y: 1 * s, width: 98 * s, height: 98 * s)
            let bgPath = Path(roundedRect: rect, cornerRadius: 22 * s)
            context.fill(
                bgPath,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.11, green: 0.13, blue: 0.20),
                        Color(red: 0.04, green: 0.05, blue: 0.09)
                    ]),
                    startPoint: CGPoint(x: w / 2, y: 0),
                    endPoint: CGPoint(x: w / 2, y: h)
                )
            )
            context.stroke(bgPath, with: .color(.white.opacity(0.16)), lineWidth: max(1.0, 1.4 * s))

            let cy = 48.0 * s
            let monW = 31.0 * s
            let monH = 23.0 * s
            let r = 3.8 * s
            let gap = 5.5 * s
            let leftRect = CGRect(x: 13.5 * s, y: cy - monH / 2, width: monW, height: monH)
            let rightRect = CGRect(x: 55.5 * s, y: cy - monH / 2, width: monW, height: monH)
            let strokeStyle = StrokeStyle(lineWidth: max(1.5, 2.5 * s), lineCap: .round, lineJoin: .round)

            // Left open C-frame monitor
            var leftPath = Path()
            leftPath.move(to: CGPoint(x: leftRect.maxX, y: cy - gap))
            leftPath.addArc(tangent1End: CGPoint(x: leftRect.maxX, y: leftRect.minY), tangent2End: CGPoint(x: leftRect.minX, y: leftRect.minY), radius: r)
            leftPath.addArc(tangent1End: CGPoint(x: leftRect.minX, y: leftRect.minY), tangent2End: CGPoint(x: leftRect.minX, y: leftRect.maxY), radius: r)
            leftPath.addArc(tangent1End: CGPoint(x: leftRect.minX, y: leftRect.maxY), tangent2End: CGPoint(x: leftRect.maxX, y: leftRect.maxY), radius: r)
            leftPath.addArc(tangent1End: CGPoint(x: leftRect.maxX, y: leftRect.maxY), tangent2End: CGPoint(x: leftRect.maxX, y: cy + gap), radius: r)
            leftPath.addLine(to: CGPoint(x: leftRect.maxX, y: cy + gap))
            context.stroke(leftPath, with: .color(.white.opacity(0.95)), style: strokeStyle)

            // Right mirrored C-frame monitor
            var rightPath = Path()
            rightPath.move(to: CGPoint(x: rightRect.minX, y: cy + gap))
            rightPath.addArc(tangent1End: CGPoint(x: rightRect.minX, y: rightRect.maxY), tangent2End: CGPoint(x: rightRect.maxX, y: rightRect.maxY), radius: r)
            rightPath.addArc(tangent1End: CGPoint(x: rightRect.maxX, y: rightRect.maxY), tangent2End: CGPoint(x: rightRect.maxX, y: rightRect.minY), radius: r)
            rightPath.addArc(tangent1End: CGPoint(x: rightRect.maxX, y: rightRect.minY), tangent2End: CGPoint(x: rightRect.minX, y: rightRect.minY), radius: r)
            rightPath.addArc(tangent1End: CGPoint(x: rightRect.minX, y: rightRect.minY), tangent2End: CGPoint(x: rightRect.minX, y: cy - gap), radius: r)
            rightPath.addLine(to: CGPoint(x: rightRect.minX, y: cy - gap))
            context.stroke(rightPath, with: .color(.white.opacity(0.95)), style: strokeStyle)

            // Minimal floating monitor base lines
            var bases = Path()
            let baseY = leftRect.maxY + 5.5 * s
            bases.move(to: CGPoint(x: leftRect.midX - 6.5 * s, y: baseY))
            bases.addLine(to: CGPoint(x: leftRect.midX + 6.5 * s, y: baseY))
            bases.move(to: CGPoint(x: rightRect.midX - 6.5 * s, y: baseY))
            bases.addLine(to: CGPoint(x: rightRect.midX + 6.5 * s, y: baseY))
            context.stroke(bases, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: max(1.2, 1.9 * s), lineCap: .round))

            // Electric cyan -> gold -> cyan Thunderbolt pulse line
            var bolt = Path()
            bolt.move(to: CGPoint(x: 24.0 * s, y: cy))
            bolt.addLine(to: CGPoint(x: 42.5 * s, y: cy))
            bolt.addLine(to: CGPoint(x: 51.0 * s, y: cy - 12.5 * s))
            bolt.addLine(to: CGPoint(x: 49.0 * s, y: cy + 12.5 * s))
            bolt.addLine(to: CGPoint(x: 57.5 * s, y: cy))
            bolt.addLine(to: CGPoint(x: 76.0 * s, y: cy))
            context.stroke(
                bolt,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.24, green: 0.84, blue: 0.99),
                        Color(red: 0.99, green: 0.84, blue: 0.26),
                        Color(red: 0.24, green: 0.84, blue: 0.99)
                    ]),
                    startPoint: CGPoint(x: 23 * s, y: cy),
                    endPoint: CGPoint(x: 77 * s, y: cy)
                ),
                style: StrokeStyle(lineWidth: max(1.6, 2.6 * s), lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: size, height: size)
    }
}

private struct LogConsoleView: View {
    let logs: [String]

    var body: some View {
        GroupBox("실시간 로그") {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(logs.enumerated()), id: \.offset) { idx, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .id(idx)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
                .frame(height: 130)
                .onChange(of: logs.count) { _, newCount in
                    if newCount > 0 {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
        }
    }
}
