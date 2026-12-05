import Foundation

/// Persists ThunderDisplay Host/Client settings in UserDefaults.
public final class TDUserPreferences: @unchecked Sendable {
    public static let shared = TDUserPreferences()

    private let defaults: UserDefaults
    private let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "td.v2.") {
        self.defaults = defaults
        self.prefix = prefix
    }

    private func key(_ name: String) -> String { "\(prefix)\(name)" }

    // MARK: - Host Preferences
    public var hostPort: UInt16 {
        get {
            let v = defaults.integer(forKey: key("hostPort"))
            return v > 0 && v <= Int(UInt16.max) ? UInt16(v) : ThunderDisplayVersion.defaultPort
        }
        set { defaults.set(Int(newValue), forKey: key("hostPort")) }
    }

    public var hostBitrateMbps: Int {
        get {
            let v = defaults.integer(forKey: key("hostBitrateMbps"))
            return v >= 10 ? v : 150
        }
        set { defaults.set(newValue, forKey: key("hostBitrateMbps")) }
    }

    public var hostTargetFPS: Int {
        get {
            let v = defaults.integer(forKey: key("hostTargetFPS"))
            return v >= 30 ? v : 60
        }
        set { defaults.set(newValue, forKey: key("hostTargetFPS")) }
    }

    public var hostQualityProfile: TDQualityProfile {
        get {
            guard let raw = defaults.string(forKey: key("hostQualityProfile")),
                  let p = TDQualityProfile(rawValue: raw) else {
                return .crisp444
            }
            return p
        }
        set { defaults.set(newValue.rawValue, forKey: key("hostQualityProfile")) }
    }

    public var hostColorSpace: TDColorSpace {
        get {
            guard let raw = defaults.string(forKey: key("hostColorSpace")),
                  let cs = TDColorSpace(rawValue: raw) else {
                return .displayP3
            }
            return cs
        }
        set { defaults.set(newValue.rawValue, forKey: key("hostColorSpace")) }
    }

    public var hostAudioStreamingEnabled: Bool {
        get { defaults.object(forKey: key("hostAudioStreamingEnabled")) as? Bool ?? false }
        set { defaults.set(newValue, forKey: key("hostAudioStreamingEnabled")) }
    }

    public var hostAutoStartOnLaunch: Bool {
        get { defaults.object(forKey: key("hostAutoStartOnLaunch")) as? Bool ?? false }
        set { defaults.set(newValue, forKey: key("hostAutoStartOnLaunch")) }
    }

    public var hostHardwareCursorRelay: Bool {
        get { defaults.object(forKey: key("hostHardwareCursorRelay")) as? Bool ?? true }
        set { defaults.set(newValue, forKey: key("hostHardwareCursorRelay")) }
    }

    // MARK: - Client Preferences
    public var clientHostIP: String {
        get { defaults.string(forKey: key("clientHostIP")) ?? "" }
        set { defaults.set(newValue, forKey: key("clientHostIP")) }
    }

    public var clientPort: UInt16 {
        get {
            let v = defaults.integer(forKey: key("clientPort"))
            return v > 0 && v <= Int(UInt16.max) ? UInt16(v) : ThunderDisplayVersion.defaultPort
        }
        set { defaults.set(Int(newValue), forKey: key("clientPort")) }
    }

    public var clientFullscreenOverlay: Bool {
        get { defaults.object(forKey: key("clientFullscreenOverlay")) as? Bool ?? true }
        set { defaults.set(newValue, forKey: key("clientFullscreenOverlay")) }
    }

    public var clientAutoReconnect: Bool {
        get { defaults.object(forKey: key("clientAutoReconnect")) as? Bool ?? true }
        set { defaults.set(newValue, forKey: key("clientAutoReconnect")) }
    }

    public var clientShowMiniHUD: Bool {
        get { defaults.object(forKey: key("clientShowMiniHUD")) as? Bool ?? false }
        set { defaults.set(newValue, forKey: key("clientShowMiniHUD")) }
    }

    public var clientAudioPlaybackEnabled: Bool {
        get { defaults.object(forKey: key("clientAudioPlaybackEnabled")) as? Bool ?? false }
        set { defaults.set(newValue, forKey: key("clientAudioPlaybackEnabled")) }
    }

    public var clientAutoConnectOnLaunch: Bool {
        get { defaults.object(forKey: key("clientAutoConnectOnLaunch")) as? Bool ?? false }
        set { defaults.set(newValue, forKey: key("clientAutoConnectOnLaunch")) }
    }

    public var clientMetalEDREnabled: Bool {
        get { defaults.object(forKey: key("clientMetalEDREnabled")) as? Bool ?? true }
        set { defaults.set(newValue, forKey: key("clientMetalEDREnabled")) }
    }
}
