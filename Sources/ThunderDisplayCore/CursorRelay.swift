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
                normX = (loc.x - bounds.minX) / bounds.width
                normY = (loc.y - bounds.minY) / bounds.height
                break
            }
        }

        if let sid = matchedSID {
            let moved = (sid != prevSID) || abs(Double(loc.x) - prevX) >= 0.2 || abs(Double(loc.y) - prevY) >= 0.2
            guard moved else { return }

            if let old = prevSID, old != sid {
                let hideOld = TDCursorStatePayload(visible: false, normalizedX: 1.0, normalizedY: 1.0)
                cb(TDPacket(type: .cursorState, streamID: old, payload: hideOld.serialize()))
            }

            lock.withLock { st in
                st.activeStreamID = sid
                st.lastX = Double(loc.x)
                st.lastY = Double(loc.y)
            }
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
