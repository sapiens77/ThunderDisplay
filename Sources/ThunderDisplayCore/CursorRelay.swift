import Foundation
import AppKit
import CoreGraphics
import os

/// High-frequency (240Hz + event-driven) cursor tracker on the Host Mac.
/// Computes normalized coordinates inside any active virtual display and immediately emits
/// 12-byte `.cursorState` packets so the Display Hub Mac moves its native hardware cursor in ~0.5ms.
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
        }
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

/// Centralized, process-wide hardware cursor coordinator on the Display Hub Mac.
/// Owns the single macOS hardware cursor across 1..N attached physical monitors so multi-monitor
/// windows never fight over global cursor hide refcounts or race on MainActor corner warps.
public final class TDRemoteCursorCoordinator: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let warpCursor: @Sendable (CGPoint) -> Void
    private let boundsForDisplay: @Sendable (CGDirectDisplayID) -> CGRect
    private let onVisibilityChange: @Sendable (Bool) -> Void

    private struct State: Sendable {
        var displayMap: [UInt16: CGDirectDisplayID] = [:]
        var activeStreamID: UInt16? = nil
        var isVisible: Bool = false
    }

    public init(
        warpCursor: @escaping @Sendable (CGPoint) -> Void = { point in
            CGWarpMouseCursorPosition(point)
        },
        boundsForDisplay: @escaping @Sendable (CGDirectDisplayID) -> CGRect = { displayID in
            CGDisplayBounds(displayID)
        },
        onVisibilityChange: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.warpCursor = warpCursor
        self.boundsForDisplay = boundsForDisplay
        self.onVisibilityChange = onVisibilityChange
    }

    /// Current atomic visibility state (safe to re-check on MainActor to drop stale async transitions).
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

    /// Resets active cursor ownership (e.g. on disconnect or window rebuild).
    public func reset() {
        let shouldNotifyHide = lock.withLock { st -> Bool in
            let wasVisible = st.isVisible
            st.activeStreamID = nil
            st.isVisible = false
            return wasVisible
        }
        if shouldNotifyHide {
            onVisibilityChange(false)
        }
    }

    /// Parks the OS cursor at the 1px bottom-right corner of the primary Display Hub monitor
    /// when no virtual display currently holds the Host cursor.
    public func parkAtCornerIfHidden() {
        let targetDisplay: CGDirectDisplayID? = lock.withLock { st in
            guard !st.isVisible else { return nil }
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

    /// Zero-hop ~0.05ms cursor update called directly on the network receive queue.
    public func apply(streamID: UInt16, state: TDCursorStatePayload) {
        if state.visible {
            let result = lock.withLock { st -> (CGDirectDisplayID?, Bool) in
                guard let displayID = st.displayMap[streamID] else { return (nil, false) }
                let becameVisible = !st.isVisible
                st.activeStreamID = streamID
                st.isVisible = true
                return (displayID, becameVisible)
            }
            guard let displayID = result.0 else { return }
            let bounds = boundsForDisplay(displayID)
            guard bounds.width > 1, bounds.height > 1 else { return }

            let clampedX = min(1.0, max(0.0, state.normalizedX))
            let clampedY = min(1.0, max(0.0, state.normalizedY))
            let tx = min(bounds.maxX - 1.0, bounds.minX + clampedX * bounds.width)
            let ty = min(bounds.maxY - 1.0, bounds.minY + clampedY * bounds.height)
            warpCursor(CGPoint(x: tx, y: ty))

            if result.1 {
                onVisibilityChange(true)
            }
        } else {
            // Ignore stale hide packets from a previous monitor if cursor already moved to another monitor!
            let parkDisplay = lock.withLock { st -> CGDirectDisplayID? in
                guard st.activeStreamID == streamID || (st.activeStreamID == nil && st.isVisible) else {
                    return nil
                }
                st.activeStreamID = nil
                st.isVisible = false
                return st.displayMap[streamID] ?? st.displayMap.values.first
            }
            guard let displayID = parkDisplay else { return }
            let bounds = boundsForDisplay(displayID)
            if bounds.width > 1, bounds.height > 1 {
                warpCursor(CGPoint(x: bounds.maxX - 1.0, y: bounds.maxY - 1.0))
            }
            onVisibilityChange(false)
        }
    }
}
