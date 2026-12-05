import SwiftUI
import AppKit
import ThunderDisplayCore

enum TDAppMode: String, CaseIterable, Identifiable {
    case host = "Host Mac (Sender)"
    case client = "Display Hub (Receiver)"
    var id: String { rawValue }
}

struct TDLaunchArguments {
    var mode: TDAppMode = .host
    var hostIP: String? = nil
    var port: UInt16 = ThunderDisplayVersion.defaultPort
    var autoStart: Bool = false
    var windowed: Bool = false

    static func parse(_ args: [String] = CommandLine.arguments) -> TDLaunchArguments {
        var result = TDLaunchArguments()
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--mode":
                if i + 1 < args.count {
                    let v = args[i + 1].lowercased()
                    result.mode = (v == "client") ? .client : .host
                    i += 1
                }
            case "--host":
                if i + 1 < args.count {
                    result.hostIP = args[i + 1]
                    i += 1
                }
            case "--port":
                if i + 1 < args.count, let p = UInt16(args[i + 1]) {
                    result.port = p
                    i += 1
                }
            case "--auto-start":
                result.autoStart = true
            case "--windowed":
                result.windowed = true
            default:
                break
            }
            i += 1
        }
        return result
    }
}

@main
struct ThunderDisplayApp: App {
    @State private var selectedMode: TDAppMode
    @State private var hostController = TDHostController()
    @State private var clientController = TDClientController()
    private let launchArgs: TDLaunchArguments

    init() {
        let parsed = TDLaunchArguments.parse()
        self.launchArgs = parsed
        _selectedMode = State(initialValue: parsed.mode)
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("ThunderDisplay v\(ThunderDisplayVersion.current)") {
            ContentView(
                selectedMode: $selectedMode,
                hostController: hostController,
                clientController: clientController
            )
            .frame(minWidth: 740, minHeight: 580)
            .task {
                applyLaunchArguments()
            }
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra("ThunderDisplay", systemImage: "display.2") {
            Text("ThunderDisplay v\(ThunderDisplayVersion.current)")
            Divider()
            if selectedMode == .host {
                Text("Host: \(hostController.isListening ? "실행 중" : "대기")")
                Button(hostController.isListening ? "Host 중지" : "Host 시작") {
                    if hostController.isListening {
                        hostController.stopServer()
                    } else {
                        hostController.startServer()
                    }
                }
            } else {
                Text("Client: \(clientController.statusMessage)")
                Button(clientController.overlaysVisible ? "전체화면 오버레이 숨기기" : "전체화면 오버레이 보이기") {
                    clientController.toggleOverlaysVisibility()
                }
                Button(clientController.showMiniHUD ? "미니 상태 HUD 끄기" : "미니 상태 HUD 켜기") {
                    clientController.toggleMiniHUD()
                }
            }
            Divider()
            Button("창 앞으로 가져오기") {
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("종료") {
                hostController.stopServer()
                clientController.disconnect()
                NSApp.terminate(nil)
            }
        }
    }

    @MainActor
    private func applyLaunchArguments() {
        if launchArgs.port != ThunderDisplayVersion.defaultPort {
            hostController.port = launchArgs.port
            clientController.port = launchArgs.port
        }
        if let ip = launchArgs.hostIP {
            clientController.manualHostIP = ip
        }
        if launchArgs.windowed {
            clientController.fullscreenOverlayMode = false
        }
        if launchArgs.autoStart {
            if launchArgs.mode == .host {
                hostController.startServer()
            } else if !clientController.manualHostIP.isEmpty {
                clientController.connectManual()
            }
        } else {
            if selectedMode == .host && hostController.autoStartOnLaunch {
                hostController.startServer()
            } else if selectedMode == .client && clientController.autoConnectOnLaunch && !clientController.manualHostIP.isEmpty {
                clientController.connectManual()
            }
        }
    }
}
