import Foundation
import Network
import os

public enum TDConnectionState: Sendable, Equatable {
    case idle
    case connecting
    case ready(remoteDescription: String)
    case failed(String)
    case cancelled
}

public struct TDDiscoveredPeer: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let endpoint: NWEndpoint

    public init(name: String, endpoint: NWEndpoint) {
        self.id = name
        self.name = name
        self.endpoint = endpoint
    }
}

/// Low-latency TCP framed connection with backpressure-aware video frame dropping.
public final class TDConnection: @unchecked Sendable {
    public let id = UUID()
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var inFlightVideoFrames: Int = 0
        var droppedVideoFrames: UInt64 = 0
        var sentBytes: UInt64 = 0
        var receivedBytes: UInt64 = 0
        var isClosed: Bool = false
    }

    public var onPacket: (@Sendable (TDPacket) -> Void)?
    public var onStateChange: (@Sendable (TDConnectionState) -> Void)?
    public var onBackpressure: (@Sendable (Int) -> Void)?

    /// When false (default in v0.2.0), P-frames are never randomly dropped mid-GOP so HEVC inter-frame
    /// chains stay intact without stutter. Backpressure is reported via `onBackpressure` instead.
    public var dropVideoOnBackpressure: Bool = false

    public init(connection: NWConnection, label: String = "com.thunderdisplay.conn") {
        self.connection = connection
        self.queue = DispatchQueue(label: "\(label).\(UUID().uuidString.prefix(6))", qos: .userInteractive)
    }

    public convenience init(host: String, port: UInt16) {
        let params = Self.makeLowLatencyTCPParameters()
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: ThunderDisplayVersion.defaultPort)
        let conn = NWConnection(host: nwHost, port: nwPort, using: params)
        self.init(connection: conn, label: "com.thunderdisplay.client")
    }

    public convenience init(endpoint: NWEndpoint) {
        let params = Self.makeLowLatencyTCPParameters()
        let conn = NWConnection(to: endpoint, using: params)
        self.init(connection: conn, label: "com.thunderdisplay.client")
    }

    public static func makeLowLatencyTCPParameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableFastOpen = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo
        return params
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] newState in
            guard let self else { return }
            switch newState {
            case .preparing:
                self.onStateChange?(.connecting)
            case .ready:
                let desc = String(describing: self.connection.endpoint)
                self.onStateChange?(.ready(remoteDescription: desc))
                self.receiveNextHeader()
            case .waiting(let err):
                self.onStateChange?(.failed("Waiting: \(err.localizedDescription)"))
            case .failed(let err):
                self.stateLock.withLock { $0.isClosed = true }
                self.onStateChange?(.failed(err.localizedDescription))
            case .cancelled:
                self.stateLock.withLock { $0.isClosed = true }
                self.onStateChange?(.cancelled)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func cancel() {
        stateLock.withLock { $0.isClosed = true }
        connection.cancel()
    }

    /// Sends a framed packet. By default preserves P-frame chains so HEVC decoding never breaks;
    /// triggers `onBackpressure` if in-flight frames exceed threshold.
    @discardableResult
    public func send(_ packet: TDPacket) -> Bool {
        let isDroppableVideo = dropVideoOnBackpressure && packet.header.type == .videoFrame && !packet.header.flags.contains(.keyframe)
        let (shouldSend, backpressureCount): (Bool, Int?) = stateLock.withLock { st in
            if st.isClosed { return (false, nil) }
            if isDroppableVideo && st.inFlightVideoFrames >= 8 {
                st.droppedVideoFrames += 1
                return (false, st.inFlightVideoFrames)
            }
            var bp: Int? = nil
            if packet.header.type == .videoFrame {
                st.inFlightVideoFrames += 1
                if st.inFlightVideoFrames == 16 {
                    bp = st.inFlightVideoFrames
                }
            }
            return (true, bp)
        }
        if let bp = backpressureCount {
            onBackpressure?(bp)
        }
        guard shouldSend else { return false }

        let wire = packet.toWireData()
        let isVideo = packet.header.type == .videoFrame
        connection.send(content: wire, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.stateLock.withLock { st in
                if isVideo && st.inFlightVideoFrames > 0 {
                    st.inFlightVideoFrames -= 1
                }
                if error == nil {
                    st.sentBytes += UInt64(wire.count)
                }
            }
        })
        return true
    }

    public func snapshotCounters() -> (sentBytes: UInt64, receivedBytes: UInt64, droppedFrames: UInt64) {
        stateLock.withLock { ($0.sentBytes, $0.receivedBytes, $0.droppedVideoFrames) }
    }

    private func receiveNextHeader() {
        connection.receive(
            minimumIncompleteLength: TDFrameHeader.byteSize,
            maximumLength: TDFrameHeader.byteSize
        ) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let error {
                self.stateLock.withLock { $0.isClosed = true }
                self.onStateChange?(.failed(error.localizedDescription))
                self.connection.cancel()
                return
            }
            guard let headerData = content, headerData.count == TDFrameHeader.byteSize else {
                if isComplete {
                    self.stateLock.withLock { $0.isClosed = true }
                    self.onStateChange?(.cancelled)
                }
                return
            }

            do {
                let header = try TDFrameHeader.deserialize(from: headerData)
                if header.payloadLength == 0 {
                    self.stateLock.withLock { $0.receivedBytes += UInt64(TDFrameHeader.byteSize) }
                    self.onPacket?(TDPacket(header: header, payload: Data()))
                    self.receiveNextHeader()
                } else {
                    self.receivePayload(for: header)
                }
            } catch {
                self.stateLock.withLock { $0.isClosed = true }
                self.onStateChange?(.failed("Protocol framing error: \(error.localizedDescription)"))
                self.connection.cancel()
            }
        }
    }

    private func receivePayload(for header: TDFrameHeader) {
        let length = Int(header.payloadLength)
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let error {
                self.stateLock.withLock { $0.isClosed = true }
                self.onStateChange?(.failed(error.localizedDescription))
                self.connection.cancel()
                return
            }
            guard let payload = content, payload.count == length else {
                if isComplete {
                    self.stateLock.withLock { $0.isClosed = true }
                    self.onStateChange?(.cancelled)
                }
                return
            }
            self.stateLock.withLock { $0.receivedBytes += UInt64(TDFrameHeader.byteSize + length) }
            self.onPacket?(TDPacket(header: header, payload: payload))
            self.receiveNextHeader()
        }
    }
}

/// Host TCP server advertising over Bonjour (`_thunderdisplay._tcp`).
public final class TDServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.thunderdisplay.server", qos: .userInteractive)

    public var onNewConnection: (@Sendable (TDConnection) -> Void)?
    public var onStateChange: (@Sendable (String) -> Void)?

    public var listeningPort: UInt16 {
        listener.port?.rawValue ?? 0
    }

    public init(port: UInt16 = ThunderDisplayVersion.defaultPort, advertiseBonjour: Bool = true, serviceName: String? = nil) throws {
        let params = TDConnection.makeLowLatencyTCPParameters()
        if port == 0 {
            self.listener = try NWListener(using: params)
        } else if let nwPort = NWEndpoint.Port(rawValue: port) {
            self.listener = try NWListener(using: params, on: nwPort)
        } else {
            self.listener = try NWListener(using: params)
        }

        if advertiseBonjour {
            let name = serviceName ?? Host.current().localizedName ?? "ThunderDisplay-Host"
            self.listener.service = NWListener.Service(
                name: name,
                type: ThunderDisplayVersion.bonjourServiceType
            )
        }
    }

    public func start() {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onStateChange?("Listening on port \(self.listeningPort)")
            case .failed(let err):
                self.onStateChange?("Listener failed: \(err.localizedDescription)")
            case .cancelled:
                self.onStateChange?("Stopped")
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] nwConn in
            guard let self else { return }
            let conn = TDConnection(connection: nwConn, label: "com.thunderdisplay.server.peer")
            self.onNewConnection?(conn)
        }
        listener.start(queue: queue)
    }

    public func stop() {
        listener.cancel()
    }
}

/// Bonjour browser for discovering a ThunderDisplay Host over Thunderbolt Bridge or LAN.
public final class TDPeerBrowser: @unchecked Sendable {
    private let browser: NWBrowser
    private let queue = DispatchQueue(label: "com.thunderdisplay.browser", qos: .utility)

    public var onPeersChanged: (@Sendable ([TDDiscoveredPeer]) -> Void)?

    public init() {
        let descriptor = NWBrowser.Descriptor.bonjour(type: ThunderDisplayVersion.bonjourServiceType, domain: nil)
        let params = NWParameters()
        params.includePeerToPeer = true
        self.browser = NWBrowser(for: descriptor, using: params)
    }

    public func start() {
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            var peers: [TDDiscoveredPeer] = []
            for result in results {
                if case let .service(name, _, _, _) = result.endpoint {
                    peers.append(TDDiscoveredPeer(name: name, endpoint: result.endpoint))
                }
            }
            peers.sort { $0.name < $1.name }
            self.onPeersChanged?(peers)
        }
        browser.start(queue: queue)
    }

    public func stop() {
        browser.cancel()
    }
}
