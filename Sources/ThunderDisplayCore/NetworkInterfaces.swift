import Foundation
import Darwin

public struct TDNetworkInterfaceInfo: Sendable, Equatable, Identifiable {
    public var id: String { "\(name)-\(address)" }
    public let name: String
    public let address: String
    public let isThunderboltBridge: Bool
    public let isLinkLocal: Bool

    public var displayLabel: String {
        if isThunderboltBridge {
            return "⚡ Thunderbolt Bridge (\(name)): \(address)"
        }
        return "\(name): \(address)"
    }
}

public enum TDNetworkInterfaceScanner {
    /// Lists active IPv4 interfaces, sorting Thunderbolt Bridge (bridge0) first.
    public static func activeIPv4Interfaces() -> [TDNetworkInterfaceInfo] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var results: [TDNetworkInterfaceInfo] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ptr = cursor {
            let interface = ptr.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET)
            {
                let name = String(cString: interface.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if rc == 0 {
                    let utf8Bytes = hostname.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                    let ip = String(decoding: utf8Bytes, as: UTF8.self)
                    let isBridge = name.hasPrefix("bridge")
                    let isLinkLocal = ip.hasPrefix("169.254.")
                    results.append(
                        TDNetworkInterfaceInfo(
                            name: name,
                            address: ip,
                            isThunderboltBridge: isBridge,
                            isLinkLocal: isLinkLocal
                        )
                    )
                }
            }
            cursor = interface.ifa_next
        }

        return results.sorted { lhs, rhs in
            if lhs.isThunderboltBridge != rhs.isThunderboltBridge {
                return lhs.isThunderboltBridge
            }
            return lhs.name < rhs.name
        }
    }

    /// Returns true if `host` refers to this local Mac (loopback, own IPv4 interface, or own hostname),
    /// preventing self-connection feedback loops when running dual-mode ThunderDisplay.
    public static func isSelfAddress(
        _ host: String,
        localIPs: [String]? = nil,
        localHostNames: [String]? = nil
    ) -> Bool {
        let normalized = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !normalized.isEmpty else { return false }

        if normalized == "localhost"
            || normalized == "localhost.localdomain"
            || normalized == "127.0.0.1"
            || normalized.hasPrefix("127.")
            || normalized == "::1"
            || normalized == "0.0.0.0"
        {
            return true
        }

        let ips = (localIPs ?? activeIPv4Interfaces().map(\.address)).map { $0.lowercased() }
        if ips.contains(normalized) {
            return true
        }

        let names: [String]
        if let localHostNames {
            names = localHostNames
        } else {
            var collected: [String] = [ProcessInfo.processInfo.hostName]
            if let localized = Host.current().localizedName {
                collected.append(localized)
                collected.append("\(localized).local")
            }
            names = collected
        }
        let loweredNames = Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        return loweredNames.contains(normalized)
    }
}
