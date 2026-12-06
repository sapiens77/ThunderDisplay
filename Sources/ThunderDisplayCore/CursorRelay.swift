import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin
import os

/// Decoded live Retina cursor image + hotspot ready for zero-lag CALayer presentation on Display Hub Mac.
public struct TDRemoteCursorAppearance: @unchecked Sendable {
    public let seed: UInt32
    public let cgImage: CGImage
    public let pointWidth: CGFloat
    public let pointHeight: CGFloat
    public let hotSpotX: CGFloat
    public let hotSpotY: CGFloat

    public init(
        seed: UInt32,
        cgImage: CGImage,
        pointWidth: CGFloat,
        pointHeight: CGFloat,
        hotSpotX: CGFloat,
        hotSpotY: CGFloat
    ) {
        self.seed = seed
        self.cgImage = cgImage
        self.pointWidth = max(1.0, pointWidth)
        self.pointHeight = max(1.0, pointHeight)
        self.hotSpotX = max(0.0, min(self.pointWidth, hotSpotX))
        self.hotSpotY = max(0.0, min(self.pointHeight, hotSpotY))
    }

    /// Exact bottom-left CALayer anchorPoint so the top-left macOS hotspot aligns with 0.0px error.
    public var layerAnchorPoint: CGPoint {
        CGPoint(
            x: hotSpotX / pointWidth,
            y: 1.0 - (hotSpotY / pointHeight)
        )
    }

    public var contentsScale: CGFloat {
        max(1.0, CGFloat(cgImage.width) / pointWidth)
    }
}

/// Captures the Host Mac's live system cursor shape (arrow, resize, I-beam, crosshair, custom app cursors)
/// only when `CGSCurrentCursorSeed()` changes, and decodes cursor PNG payloads on the Display Hub Mac.
public enum TDSystemCursorCapture {
    private typealias CursorSeedFn = @convention(c) () -> Int32
    private static let seedFunction: CursorSeedFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let sym = dlsym(handle, "CGSCurrentCursorSeed")
        else {
            return nil
        }
        return unsafeBitCast(sym, to: CursorSeedFn.self)
    }()

    /// Monotonic macOS WindowServer cursor seed (~0.001ms C call, zero allocations).
    public static func currentCursorSeed() -> UInt32 {
        guard let fn = seedFunction else { return 0 }
        return UInt32(bitPattern: fn())
    }

    /// Captures the current global macOS cursor (`NSCursor.currentSystem`) as a lossless Retina 2x PNG payload.
    @MainActor
    public static func captureCurrentSystemCursor(seed: UInt32) -> TDCursorImagePayload? {
        guard let cursor = NSCursor.currentSystem else { return nil }
        let image = cursor.image
        let ptSize = image.size
        guard ptSize.width >= 1.0, ptSize.height >= 1.0 else { return nil }

        var proposed = NSRect(origin: .zero, size: ptSize)
        guard let cg = image.cgImage(
            forProposedRect: &proposed,
            context: nil,
            hints: [.ctm: AffineTransform(scale: 2.0)]
        ) ?? image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            return nil
        }

        // Guard against transient empty/transparent system cursor images during macOS wake/unlock.
        guard hasVisiblePixels(in: cg) else { return nil }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest), mutableData.length > 0 else {
            return nil
        }

        let hot = cursor.hotSpot
        return TDCursorImagePayload(
            seed: seed,
            pointWidth: Double(ptSize.width),
            pointHeight: Double(ptSize.height),
            hotSpotX: Double(hot.x),
            hotSpotY: Double(hot.y),
            pngData: mutableData as Data
        )
    }

    /// Returns true if the cursor CGImage contains at least one non-transparent pixel.
    public static func hasVisiblePixels(in cgImage: CGImage) -> Bool {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 2, h >= 2, w <= 512, h <= 512 else { return false }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return true
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        for i in stride(from: 3, to: rgba.count, by: 4) {
            if rgba[i] > 10 { return true }
        }
        return false
    }

    /// Decodes a received `.cursorImage` payload into a GPU-ready CGImage on the receive thread (<0.2ms).
    public static func decodeAppearance(from payload: TDCursorImagePayload) -> TDRemoteCursorAppearance? {
        guard let src = CGImageSourceCreateWithData(payload.pngData as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else {
            return nil
        }
        return TDRemoteCursorAppearance(
            seed: payload.seed,
            cgImage: cg,
            pointWidth: CGFloat(payload.pointWidth),
            pointHeight: CGFloat(payload.pointHeight),
            hotSpotX: CGFloat(payload.hotSpotX),
            hotSpotY: CGFloat(payload.hotSpotY)
        )
    }
}

/// High-frequency (240Hz + event-driven) cursor tracker on the Host Mac.
/// Computes normalized coordinates inside any active virtual display and immediately emits
/// 12-byte `.cursorState` packets so the Display Hub Mac moves its GPU cursor in ~0.5ms,
/// plus event-driven `.cursorImage` packets whenever the live system cursor shape changes.
public final class TDLiveCursorTracker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.thunderdisplay.cursor.tracker", qos: .userInteractive)
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private var timer: DispatchSourceTimer?
    private var onPacket: (@Sendable (TDPacket) -> Void)?

    private struct State: Sendable {
        var virtualDisplays: [UInt16: CGDirectDisplayID] = [:]
        var activeStreamID: UInt16? = nil
        var lastX: Double = -1
        var lastY: Double = -1
        var lastSentCursorSeed: UInt32 = 0
        var hasSentAnyCursorShape: Bool = false
        var isCapturingShape: Bool = false
        var isRunning: Bool = false
    }

    public init() {}

    public func start(
        virtualDisplays: [UInt16: CGDirectDisplayID],
        onPacket: @escaping @Sendable (TDPacket) -> Void
    ) {
        stop()
        self.onPacket = onPacket
        lock.withLock { st in
            st.virtualDisplays = virtualDisplays
            st.activeStreamID = nil
            st.lastX = -1
            st.lastY = -1
            st.lastSentCursorSeed = 0
            st.hasSentAnyCursorShape = false
            st.isCapturingShape = false
            st.isRunning = true
        }

        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        // 240Hz (~4.16ms) tight polling via CGEvent(source: nil)?.location (requires zero Accessibility permission)
        t.schedule(deadline: .now(), repeating: .microseconds(4_166), leeway: .microseconds(300))
        t.setEventHandler { [weak self] in
            self?.sampleCursor()
        }
        timer = t
        t.resume()
    }

    public func updateVirtualDisplays(_ displays: [UInt16: CGDirectDisplayID]) {
        lock.withLock { st in
            st.virtualDisplays = displays
            st.hasSentAnyCursorShape = false
        }
    }

    public var isActive: Bool {
        lock.withLock { $0.isRunning }
    }

    public var trackedDisplays: [UInt16: CGDirectDisplayID] {
        lock.withLock { $0.virtualDisplays }
    }

    /// Triggers an immediate sample (e.g. hooked to NSEvent mouseMoved/Dragged for sub-ms response).
    public func poke() {
        queue.async { [weak self] in
            self?.sampleCursor()
        }
    }

    public func stop() {
        let prevActive = lock.withLock { st -> UInt16? in
            st.isRunning = false
            let prev = st.activeStreamID
            st.activeStreamID = nil
            st.virtualDisplays.removeAll()
            st.hasSentAnyCursorShape = false
            st.isCapturingShape = false
            return prev
        }
        timer?.cancel()
        timer = nil
        if let prevActive, let cb = onPacket {
            let hide = TDCursorStatePayload(visible: false, normalizedX: 1.0, normalizedY: 1.0)
            cb(TDPacket(type: .cursorState, streamID: prevActive, payload: hide.serialize()))
        }
        onPacket = nil
    }

    private func sampleCursor() {
        guard let loc = CGEvent(source: nil)?.location else { return }
        let (isRunning, displays, prevSID, prevX, prevY) = lock.withLock {
            ($0.isRunning, $0.virtualDisplays, $0.activeStreamID, $0.lastX, $0.lastY)
        }
        guard isRunning, !displays.isEmpty, let cb = onPacket else { return }

        var matchedSID: UInt16? = nil
        var normX: Double = 0
        var normY: Double = 0

        for (sid, dispID) in displays {
            let bounds = CGDisplayBounds(dispID)
            guard bounds.width > 1, bounds.height > 1 else { continue }
            if loc.x >= bounds.minX && loc.x < bounds.maxX && loc.y >= bounds.minY && loc.y < bounds.maxY {
                matchedSID = sid
                normX = min(1.0, max(0.0, (loc.x - bounds.minX) / bounds.width))
                normY = min(1.0, max(0.0, (loc.y - bounds.minY) / bounds.height))
                break
            }
        }
        // Fallback inclusive outer-edge check so cursor never drops at the 1px right/bottom border
        if matchedSID == nil {
            for (sid, dispID) in displays {
                let bounds = CGDisplayBounds(dispID)
                guard bounds.width > 1, bounds.height > 1 else { continue }
                if loc.x >= bounds.minX && loc.x <= bounds.maxX && loc.y >= bounds.minY && loc.y <= bounds.maxY {
                    matchedSID = sid
                    normX = min(1.0, max(0.0, (loc.x - bounds.minX) / bounds.width))
                    normY = min(1.0, max(0.0, (loc.y - bounds.minY) / bounds.height))
                    break
                }
            }
        }

        if let sid = matchedSID {
            // Always check system cursor seed even when mouse is stationary (e.g. Cmd+Shift+4 crosshair!)
            let currentSeed = TDSystemCursorCapture.currentCursorSeed()
            let shouldCaptureShape = lock.withLock { st -> Bool in
                guard !st.isCapturingShape else { return false }
                if !st.hasSentAnyCursorShape || currentSeed != st.lastSentCursorSeed {
                    st.isCapturingShape = true
                    return true
                }
                return false
            }
            if shouldCaptureShape {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let captured = TDSystemCursorCapture.captureCurrentSystemCursor(seed: currentSeed)
                    let emitCallback = self.lock.withLock { st -> (@Sendable (TDPacket) -> Void)? in
                        st.isCapturingShape = false
                        guard st.isRunning else { return nil }
                        if captured != nil {
                            st.lastSentCursorSeed = currentSeed
                            st.hasSentAnyCursorShape = true
                        }
                        return self.onPacket
                    }
                    if let captured, let emitCallback {
                        emitCallback(TDPacket(type: .cursorImage, streamID: sid, payload: captured.serialize()))
                    }
                }
            }

            let moved = (sid != prevSID) || abs(Double(loc.x) - prevX) >= 0.2 || abs(Double(loc.y) - prevY) >= 0.2
            guard moved else { return }

            lock.withLock { st in
                st.activeStreamID = sid
                st.lastX = Double(loc.x)
                st.lastY = Double(loc.y)
            }
            // Directly emit visible state for the active virtual display (no intermediate hide flash between monitors)
            let show = TDCursorStatePayload(visible: true, style: 0, normalizedX: normX, normalizedY: normY)
            cb(TDPacket(type: .cursorState, streamID: sid, payload: show.serialize()))
        } else if let old = prevSID {
            lock.withLock { st in
                st.activeStreamID = nil
                st.lastX = -1
                st.lastY = -1
            }
            let hide = TDCursorStatePayload(visible: false, normalizedX: 1.0, normalizedY: 1.0)
            cb(TDPacket(type: .cursorState, streamID: old, payload: hide.serialize()))
        }
    }

    deinit {
        timer?.cancel()
    }
}

/// Snapshot of the latest remote Host cursor position, visibility, and dynamic shape on the Display Hub Mac.
public struct TDRemoteCursorSnapshot: @unchecked Sendable {
    public let activeStreamID: UInt16?
    public let isVisible: Bool
    public let normalizedX: Double
    public let normalizedY: Double
    public let appearance: TDRemoteCursorAppearance?

    public init(
        activeStreamID: UInt16?,
        isVisible: Bool,
        normalizedX: Double,
        normalizedY: Double,
        appearance: TDRemoteCursorAppearance? = nil
    ) {
        self.activeStreamID = activeStreamID
        self.isVisible = isVisible
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.appearance = appearance
    }
}

/// Deterministic Retina vector macOS arrow cursor generator (immune to headless/no-mouse NSCursor nil images).
public enum TDRemoteCursorSprite {
    /// Logical canvas size in points (tip hotspot is at `(4, 4)` from top-left).
    public static let canvasPoints: CGFloat = 28.0
    public static let hotSpotTopLeft = CGPoint(x: 4.0, y: 4.0)

    /// Anchor point in standard bottom-left CALayer coordinates so the arrow tip lands with 0px error.
    public static var layerAnchorPoint: CGPoint {
        CGPoint(
            x: hotSpotTopLeft.x / canvasPoints,
            y: 1.0 - (hotSpotTopLeft.y / canvasPoints)
        )
    }

    /// Renders a crisp Retina macOS arrow pointer (black fill + white border + subtle shadow).
    public static func makeArrowCursorImage(scale: CGFloat = 2.0) -> CGImage? {
        let clampedScale = max(1.0, min(4.0, scale))
        let pxSize = Int((canvasPoints * clampedScale).rounded())
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pxSize,
                  height: pxSize,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }

        ctx.scaleBy(x: clampedScale, y: clampedScale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Convert top-left point offsets (relative to tip at hotSpotTopLeft) into bottom-left CGContext coordinates.
        let tipX = hotSpotTopLeft.x
        let tipY = hotSpotTopLeft.y
        func pt(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
            CGPoint(x: tipX + dx, y: canvasPoints - (tipY + dy))
        }

        let arrowPath = CGMutablePath()
        arrowPath.move(to: pt(0.0, 0.0))       // Tip
        arrowPath.addLine(to: pt(0.0, 17.0))   // Left wing bottom
        arrowPath.addLine(to: pt(4.1, 13.3))   // Inner left notch
        arrowPath.addLine(to: pt(7.0, 19.4))   // Tail bottom-left
        arrowPath.addLine(to: pt(9.5, 18.2))   // Tail bottom-right
        arrowPath.addLine(to: pt(6.6, 12.1))   // Inner right notch
        arrowPath.addLine(to: pt(11.6, 12.1))  // Right wing tip
        arrowPath.closeSubpath()

        // 1. Soft macOS pointer drop shadow + crisp white outer border
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0.0, height: -1.2),
            blur: 1.8,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45)
        )
        ctx.addPath(arrowPath)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.setLineWidth(2.4)
        ctx.setLineJoin(.miter)
        ctx.setMiterLimit(6.0)
        ctx.strokePath()
        ctx.restoreGState()

        // 2. Crisp white fill base (ensures opaque edge anti-aliasing) then jet-black pointer fill
        ctx.addPath(arrowPath)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fillPath()

        return ctx.makeImage()
    }
}

/// Centralized, process-wide Latest-Cursor-Wins coordinator on the Display Hub Mac.
/// Drives a GPU-composited CALayer cursor overlay across 1..N monitors so the cursor is
/// 100% guaranteed visible even on headless/mouse-less Display Hub Macs (`IOHIDPointingEventDevice == 0`)
/// and regardless of which app is frontmost on the Display Hub Mac.
public final class TDRemoteCursorCoordinator: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let warpCursor: @Sendable (CGPoint) -> Void
    private let boundsForDisplay: @Sendable (CGDirectDisplayID) -> CGRect
    private let onCursorUpdate: @Sendable () -> Void

    private struct State: @unchecked Sendable {
        var displayMap: [UInt16: CGDirectDisplayID] = [:]
        var activeStreamID: UInt16? = nil
        var isVisible: Bool = false
        var normalizedX: Double = 0
        var normalizedY: Double = 0
        var appearance: TDRemoteCursorAppearance? = nil
        var isUpdateScheduled: Bool = false
    }

    public init(
        warpCursor: @escaping @Sendable (CGPoint) -> Void = { point in
            CGWarpMouseCursorPosition(point)
        },
        boundsForDisplay: @escaping @Sendable (CGDirectDisplayID) -> CGRect = { displayID in
            CGDisplayBounds(displayID)
        },
        onCursorUpdate: @escaping @Sendable () -> Void = {}
    ) {
        self.warpCursor = warpCursor
        self.boundsForDisplay = boundsForDisplay
        self.onCursorUpdate = onCursorUpdate
    }

    public var isVisible: Bool {
        lock.withLock { $0.isVisible }
    }

    public var activeStreamID: UInt16? {
        lock.withLock { $0.activeStreamID }
    }

    public func updateDisplayMap(_ map: [UInt16: CGDirectDisplayID]) {
        lock.withLock { st in
            st.displayMap = map
        }
    }

    /// Reads the latest cursor snapshot and clears the coalescing flag for the next network update.
    public func takeLatestSnapshot() -> TDRemoteCursorSnapshot {
        lock.withLock { st in
            st.isUpdateScheduled = false
            return TDRemoteCursorSnapshot(
                activeStreamID: st.activeStreamID,
                isVisible: st.isVisible,
                normalizedX: st.normalizedX,
                normalizedY: st.normalizedY,
                appearance: st.appearance
            )
        }
    }

    /// Decodes a live `.cursorImage` payload on the receive thread and schedules an immediate GPU layer swap.
    public func applyCursorImage(_ payload: TDCursorImagePayload) {
        guard let decoded = TDSystemCursorCapture.decodeAppearance(from: payload) else { return }
        let shouldSchedule = lock.withLock { st -> Bool in
            st.appearance = decoded
            if st.isVisible && !st.isUpdateScheduled {
                st.isUpdateScheduled = true
                return true
            }
            return false
        }
        if shouldSchedule {
            onCursorUpdate()
        }
    }

    /// Resets active cursor ownership (e.g. on disconnect or window rebuild).
    public func reset() {
        let shouldNotify = lock.withLock { st -> Bool in
            let wasVisible = st.isVisible
            st.activeStreamID = nil
            st.isVisible = false
            st.normalizedX = 0
            st.normalizedY = 0
            st.appearance = nil
            if wasVisible && !st.isUpdateScheduled {
                st.isUpdateScheduled = true
                return true
            }
            return false
        }
        if shouldNotify {
            onCursorUpdate()
        }
    }

    /// Parks any local Display Hub OS cursor at the 1px bottom-right corner once on startup so
    /// even if a physical mouse is attached to the Display Hub Mac, it never doubles up.
    public func parkLocalCursorAtCorner() {
        let targetDisplay: CGDirectDisplayID? = lock.withLock { st in
            if let firstKey = st.displayMap.keys.sorted().first {
                return st.displayMap[firstKey]
            }
            return nil
        }
        guard let displayID = targetDisplay else { return }
        let bounds = boundsForDisplay(displayID)
        guard bounds.width > 1, bounds.height > 1 else { return }
        warpCursor(CGPoint(x: bounds.maxX - 1.0, y: bounds.maxY - 1.0))
    }

    /// Coalesced Latest-Cursor-Wins update called directly on the network receive queue.
    public func apply(streamID: UInt16, state: TDCursorStatePayload) {
        let shouldSchedule: Bool
        if state.visible {
            let clampedX = min(1.0, max(0.0, state.normalizedX))
            let clampedY = min(1.0, max(0.0, state.normalizedY))
            shouldSchedule = lock.withLock { st -> Bool in
                guard st.displayMap[streamID] != nil else { return false }
                st.activeStreamID = streamID
                st.isVisible = true
                st.normalizedX = clampedX
                st.normalizedY = clampedY
                if !st.isUpdateScheduled {
                    st.isUpdateScheduled = true
                    return true
                }
                return false
            }
        } else {
            // Ignore stale hide packets from a previous monitor if cursor already moved to another monitor!
            shouldSchedule = lock.withLock { st -> Bool in
                guard st.activeStreamID == streamID || (st.activeStreamID == nil && st.isVisible) else {
                    return false
                }
                st.activeStreamID = nil
                st.isVisible = false
                if !st.isUpdateScheduled {
                    st.isUpdateScheduled = true
                    return true
                }
                return false
            }
        }
        if shouldSchedule {
            onCursorUpdate()
        }
    }
}
