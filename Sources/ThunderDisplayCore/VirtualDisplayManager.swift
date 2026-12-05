import Foundation
import CoreGraphics
import CGVirtualDisplayBridge

public struct TDVirtualDisplayInstance: @unchecked Sendable {
    public let streamID: UInt16
    public let spec: TDMonitorSpec
    public let handle: TDVirtualDisplayHandle
    public var displayID: CGDirectDisplayID { handle.displayID }
}

public enum TDVirtualDisplayError: Error, LocalizedError {
    case unsupportedSystem
    case creationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSystem:
            return "CGVirtualDisplay is not supported on this macOS version."
        case .creationFailed(let detail):
            return "Virtual display creation failed: \(detail)"
        }
    }
}

/// Manages N macOS virtual displays on the Host Mac matching physical monitors attached to the Display Hub Mac.
@MainActor
public final class TDVirtualDisplayManager {
    private var displays: [UInt16: TDVirtualDisplayInstance] = [:]

    public init() {}

    public static var isSupported: Bool {
        TDVirtualDisplayHandle.isSupportedOnCurrentSystem()
    }

    public var activeDisplays: [TDVirtualDisplayInstance] {
        displays.values.sorted { $0.streamID < $1.streamID }
    }

    public func display(for streamID: UInt16) -> TDVirtualDisplayInstance? {
        displays[streamID]
    }

    @discardableResult
    public func createOrReplaceDisplay(
        for spec: TDMonitorSpec,
        colorSpace: TDColorSpace = .displayP3,
        onTerminated: (@Sendable (UInt16) -> Void)? = nil
    ) throws -> TDVirtualDisplayInstance {
        guard Self.isSupported else {
            throw TDVirtualDisplayError.unsupportedSystem
        }

        if let existing = displays.removeValue(forKey: spec.streamID) {
            existing.handle.invalidate()
        }

        let config = TDVirtualDisplayConfig()
        config.name = "TD-\(spec.streamID + 1) \(spec.name)"
        config.vendorID = 0x5444 // "TD"
        config.productID = 0x1000 + UInt32(spec.streamID)
        config.serialNumber = 0x534D_0001 + UInt32(spec.streamID)
        config.pixelWidth = UInt32(max(640, spec.pixelWidth))
        config.pixelHeight = UInt32(max(480, spec.pixelHeight))
        config.logicalWidth = UInt32(max(640, spec.logicalWidth))
        config.logicalHeight = UInt32(max(480, spec.logicalHeight))
        config.refreshRate = spec.refreshRate > 0 ? spec.refreshRate : 60.0
        config.hiDPI = spec.isHiDPI
        config.useDisplayP3 = (colorSpace == .displayP3)

        // Ensure physical millimeter dimensions match portrait vs landscape orientation accurately.
        let rawW = max(150.0, spec.sizeMillimetersWidth)
        let rawH = max(120.0, spec.sizeMillimetersHeight)
        if spec.isPortrait && rawW > rawH {
            config.sizeInMillimeters = CGSize(width: rawH, height: rawW)
        } else if !spec.isPortrait && rawH > rawW {
            config.sizeInMillimeters = CGSize(width: rawH, height: rawW)
        } else {
            config.sizeInMillimeters = CGSize(width: rawW, height: rawH)
        }

        let streamID = spec.streamID
        let handle: TDVirtualDisplayHandle
        do {
            handle = try TDVirtualDisplayHandle(
                config: config,
                terminationHandler: {
                    onTerminated?(streamID)
                }
            )
        } catch {
            throw TDVirtualDisplayError.creationFailed(error.localizedDescription)
        }

        let instance = TDVirtualDisplayInstance(streamID: spec.streamID, spec: spec, handle: handle)
        displays[spec.streamID] = instance
        return instance
    }

    public func removeDisplay(streamID: UInt16) {
        if let existing = displays.removeValue(forKey: streamID) {
            existing.handle.invalidate()
        }
    }

    public func removeAll() {
        for instance in displays.values {
            instance.handle.invalidate()
        }
        displays.removeAll()
    }
}
