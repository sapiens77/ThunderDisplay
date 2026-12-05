import Foundation

public enum TDPacketType: UInt8, Sendable, Equatable {
    case control = 1
    case videoFormat = 2
    case videoFrame = 3
    case ping = 4
    case pong = 5
    case audioFrame = 6
    case losslessTileFrame = 7
    case cursorState = 8
    case cursorImage = 9
}

public struct TDFrameFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let keyframe = TDFrameFlags(rawValue: 1 << 0)
    public static let hevc = TDFrameFlags(rawValue: 1 << 1)
}

public enum TDProtocolError: Error, LocalizedError, Equatable {
    case truncatedHeader
    case invalidMagic(UInt32)
    case unknownPacketType(UInt8)
    case payloadTooLarge(UInt32)
    case invalidVideoFormatPayload

    public var errorDescription: String? {
        switch self {
        case .truncatedHeader:
            return "Packet header is shorter than 16 bytes."
        case .invalidMagic(let magic):
            return String(format: "Invalid packet magic: 0x%08X", magic)
        case .unknownPacketType(let raw):
            return "Unknown packet type: \(raw)"
        case .payloadTooLarge(let size):
            return "Payload exceeds maximum allowed size: \(size) bytes"
        case .invalidVideoFormatPayload:
            return "Malformed video format parameter set payload."
        }
    }
}

/// 16-byte big-endian fixed wire header for ThunderDisplay.
public struct TDFrameHeader: Sendable, Equatable {
    public static let byteSize = 16
    public static let magic: UInt32 = 0x5444_5350 // "TDSP"
    public static let maxPayloadSize: UInt32 = 64 * 1024 * 1024 // 64 MB (supports full lossless 4K/5K keyframes)

    public var type: TDPacketType
    public var flags: TDFrameFlags
    public var streamID: UInt16
    public var payloadLength: UInt32
    public var timestampMs: UInt32

    public init(
        type: TDPacketType,
        flags: TDFrameFlags = [],
        streamID: UInt16 = 0,
        payloadLength: UInt32,
        timestampMs: UInt32 = TDMonotonicClock.milliseconds()
    ) {
        self.type = type
        self.flags = flags
        self.streamID = streamID
        self.payloadLength = payloadLength
        self.timestampMs = timestampMs
    }

    public func serialize() -> Data {
        var data = Data(capacity: Self.byteSize)
        data.appendBigEndian(Self.magic)
        data.append(type.rawValue)
        data.append(flags.rawValue)
        data.appendBigEndian(streamID)
        data.appendBigEndian(payloadLength)
        data.appendBigEndian(timestampMs)
        return data
    }

    public static func deserialize(from data: Data) throws -> TDFrameHeader {
        guard data.count >= Self.byteSize else {
            throw TDProtocolError.truncatedHeader
        }
        let magic = data.readBigEndianUInt32(at: 0)
        guard magic == Self.magic else {
            throw TDProtocolError.invalidMagic(magic)
        }
        let rawType = data[data.startIndex + 4]
        guard let packetType = TDPacketType(rawValue: rawType) else {
            throw TDProtocolError.unknownPacketType(rawType)
        }
        let flags = TDFrameFlags(rawValue: data[data.startIndex + 5])
        let streamID = data.readBigEndianUInt16(at: 6)
        let payloadLength = data.readBigEndianUInt32(at: 8)
        guard payloadLength <= Self.maxPayloadSize else {
            throw TDProtocolError.payloadTooLarge(payloadLength)
        }
        let timestampMs = data.readBigEndianUInt32(at: 12)
        return TDFrameHeader(
            type: packetType,
            flags: flags,
            streamID: streamID,
            payloadLength: payloadLength,
            timestampMs: timestampMs
        )
    }
}

public struct TDPacket: Sendable, Equatable {
    public let header: TDFrameHeader
    public let payload: Data

    public init(header: TDFrameHeader, payload: Data) {
        self.header = header
        self.payload = payload
    }

    public init(
        type: TDPacketType,
        flags: TDFrameFlags = [],
        streamID: UInt16 = 0,
        payload: Data,
        timestampMs: UInt32 = TDMonotonicClock.milliseconds()
    ) {
        self.header = TDFrameHeader(
            type: type,
            flags: flags,
            streamID: streamID,
            payloadLength: UInt32(payload.count),
            timestampMs: timestampMs
        )
        self.payload = payload
    }

    public func toWireData() -> Data {
        var wire = Data(capacity: TDFrameHeader.byteSize + payload.count)
        wire.append(header.serialize())
        wire.append(payload)
        return wire
    }
}

public struct TDMonitorSpec: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt16 { streamID }
    public var streamID: UInt16
    public var remoteDisplayID: UInt32
    public var name: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var logicalWidth: Int
    public var logicalHeight: Int
    public var scaleFactor: Double
    public var refreshRate: Double
    public var enabled: Bool
    public var sizeMillimetersWidth: Double
    public var sizeMillimetersHeight: Double
    public var rotationDegrees: Int

    public init(
        streamID: UInt16,
        remoteDisplayID: UInt32,
        name: String,
        pixelWidth: Int,
        pixelHeight: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        scaleFactor: Double,
        refreshRate: Double,
        enabled: Bool = true,
        sizeMillimetersWidth: Double = 597.0,
        sizeMillimetersHeight: Double = 336.0,
        rotationDegrees: Int = 0
    ) {
        self.streamID = streamID
        self.remoteDisplayID = remoteDisplayID
        self.name = name
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.scaleFactor = scaleFactor
        self.refreshRate = refreshRate
        self.enabled = enabled
        self.sizeMillimetersWidth = sizeMillimetersWidth
        self.sizeMillimetersHeight = sizeMillimetersHeight
        self.rotationDegrees = rotationDegrees
    }

    public var isPortrait: Bool {
        pixelHeight > pixelWidth || rotationDegrees == 90 || rotationDegrees == 270
    }

    public var isHiDPI: Bool {
        scaleFactor >= 1.5 || (pixelWidth >= logicalWidth * 2 && logicalWidth > 0)
    }

    public var summaryLabel: String {
        let hz = Int(refreshRate.rounded())
        let orient = isPortrait ? " [세로 \(rotationDegrees > 0 ? "\(rotationDegrees)°" : "Portrait")]" : ""
        if isHiDPI {
            return "\(logicalWidth)×\(logicalHeight) HiDPI (\(pixelWidth)×\(pixelHeight)) @\(hz)Hz\(orient)"
        }
        return "\(pixelWidth)×\(pixelHeight) @\(hz)Hz\(orient)"
    }
}

public enum TDColorSpace: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case displayP3 = "displayP3"
    case sRGB = "sRGB"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .displayP3: return "Display P3 (광색역 권장)"
        case .sRGB: return "sRGB (표준)"
        }
    }

    public var shortTag: String {
        self == .displayP3 ? "P3" : "sRGB"
    }
}

public enum TDQualityProfile: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case losslessLZ4 = "losslessLZ4"
    case studio44410 = "studio44410"
    case crisp444 = "crisp444"
    case vivid10Bit = "vivid10Bit"
    case balanced = "balanced"
    case h264Fast = "h264Fast"

    public var id: String { rawValue }

    public var isLosslessTile: Bool {
        self == .losslessLZ4
    }

    public var is10Bit: Bool {
        self == .studio44410 || self == .vivid10Bit
    }

    public var codec: TDVideoCodec {
        self == .h264Fast ? .h264 : .hevc
    }

    public var displayName: String {
        switch self {
        case .losslessLZ4:
            return "⚡ 100% 무손실 타일 (LZ4 · 0비트 오차 · TB4 전용)"
        case .studio44410:
            return "HEVC 10-bit 4:4:4 (10-bit Metal/EDR 최고화질)"
        case .crisp444:
            return "HEVC 4:4:4 (칼선명 텍스트 · TB4 권장)"
        case .vivid10Bit:
            return "HEVC 10-bit 4:2:0 (광색역/저대역)"
        case .balanced:
            return "HEVC 8-bit 4:2:0 (Wi-Fi/호환)"
        case .h264Fast:
            return "H.264 High (구형 호환)"
        }
    }

    public var shortTag: String {
        switch self {
        case .losslessLZ4: return "LOSSLESS LZ4"
        case .studio44410: return "HEVC 10b 4:4:4"
        case .crisp444: return "HEVC 4:4:4"
        case .vivid10Bit: return "HEVC 10-bit"
        case .balanced: return "HEVC 4:2:0"
        case .h264Fast: return "H.264"
        }
    }
}

public enum TDControlMessage: Codable, Sendable, Equatable {
    case hello(role: String, hostName: String, version: String, protocolVersion: UInt32)
    case monitorInventory(monitors: [TDMonitorSpec])
    case bindVideoStream(streamID: UInt16)
    case streamStarted(streamID: UInt16, virtualDisplayID: UInt32, width: Int, height: Int, fps: Double, bitrateMbps: Int)
    case streamStopped(streamID: UInt16, reason: String)
    case requestKeyframe(streamID: UInt16)
    case updateConfig(bitrateMbps: Int, targetFPS: Int, useHEVC: Bool, qualityProfile: TDQualityProfile? = nil)

    public func toPacket() throws -> TDPacket {
        let data = try JSONEncoder().encode(self)
        return TDPacket(type: .control, payload: data)
    }

    public static func from(packet: TDPacket) throws -> TDControlMessage {
        try JSONDecoder().decode(TDControlMessage.self, from: packet.payload)
    }
}

public enum TDVideoCodec: UInt8, Sendable, Equatable {
    case h264 = 0
    case hevc = 1
}

/// Compact binary container for HEVC (VPS/SPS/PPS) or H.264 (SPS/PPS) parameter sets.
/// Layout: [codecAndBits:1B][width:4B][height:4B][nalHeaderLen:1B][count:1B] + count * ([len:2B][bytes])
/// Bit 7 (0x80) of codecAndBits signals a 10-bit stream for native 10-bit Metal/EDR output.
public struct TDVideoFormatPayload: Sendable, Equatable {
    public let codec: TDVideoCodec
    public let width: UInt32
    public let height: UInt32
    public let nalUnitHeaderLength: UInt8
    public let parameterSets: [Data]
    public let is10Bit: Bool

    public init(
        codec: TDVideoCodec,
        width: UInt32,
        height: UInt32,
        nalUnitHeaderLength: UInt8 = 4,
        parameterSets: [Data],
        is10Bit: Bool = false
    ) {
        self.codec = codec
        self.width = width
        self.height = height
        self.nalUnitHeaderLength = nalUnitHeaderLength
        self.parameterSets = parameterSets
        self.is10Bit = is10Bit
    }

    public func serialize() -> Data {
        var data = Data()
        let codecByte = codec.rawValue | (is10Bit ? 0x80 : 0x00)
        data.append(codecByte)
        data.appendBigEndian(width)
        data.appendBigEndian(height)
        data.append(nalUnitHeaderLength)
        data.append(UInt8(min(parameterSets.count, Int(UInt8.max))))
        for ps in parameterSets.prefix(Int(UInt8.max)) {
            data.appendBigEndian(UInt16(ps.count))
            data.append(ps)
        }
        return data
    }

    public static func deserialize(from data: Data) throws -> TDVideoFormatPayload {
        guard data.count >= 11 else {
            throw TDProtocolError.invalidVideoFormatPayload
        }
        let rawCodecByte = data[data.startIndex]
        let is10Bit = (rawCodecByte & 0x80) != 0
        guard let codec = TDVideoCodec(rawValue: rawCodecByte & 0x7F) else {
            throw TDProtocolError.invalidVideoFormatPayload
        }
        let width = data.readBigEndianUInt32(at: 1)
        let height = data.readBigEndianUInt32(at: 5)
        let nalHeaderLen = data[data.startIndex + 9]
        let count = Int(data[data.startIndex + 10])
        var offset = 11
        var sets: [Data] = []
        sets.reserveCapacity(count)
        for _ in 0..<count {
            guard offset + 2 <= data.count else {
                throw TDProtocolError.invalidVideoFormatPayload
            }
            let len = Int(data.readBigEndianUInt16(at: offset))
            offset += 2
            guard offset + len <= data.count else {
                throw TDProtocolError.invalidVideoFormatPayload
            }
            let start = data.startIndex + offset
            sets.append(Data(data[start..<(start + len)]))
            offset += len
        }
        return TDVideoFormatPayload(
            codec: codec,
            width: width,
            height: height,
            nalUnitHeaderLength: nalHeaderLen,
            parameterSets: sets,
            is10Bit: is10Bit
        )
    }
}

/// 12-byte ultra-lightweight cursor state payload for ~0.5ms hardware cursor relay.
/// Layout: [visible:1B][style:1B][normXMicro:4B][normYMicro:4B][reserved:2B]
public struct TDCursorStatePayload: Sendable, Equatable {
    public static let byteSize = 12
    public static let scale: Double = 1_000_000.0

    public let visible: Bool
    public let style: UInt8
    public let normalizedX: Double
    public let normalizedY: Double

    public init(visible: Bool, style: UInt8 = 0, normalizedX: Double, normalizedY: Double) {
        self.visible = visible
        self.style = style
        self.normalizedX = max(0.0, min(1.0, normalizedX))
        self.normalizedY = max(0.0, min(1.0, normalizedY))
    }

    public func serialize() -> Data {
        var data = Data(capacity: Self.byteSize)
        data.append(visible ? 1 : 0)
        data.append(style)
        data.appendBigEndian(UInt32((normalizedX * Self.scale).rounded()))
        data.appendBigEndian(UInt32((normalizedY * Self.scale).rounded()))
        data.appendBigEndian(UInt16(0))
        return data
    }

    public static func deserialize(from data: Data) throws -> TDCursorStatePayload {
        guard data.count >= Self.byteSize else {
            throw TDProtocolError.invalidVideoFormatPayload
        }
        let visible = data[data.startIndex] != 0
        let style = data[data.startIndex + 1]
        let nx = Double(data.readBigEndianUInt32(at: 2)) / Self.scale
        let ny = Double(data.readBigEndianUInt32(at: 6)) / Self.scale
        return TDCursorStatePayload(visible: visible, style: style, normalizedX: nx, normalizedY: ny)
    }
}

/// Event-driven Retina cursor image payload sent only when the Host Mac's system cursor shape changes
/// (e.g. arrow -> window resize -> I-beam -> screenshot crosshair).
/// Layout: [seed:4B][pointW*100:4B][pointH*100:4B][hotX*100:4B][hotY*100:4B][pngLen:4B][pngData]
public struct TDCursorImagePayload: Sendable, Equatable {
    public static let headerByteSize = 24
    private static let coordScale: Double = 100.0

    public let seed: UInt32
    public let pointWidth: Double
    public let pointHeight: Double
    public let hotSpotX: Double
    public let hotSpotY: Double
    public let pngData: Data

    public init(
        seed: UInt32,
        pointWidth: Double,
        pointHeight: Double,
        hotSpotX: Double,
        hotSpotY: Double,
        pngData: Data
    ) {
        self.seed = seed
        self.pointWidth = max(1.0, pointWidth)
        self.pointHeight = max(1.0, pointHeight)
        self.hotSpotX = max(0.0, min(self.pointWidth, hotSpotX))
        self.hotSpotY = max(0.0, min(self.pointHeight, hotSpotY))
        self.pngData = pngData
    }

    public func serialize() -> Data {
        var data = Data(capacity: Self.headerByteSize + pngData.count)
        data.appendBigEndian(seed)
        data.appendBigEndian(UInt32((pointWidth * Self.coordScale).rounded()))
        data.appendBigEndian(UInt32((pointHeight * Self.coordScale).rounded()))
        data.appendBigEndian(UInt32((hotSpotX * Self.coordScale).rounded()))
        data.appendBigEndian(UInt32((hotSpotY * Self.coordScale).rounded()))
        data.appendBigEndian(UInt32(pngData.count))
        data.append(pngData)
        return data
    }

    public static func deserialize(from data: Data) throws -> TDCursorImagePayload {
        guard data.count >= Self.headerByteSize else {
            throw TDProtocolError.invalidVideoFormatPayload
        }
        let seed = data.readBigEndianUInt32(at: 0)
        let pw = Double(data.readBigEndianUInt32(at: 4)) / Self.coordScale
        let ph = Double(data.readBigEndianUInt32(at: 8)) / Self.coordScale
        let hx = Double(data.readBigEndianUInt32(at: 12)) / Self.coordScale
        let hy = Double(data.readBigEndianUInt32(at: 16)) / Self.coordScale
        let pngLen = Int(data.readBigEndianUInt32(at: 20))
        guard pngLen > 0, Self.headerByteSize + pngLen <= data.count else {
            throw TDProtocolError.invalidVideoFormatPayload
        }
        let start = data.startIndex + Self.headerByteSize
        let png = Data(data[start..<(start + pngLen)])
        return TDCursorImagePayload(
            seed: seed,
            pointWidth: pw,
            pointHeight: ph,
            hotSpotX: hx,
            hotSpotY: hy,
            pngData: png
        )
    }
}

public enum TDMonotonicClock {
    public static func milliseconds() -> UInt32 {
        let nanos = DispatchTime.now().uptimeNanoseconds
        return UInt32(truncatingIfNeeded: nanos / 1_000_000)
    }
}

extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    func readBigEndianUInt16(at offset: Int) -> UInt16 {
        let base = startIndex + offset
        return (UInt16(self[base]) << 8) | UInt16(self[base + 1])
    }

    func readBigEndianUInt32(at offset: Int) -> UInt32 {
        let base = startIndex + offset
        return (UInt32(self[base]) << 24)
            | (UInt32(self[base + 1]) << 16)
            | (UInt32(self[base + 2]) << 8)
            | UInt32(self[base + 3])
    }
}
