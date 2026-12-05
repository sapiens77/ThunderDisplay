import Foundation
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import IOKit.pwr_mgt
import QuartzCore
import os

/// Scans physical displays attached to the current Mac (e.g. up to 3 monitors on a Display Hub Mac).
@MainActor
public enum TDPhysicalDisplayScanner {
    public static func currentMonitorSpecs() -> [TDMonitorSpec] {
        var specs: [TDMonitorSpec] = []
        for screen in NSScreen.screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = CGDirectDisplayID(num.uint32Value)
            // Never report ThunderDisplay's own virtual displays (vendorID "TD" = 0x5444) as physical monitors.
            if CGDisplayVendorNumber(displayID) == 0x5444 {
                continue
            }
            let idx = specs.count
            let scale = Double(screen.backingScaleFactor)
            let logicalW = Int(screen.frame.width.rounded())
            let logicalH = Int(screen.frame.height.rounded())

            var pixelW = Int((Double(logicalW) * scale).rounded())
            var pixelH = Int((Double(logicalH) * scale).rounded())
            var refreshRate = 60.0

            if let mode = CGDisplayCopyDisplayMode(displayID) {
                pixelW = mode.pixelWidth
                pixelH = mode.pixelHeight
                if mode.refreshRate > 0 {
                    refreshRate = mode.refreshRate
                }
            }

            let mmSize = CGDisplayScreenSize(displayID)
            let mmW = mmSize.width > 50 ? Double(mmSize.width) : 597.0
            let mmH = mmSize.height > 50 ? Double(mmSize.height) : 336.0
            let rotation = Int(CGDisplayRotation(displayID).rounded()) % 360

            let rawName = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = rawName.isEmpty ? "External Display #\(idx + 1)" : rawName

            specs.append(
                TDMonitorSpec(
                    streamID: UInt16(idx),
                    remoteDisplayID: displayID,
                    name: displayName,
                    pixelWidth: pixelW,
                    pixelHeight: pixelH,
                    logicalWidth: logicalW,
                    logicalHeight: logicalH,
                    scaleFactor: scale,
                    refreshRate: refreshRate,
                    enabled: true,
                    sizeMillimetersWidth: mmW,
                    sizeMillimetersHeight: mmH,
                    rotationDegrees: rotation
                )
            )
        }
        return specs
    }

    public static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDirectDisplayID(num.uint32Value) == displayID
        }
    }
}

/// Prevents displays on the Display Hub Mac from sleeping while actively rendering remote streams.
@MainActor
public final class TDDisplaySleepPreventer {
    private var assertionID: IOPMAssertionID = 0
    private var isActive = false

    public init() {}

    public func begin() {
        guard !isActive else { return }
        let reason = "ThunderDisplay active remote display rendering" as CFString
        let rc = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &assertionID
        )
        if rc == kIOReturnSuccess {
            isActive = true
        }
    }

    public func end() {
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isActive = false
    }
}

private struct SendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer
}

/// Thread-safe background decode & Latest-Frame-Wins IOSurface mailbox.
/// Completely offloads VTDecompressionSession from MainActor and eliminates playback-clock stutter.
private final class TDDecodeMailbox: @unchecked Sendable {
    let streamID: UInt16
    private let decodeQueue: DispatchQueue
    private let decoder: TDHardwareVideoDecoder
    private let losslessAssembler = TDLosslessTileAssembler()
    private let mailboxLock = OSAllocatedUnfairLock(initialState: MailboxState())
    private let onPresentReady: @Sendable () -> Void
    private let onNeedsKeyframe: @Sendable (UInt16) -> Void

    private struct MailboxState: Sendable {
        var latestPixelBuffer: SendablePixelBuffer? = nil
        var isPresentScheduled: Bool = false
        var isClosed: Bool = false
        var decodedFrames: UInt64 = 0
    }

    init(
        streamID: UInt16,
        prefer10BitOutput: Bool,
        onPresentReady: @escaping @Sendable () -> Void,
        onNeedsKeyframe: @escaping @Sendable (UInt16) -> Void
    ) {
        self.streamID = streamID
        self.decoder = TDHardwareVideoDecoder(prefer10BitOutput: prefer10BitOutput)
        self.decodeQueue = DispatchQueue(
            label: "com.thunderdisplay.decode.stream.\(streamID)",
            qos: .userInteractive
        )
        self.onPresentReady = onPresentReady
        self.onNeedsKeyframe = onNeedsKeyframe
    }

    func enqueueFormat(_ packet: TDPacket) {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            let closed = self.mailboxLock.withLock { $0.isClosed }
            guard !closed else { return }
            do {
                let payload = try TDVideoFormatPayload.deserialize(from: packet.payload)
                try self.decoder.updateFormat(from: payload)
            } catch {
                self.onNeedsKeyframe(self.streamID)
            }
        }
    }

    func enqueueFrame(_ packet: TDPacket) {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            let closed = self.mailboxLock.withLock { $0.isClosed }
            guard !closed else { return }
            do {
                guard let pixelBuffer = try self.decoder.decode(packet: packet) else {
                    return
                }
                let boxed = SendablePixelBuffer(value: pixelBuffer)
                let shouldSchedule: Bool = self.mailboxLock.withLock { st in
                    guard !st.isClosed else { return false }
                    st.latestPixelBuffer = boxed
                    st.decodedFrames += 1
                    if !st.isPresentScheduled {
                        st.isPresentScheduled = true
                        return true
                    }
                    return false
                }
                if shouldSchedule {
                    self.onPresentReady()
                }
            } catch TDVideoCodecError.missingFormatDescription {
                self.onNeedsKeyframe(self.streamID)
            } catch {
                self.decoder.reset()
                self.onNeedsKeyframe(self.streamID)
            }
        }
    }

    func enqueueLosslessTileFrame(_ packet: TDPacket) {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            let closed = self.mailboxLock.withLock { $0.isClosed }
            guard !closed else { return }
            do {
                let assembled = try self.losslessAssembler.assemble(packet: packet)
                let boxed = SendablePixelBuffer(value: assembled.pixelBuffer)
                let shouldSchedule: Bool = self.mailboxLock.withLock { st in
                    guard !st.isClosed else { return false }
                    st.latestPixelBuffer = boxed
                    st.decodedFrames += 1
                    if !st.isPresentScheduled {
                        st.isPresentScheduled = true
                        return true
                    }
                    return false
                }
                if shouldSchedule {
                    self.onPresentReady()
                }
            } catch {
                self.losslessAssembler.reset()
                self.onNeedsKeyframe(self.streamID)
            }
        }
    }

    func takeLatestPixelBuffer() -> CVPixelBuffer? {
        let boxed = mailboxLock.withLock { st -> SendablePixelBuffer? in
            st.isPresentScheduled = false
            return st.latestPixelBuffer
        }
        return boxed?.value
    }

    func close() {
        mailboxLock.withLock { st in
            st.isClosed = true
            st.latestPixelBuffer = nil
            st.isPresentScheduled = false
        }
        decodeQueue.async { [weak self] in
            self?.decoder.invalidate()
            self?.losslessAssembler.reset()
        }
    }
}

/// Custom container view that hides the local macOS cursor whenever fullscreen overlay is active.
@MainActor
private final class TDCursorHidingView: NSView {
    var hidesLocalCursor: Bool = false {
        didSet {
            window?.invalidateCursorRects(for: self)
        }
    }

    static let transparentCursor: NSCursor = {
        let img = NSImage(size: NSSize(width: 1, height: 1))
        img.lockFocus()
        NSColor.clear.set()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        img.unlockFocus()
        return NSCursor(image: img, hotSpot: .zero)
    }()

    override func resetCursorRects() {
        super.resetCursorRects()
        if hidesLocalCursor {
            addCursorRect(bounds, cursor: Self.transparentCursor)
        } else {
            addCursorRect(bounds, cursor: .arrow)
        }
    }
}

/// Click-through topmost GPU CALayer cursor overlay that renders the Host Mac's cursor
/// directly above CAMetalLayer with <0.1ms position updates and zero dependency on Display Hub HID hardware.
@MainActor
private final class TDRemoteCursorOverlayView: NSView {
    private let cursorLayer = CALayer()
    private var lastAppliedSeed: UInt32? = nil

    init(frame: NSRect, backingScale: CGFloat) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]

        let size = TDRemoteCursorSprite.canvasPoints
        cursorLayer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        cursorLayer.anchorPoint = TDRemoteCursorSprite.layerAnchorPoint
        cursorLayer.contentsScale = max(2.0, backingScale)
        cursorLayer.contents = TDRemoteCursorSprite.makeArrowCursorImage(scale: max(2.0, backingScale))
        cursorLayer.zPosition = 10_000
        cursorLayer.isHidden = true
        cursorLayer.actions = [
            "position": NSNull(),
            "hidden": NSNull(),
            "bounds": NSNull(),
            "anchorPoint": NSNull(),
            "contents": NSNull(),
            "contentsScale": NSNull()
        ]
        layer?.addSublayer(cursorLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func update(visible: Bool, normalizedX: Double, normalizedY: Double, appearance: TDRemoteCursorAppearance?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if visible {
            if let appearance, appearance.seed != lastAppliedSeed {
                cursorLayer.bounds = CGRect(x: 0, y: 0, width: appearance.pointWidth, height: appearance.pointHeight)
                cursorLayer.anchorPoint = appearance.layerAnchorPoint
                cursorLayer.contentsScale = appearance.contentsScale
                cursorLayer.contents = appearance.cgImage
                lastAppliedSeed = appearance.seed
            }
            let cx = min(1.0, max(0.0, normalizedX))
            let cy = min(1.0, max(0.0, normalizedY))
            let px = CGFloat(cx) * bounds.width
            // normalizedY is top-down (CGDisplayBounds); NSView / CALayer is bottom-up.
            let py = CGFloat(1.0 - cy) * bounds.height
            cursorLayer.position = CGPoint(x: px, y: py)
            cursorLayer.isHidden = false
        } else {
            cursorLayer.isHidden = true
        }
        CATransaction.commit()
    }
}

/// Borderless fullscreen (or windowed preview) zero-copy IOSurface renderer backed by `VTDecompressionSession`.
/// `enqueueVideoFormat` and `enqueueVideoFrame` are nonisolated and safe to call directly from background queues.
@MainActor
public final class TDDisplayRenderWindow {
    public let streamID: UInt16
    public let targetDisplayID: CGDirectDisplayID?
    public let isFullscreenOverlay: Bool

    private let window: NSWindow
    private let containerView: TDCursorHidingView
    private let metalView: TDMetalSurfaceView?
    private let videoLayer: CALayer
    private let statusLabel: NSTextField
    private let hudContainer: NSView
    private let hudLabel: NSTextField
    private let cursorOverlayView: TDRemoteCursorOverlayView
    private var retainedPixelBuffer: CVPixelBuffer?
    private var hasReceivedFirstFrame = false

    // Accessed from background network/encoder queues via nonisolated methods.
    private nonisolated(unsafe) var mailbox: TDDecodeMailbox!
    private nonisolated(unsafe) var keyframeCallback: (@Sendable (UInt16) -> Void)?

    public init(
        streamID: UInt16,
        title: String,
        targetScreen: NSScreen?,
        fullscreenOverlay: Bool,
        useMetalEDR: Bool = true,
        onNeedsKeyframe: (@Sendable (UInt16) -> Void)? = nil
    ) {
        self.streamID = streamID
        self.isFullscreenOverlay = fullscreenOverlay
        self.keyframeCallback = onNeedsKeyframe
        if let targetScreen,
           let num = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            self.targetDisplayID = CGDirectDisplayID(num.uint32Value)
        } else {
            self.targetDisplayID = nil
        }

        let contentRect: NSRect
        let styleMask: NSWindow.StyleMask
        if fullscreenOverlay, let screen = targetScreen {
            contentRect = screen.frame
            styleMask = [.borderless]
        } else {
            contentRect = NSRect(x: 120 + Int(streamID) * 40, y: 120 + Int(streamID) * 40, width: 1280, height: 720)
            styleMask = [.titled, .closable, .resizable, .miniaturizable]
        }

        let win = NSWindow(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.backgroundColor = .black
        win.colorSpace = .displayP3
        win.isOpaque = true
        win.hasShadow = !fullscreenOverlay
        win.isReleasedWhenClosed = false

        if fullscreenOverlay, let screen = targetScreen {
            win.setFrame(screen.frame, display: true)
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        }

        let containerView = TDCursorHidingView(frame: NSRect(origin: .zero, size: contentRect.size))
        containerView.hidesLocalCursor = fullscreenOverlay
        containerView.wantsLayer = true
        containerView.autoresizingMask = [.width, .height]

        let layer = CALayer()
        layer.frame = containerView.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = CGColor.black
        layer.isOpaque = true
        layer.drawsAsynchronously = true
        layer.actions = [
            "contents": NSNull(),
            "bounds": NSNull(),
            "position": NSNull()
        ]
        containerView.layer?.addSublayer(layer)

        let createdMetalView: TDMetalSurfaceView?
        if useMetalEDR, let mv = TDMetalSurfaceView(frame: containerView.bounds, edrEnabled: true) {
            mv.autoresizingMask = [.width, .height]
            containerView.addSubview(mv)
            createdMetalView = mv
        } else {
            createdMetalView = nil
        }

        let label = NSTextField(labelWithString: "ThunderDisplay #\(streamID + 1) — Waiting for Host stream...\n(Toggle Overlay: ⌘+⌥+⇧+Esc  |  HUD: ⌘+⌥+⇧+H)")
        label.alignment = .center
        label.textColor = NSColor(white: 0.78, alpha: 1.0)
        label.font = NSFont.monospacedSystemFont(ofSize: 16, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(label)

        // Compact translucent top-right HUD badge (toggleable with Cmd+Opt+Shift+H)
        let hudBox = NSView()
        hudBox.wantsLayer = true
        hudBox.layer?.backgroundColor = NSColor(white: 0.05, alpha: 0.72).cgColor
        hudBox.layer?.cornerRadius = 8
        hudBox.layer?.borderWidth = 0.5
        hudBox.layer?.borderColor = NSColor(white: 1.0, alpha: 0.2).cgColor
        hudBox.translatesAutoresizingMaskIntoConstraints = false
        hudBox.isHidden = true

        let hudText = NSTextField(labelWithString: "⚡ TD #\(streamID + 1) 연결 중...")
        hudText.textColor = NSColor(red: 0.45, green: 0.96, blue: 0.58, alpha: 1.0)
        hudText.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        hudText.translatesAutoresizingMaskIntoConstraints = false
        hudBox.addSubview(hudText)
        containerView.addSubview(hudBox)

        // Topmost GPU-composited cursor overlay (always above CAMetalLayer & HUD)
        let cursorOverlay = TDRemoteCursorOverlayView(
            frame: containerView.bounds,
            backingScale: targetScreen?.backingScaleFactor ?? 2.0
        )
        containerView.addSubview(cursorOverlay)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: containerView.centerYAnchor),
            hudBox.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 14),
            hudBox.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -14),
            hudText.topAnchor.constraint(equalTo: hudBox.topAnchor, constant: 5),
            hudText.bottomAnchor.constraint(equalTo: hudBox.bottomAnchor, constant: -5),
            hudText.leadingAnchor.constraint(equalTo: hudBox.leadingAnchor, constant: 10),
            hudText.trailingAnchor.constraint(equalTo: hudBox.trailingAnchor, constant: -10)
        ])

        win.contentView = containerView
        self.window = win
        self.containerView = containerView
        self.metalView = createdMetalView
        self.videoLayer = layer
        self.statusLabel = label
        self.hudContainer = hudBox
        self.hudLabel = hudText
        self.cursorOverlayView = cursorOverlay

        self.mailbox = TDDecodeMailbox(
            streamID: streamID,
            prefer10BitOutput: createdMetalView != nil,
            onPresentReady: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    self?.presentLatestSurface()
                }
            },
            onNeedsKeyframe: { [weak self] sid in
                self?.keyframeCallback?(sid)
            }
        )
    }

    public func setOnNeedsKeyframe(_ callback: (@Sendable (UInt16) -> Void)?) {
        self.keyframeCallback = callback
    }

    public func setHUDVisible(_ visible: Bool) {
        hudContainer.isHidden = !visible
    }

    public func updateHUDText(_ text: String) {
        hudLabel.stringValue = text
    }

    /// Updates the GPU-composited cursor overlay layer with zero Metal redraw and zero CoreAnimation lag.
    public func updateRemoteCursor(
        visible: Bool,
        normalizedX: Double,
        normalizedY: Double,
        appearance: TDRemoteCursorAppearance? = nil
    ) {
        cursorOverlayView.update(
            visible: visible,
            normalizedX: normalizedX,
            normalizedY: normalizedY,
            appearance: appearance
        )
    }

    public func show() {
        window.orderFrontRegardless()
        if isFullscreenOverlay {
            setCursorHidden(true)
        }
    }

    public func hide() {
        setCursorHidden(false)
        Self.applyGlobalCursorVisibility(true)
        window.orderOut(nil)
    }

    public func close() {
        setCursorHidden(false)
        Self.applyGlobalCursorVisibility(true)
        mailbox.close()
        retainedPixelBuffer = nil
        videoLayer.contents = nil
        window.orderOut(nil)
        window.close()
    }

    /// Updates this window's cursor rect without touching macOS's process-global refcounted CGDisplayHideCursor.
    public func setCursorHidden(_ hidden: Bool) {
        containerView.hidesLocalCursor = hidden
        window.invalidateCursorRects(for: containerView)
    }

    /// Immediately switches the active macOS cursor image on MainActor without waiting for a mouse-move event.
    public static func applyGlobalCursorVisibility(_ visible: Bool) {
        if visible {
            NSCursor.setHiddenUntilMouseMoves(false)
            NSCursor.arrow.set()
        } else {
            TDCursorHidingView.transparentCursor.set()
        }
    }

    /// Safe to invoke directly on any background queue (no MainActor hop!).
    public nonisolated func enqueueVideoFormat(_ packet: TDPacket) {
        mailbox.enqueueFormat(packet)
    }

    /// Safe to invoke directly on any background queue (no MainActor hop!).
    public nonisolated func enqueueVideoFrame(_ packet: TDPacket) {
        mailbox.enqueueFrame(packet)
    }

    /// Safe to invoke directly on any background queue (bit-exact LZ4 lossless tile frame!).
    public nonisolated func enqueueLosslessTileFrame(_ packet: TDPacket) {
        mailbox.enqueueLosslessTileFrame(packet)
    }

    private func presentLatestSurface() {
        guard let pixelBuffer = mailbox.takeLatestPixelBuffer() else { return }
        retainedPixelBuffer = pixelBuffer

        var rendered = false
        if let metalView {
            rendered = metalView.render(pixelBuffer: pixelBuffer)
        }
        if !rendered, let surfaceRef = CVPixelBufferGetIOSurface(pixelBuffer) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.contents = surfaceRef.takeUnretainedValue()
            CATransaction.commit()
        }

        if !hasReceivedFirstFrame {
            hasReceivedFirstFrame = true
            statusLabel.isHidden = true
        }
    }
}
