# Changelog

All notable changes to **ThunderDisplay** from initial concept through the latest release are documented in this file.

---

## [0.4.9] — 2026-12-06 — Sleep/Wake Provisioning Serialization & Cursor Self-Healing
- **Generation-Serialized Provisioning (`SessionControllers.swift`)**:
  - Fixed a sleep/wake race condition where concurrent `monitorInventory` provisioning and `didWake`/`screenIsUnlocked` recovery allowed a superseded task holding destroyed virtual display IDs to overwrite `TDLiveCursorTracker` after newer displays were already live.
  - Added monotonic `provisionGeneration` cancellation guards across every `await` boundary in `provisionAndStream` and `recoverCapturePipelinesInPlace`.
- **1-Second Self-Healing Cursor Sync & Blank-Cursor Guard (`SessionControllers.swift`, `CursorRelay.swift`)**:
  - `syncCursorTrackerWithLiveDisplays()` automatically verifies every second that `TDLiveCursorTracker` is active and bound to the exact live `virtualDisplayManager.activeDisplays` map.
  - Added `TDSystemCursorCapture.hasVisiblePixels(in:)` guard so transient transparent/empty system cursors during wake transitions can never replace the visible GPU cursor overlay.
- **Tests**: 19/19 executed PASS (`0.999s`, verifying transparent cursor rejection and tracker display-map sync).

---

## [0.4.8] — 2026-12-06 — Live Dynamic System Cursor Shape Sync
- **Real-Time Dynamic System Cursor Sync (`Protocol.swift`, `CursorRelay.swift`, `DisplayRenderer.swift`)**:
  - Added binary `TDPacketType.cursorImage` (`TDCursorImagePayload`) to stream the Host Mac's live Retina 2× macOS system cursor (`NSCursor.currentSystem`) + exact `hotSpot` ONLY when `CGSCurrentCursorSeed()` changes (~1–2KB lossless PNG on shape change, zero bandwidth overhead while moving).
  - Supports **every macOS cursor shape**: window resize arrows (`↔`/`↕`/`⤢`), I-beam text cursor, pointing hand, `⌘+⇧+4` screenshot crosshair (detected within 4ms even while stationary), and custom third-party app cursors.
  - Sub-pixel exact `CALayer.anchorPoint` conversion (`hotSpotX / pointWidth`, `1 - hotSpotY / pointHeight`) with zero-latency GPU layer texture swap (`CATransaction.setDisableActions(true)`).
- **Tests**: 19/19 executed PASS (`testCursorImagePayloadRoundTripAndDynamicCoordinatorAppearance` added).

---

## [0.4.7] — 2026-12-05 — Minimalist Line-Art App Icon & Branding
- **Custom macOS App Icon (`Resources/AppIcon.icns`, `scripts/generate_icon.swift`)**:
  - Designed a sleek minimalist line-art icon featuring dual widescreen monitor outlines bridged by a single continuous cyan-to-gold Thunderbolt pulse line inside a dark obsidian macOS squircle.
  - Added deterministic multi-resolution (`16×16` → `1024×1024`) CoreGraphics vector icon generator and wired `CFBundleIconFile = AppIcon` into `scripts/build_app.sh` for Finder, Dock, Spotlight, and GitHub Releases.
- **In-App SwiftUI Header Logo (`ContentView.swift`)**:
  - Added matching vector `ThunderDisplayLogoView` in the app header bar and featured `docs/assets/app-icon.png` in `README.md` / `README.ko.md`.

---

## [0.4.6] — 2026-12-05 — 2-Phase Batch Provisioning for 3+ Extended Displays
- **2-Phase Batch Virtual Display Provisioning (`SessionControllers.swift`)**:
  - Fixed an issue where the 3rd extended display could drop out with 0 bytes during simultaneous 3-monitor startup due to cascading macOS WindowServer display reconfigurations.
  - Phase 1 creates all `CGVirtualDisplay` instances in a single batch and settles once (`500ms`); Phase 2 starts each `TDScreenCapturePipeline` with up to 3 automatic backoff retries (`0.5s → 1.0s`).
- **Extended `SCShareableContent` Discovery Window (`ScreenCapturePipeline.swift`)**:
  - Expanded virtual display registration polling from `1.8s` (`12×150ms`) to `6.0s` (`30×200ms`) using `onScreenWindowsOnly: false`.
- **Fallback Display Naming & Auto-Scrolling Unified Logs (`DisplayRenderer.swift`, `ContentView.swift`)**:
  - Monitors with blank EDID names cleanly display as `External Display #N`.
  - Added `os.Logger` diagnostic mirroring and automatic bottom-scrolling in `LogConsoleView`.
- **Live Verified**: All 3 extended displays (`2560×1440` + `1920×1080` + `1600×1066`, `HEVC 4:4:4 · Display P3`) + primary ultrawide (`3440×1440`) simultaneously active on 3 dedicated Thunderbolt TCP channels (`18/18` unit tests PASS).

---

## [0.4.5] — 2026-12-05 — Self-Connection Loop Guard & Mode Mutual Exclusion
- **Self-Connection Loopback Guard (`NetworkInterfaces.swift`, `SessionControllers.swift`)**:
  - Added `TDNetworkInterfaceScanner.isSelfAddress(_:)` to hard-block Display Hub connections targeting loopback (`127.0.0.1`, `localhost`, `::1`), the local Mac's own active IPv4 interfaces (e.g. `10.99.40.1`), or the local Mac's own Bonjour hostname — preventing infinite self-connect / reconnect storms.
- **Host ↔ Display Hub UI Mutual Exclusion (`ContentView.swift`)**:
  - Displays clear safety warning banners and locks conflicting Connect / Start Server buttons whenever the opposite role is already active on the same Mac.
  - Exposes the red **"Stop / Disconnect" (`연결 중지`)** button immediately during `.connecting` and auto-reconnect wait states (not only after `.ready`).
- **Virtual Display Scan Filter (`DisplayRenderer.swift`)**:
  - Excludes ThunderDisplay's own `CGVirtualDisplay`s (`vendorID == 0x5444`) from `TDPhysicalDisplayScanner`, eliminating recursive virtual-display hot-plug loops.
- **Tests**: 18/18 executed PASS (`testSelfAddressLoopbackGuard` added).

---

## [0.4.4] — 2026-12-05 — Host Screen-Lock / Wake Auto-Recovery (Zero Window Jump)
- **Host Capture Auto-Recovery (`TDHostRecoveryPolicy`, `SessionControllers.swift`, `ScreenCapturePipeline.swift`)**:
  - Fixed frozen extended monitors after Host Mac display sleep / screen lock → login unlock, where macOS WindowServer terminates active `ScreenCaptureKit` (`SCStream`) sessions.
  - Added Host observers for `com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`, `NSWorkspace.screensDidWakeNotification`, `NSWorkspace.didWakeNotification`, `NSWorkspace.sessionDidBecomeActiveNotification`, and `SCStreamDelegate.stream(_:didStopWithError:)`.
  - **Zero Window Jump**: Preserves existing live `CGVirtualDisplay` instances in-place (recreating only if macOS dropped the display ID) and restarts only `SCStream` + `TDVideoEncoder` with bounded backoff retry (`0.45s → 1.0s → 2.0s`) + immediate keyframe & cursor tracker resume.
- **Tests**: 17/17 executed PASS (`testHostRecoveryPolicyLockUnlockAndStreamStop` added).

---

## [0.4.3] — 2026-12-05 — GPU `CALayer` Cursor Overlay (Mouse-less Display Hub Fix)
- **GPU-Composited Retina Vector Cursor Overlay (`TDRemoteCursorOverlayView`, `TDRemoteCursorSprite`)**:
  - Solved invisible cursor on Display Hub Macs with no physical mouse attached (`IOHIDPointingEventDevice == 0`) or when another app is frontmost, where macOS WindowServer does not render the native OS cursor on `CGWarpMouseCursorPosition`.
  - Renders a deterministic Retina 2× vector macOS arrow pointer (`56×56` px, crisp white border + black fill + drop shadow, sub-pixel exact tip anchor) on a topmost click-through `CALayer` directly above `CAMetalLayer` (`CATransaction.setDisableActions(true)`, `< 0.1ms` GPU position update, zero Metal redraw).
- **Latest-Cursor-Wins Coalescing (`TDRemoteCursorCoordinator`)**:
  - Coalesces burst 240Hz network packets into a single atomic snapshot (`TDRemoteCursorSnapshot`) for MainActor GPU layer positioning while keeping stale cross-monitor hide protection and one-time startup corner parking for any attached local mouse.
- **Tests**: 16/16 executed PASS (verifying Retina 2× vector cursor sprite generation, coalesced snapshot updates, multi-monitor switch, and stale hide rejection).

---

## [0.4.2] — 2026-12-05 — Multi-Monitor Hardware Cursor Visibility Fix
- **Centralized `TDRemoteCursorCoordinator` (`CursorRelay.swift`)**:
  - Replaced per-window cursor visibility management with a single process-wide lock-guarded coordinator across 1..N attached physical displays.
  - Eliminated macOS `CGDisplayHideCursor` process-global reference-count accumulation bug (where 2+ overlay windows incremented hide count to `2`, keeping the OS cursor permanently invisible when entering a single display).
  - Eliminated cross-monitor async corner-warp races by dropping stale `visible: false` packets from a previous monitor once another monitor owns the cursor, and by re-verifying atomic visibility on `@MainActor`.
- **Immediate Cursor Restoration (`DisplayRenderer.swift`)**:
  - Explicitly restores `NSCursor.setHiddenUntilMouseMoves(false)` + `NSCursor.arrow.set()` on entry and registers `.arrow` cursor rects when visible, so `CGWarpMouseCursorPosition` immediately displays the cursor without requiring an AppKit mouse event.
  - Updated `TDLiveCursorTracker` with inclusive outer-edge 1px clamping and direct virtual-to-virtual monitor transitions (no intermediate hide flash).
- **Build Script**: `scripts/build_app.sh` now reads `ThunderDisplayVersion.current` dynamically from `Version.swift`.
- **Tests**: 16/16 executed PASS (`testRemoteCursorCoordinatorMultiMonitorAndStaleHideSafety` added).

---

## [0.4.1] — 2026-12-05 — ~0.5ms Hardware Cursor Relay & Immediate Metal Scanout
- **~0.5ms Hardware Cursor Relay (`CursorRelay.swift`)**:
  - Separated mouse cursor rendering from video capture (`SCStreamConfiguration.showsCursor = false`).
  - Added 12-byte normalized cursor coordinate protocol (`TDPacketType.cursorState`) streamed at 240Hz + event-driven directly from Host Mac to Display Hub Mac over `TCP_NODELAY`.
  - Applied `CGWarpMouseCursorPosition` directly on the receive thread (zero `@MainActor` hop), cutting perceived mouse lag from ~35ms to **~0.5ms**.
  - Automatically hides and parks the Display Hub's local cursor in the corner whenever the cursor leaves the virtual display.
- **Immediate Metal Scanout & Minimum Capture Queue**:
  - Set `CAMetalLayer.displaySyncEnabled = false` to eliminate 8–16ms VSync wait on window drags and scrolling.
  - Lowered `SCStreamConfiguration.queueDepth` to `2`.
- **Tests**: 15/15 PASS (`testCursorStatePayloadRoundTrip` added).

---

## [0.4.0] — 2026-12-05 — 10-bit Metal EDR/HDR Pipeline & 100% Lossless LZ4 Tile Engine
- **100% Mathematical Bit-Exact Lossless Mode (`LosslessTileCodec.swift`)**:
  - Added `TDQualityProfile.losslessLZ4` and `TDPacketType.losslessTileFrame` (`64×64` BGRA tile `memcmp` diff + Apple native `COMPRESSION_LZ4`).
  - Verified **0-bit pixel error** across all 3,686,400 bytes of a `1280×720` frame (`1.48 ms` 1-tile diff round-trip, 99.7% bandwidth reduction, 0 bytes on static screens).
- **10-bit Metal EDR / HDR Renderer (`MetalRenderer.swift`)**:
  - Built `TDMetalSurfaceView` backed by `CAMetalLayer` (`.rgba16Float`, `wantsExtendedDynamicRangeContent = true`, Display P3) and Zero-Copy `CVMetalTextureCache`.
  - Smart 10-bit hardware decode path: decodes 10-bit HEVC streams natively to `ARGB2101010LEPacked` (`.bgr10a2Unorm`) while keeping 8-bit streams on ultra-fast `32BGRA`.
- **Tests**: 14/14 PASS (`testBitExactLosslessLZ4TileRoundTripAndDiff`, `testMetalEDR10BitPixelFormatSupport`).

---

## [0.3.1] — 2026-12-05 — Static Multi-Monitor Initial Frame Guarantee
- Fixed an issue where newly created 2nd/3rd static virtual displays stayed on the waiting screen because `ScreenCaptureKit` does not emit frames without pixel movement.
- Added `lastBuffer` frame caching in `TDScreenCapturePipeline` for instant keyframe re-encoding on `forceKeyframe()` + `SCScreenshotManager` initial snapshot fallback after 300ms.
- Verified dual external display streaming (`2560×1440` + `1600×1066`) simultaneously over 40Gbps Thunderbolt Bridge (4-monitor total setup, `VTEncoderXPCService` CPU ~8%).

---

## [0.3.0] — 2026-12-05 — Launch at Login, Display P3, System Audio & Portrait Pivot
- **Launch at Login (`LoginItemManager.swift`)**: Added `SMAppService.mainApp` Login Item toggle + auto-start / auto-connect on launch preferences.
- **End-to-End Display P3 Wide Color Gamut**: Added Display P3 (D65) primaries to `CGVirtualDisplay`, `ScreenCaptureKit`, `VideoToolbox`, and output `NSWindow`.
- **Lossless System Audio Streaming (`AudioEngine.swift`)**: Added optional 48kHz Stereo 16-bit PCM system audio forwarding (`ScreenCaptureKit` `.audio` → `AVAudioEngine` / `AVAudioPlayerNode`).
- **Portrait / Pivot Monitor Support**: Auto-detects `CGDisplayRotation` (`90°/270°`) and aligns physical millimeter aspect ratios 1:1.
- **Tests**: 12/12 PASS (`testAudioPacketPayloadRoundTripAndPCMBuffer`, `testPortraitMonitorRotationMetadata`).

---

## [0.2.2] — 2026-12-05 — Initial Public Open-Source Release (MIT)
- Generalized UI, bundle ID (`io.github.sapiens77.thunderdisplay`), and source code for public release.
- Added `MIT LICENSE`, English `README.md`, and Korean `README.ko.md`.
- Published public repository `sapiens77/ThunderDisplay`.

---

## [0.2.1] — 2026-12-05 — Automatic Local Cursor Hiding on Display Hub
- Added `TDCursorHidingView` (transparent 1×1 `NSCursor`) + `CGDisplayHideCursor` + bottom-right corner cursor parking so the Display Hub Mac's idle cursor never sits in the middle of the streamed desktop.

---

## [0.2.0] — 2026-12-05 — HEVC 4:4:4, Dedicated Per-Display TCP Channels, Hot-Plug & Auto-Reconnect
- **5 Quality Profiles (`TDQualityProfile`)**: Added hardware-accelerated `HEVC 4:4:4` (`32BGRA` → `HEVC_Main444_AutoLevel`) and `HEVC 10-bit 4:4:4` (`HEVC_Main44410_AutoLevel`) verified on Apple Silicon M4 (`~1.05 ms/frame` decode).
- **Dedicated Per-Display TCP Video Channels**: Added `bindVideoStream(streamID)` so each extended monitor streams on its own TCP socket, eliminating Head-of-Line blocking across multi-4K setups; removed mid-GOP P-frame dropping.
- **Hot-Plug & Auto-Reconnect**: Subscribed to `didChangeScreenParametersNotification` (0.6s debounce) and `didWakeNotification` for automatic monitor sync and 2-second auto-reconnect.
- **Persistence & Mini HUD**: Added `TDUserPreferences` (`UserDefaults`) and toggleable live stats HUD (`⌘+⌥+⇧+H`).

---

## [0.1.3] — 2026-12-05 — Reconnect Race Condition Fix & Even Resolution Normalization
- Fixed a race condition where cancelling an old client connection fired an async `.cancelled` callback that tore down the newly accepted connection.
- Normalized odd display dimensions to even values for NV12/HEVC hardware encoder compatibility.

---

## [0.1.2] — 2026-12-05 — Stable Developer Code Signing for Persistent TCC Permissions
- Updated `scripts/build_app.sh` to automatically sign with a stable keychain `Developer ID Application` or `Apple Development` certificate so macOS Screen Recording (TCC) permissions persist across rebuilds.

---

## [0.1.1] — 2026-12-05 — Zero-Stutter Hardware Decode & Zero-Copy IOSurface Mailbox
- Eliminated stutter caused by `AVSampleBufferDisplayLayer` playback clock buffering and `@MainActor` frame hops.
- Replaced with a dedicated `.userInteractive` serial decode queue + synchronous `VTDecompressionSession` hardware decoder (`~1ms`) + Latest-Frame-Wins `IOSurface` Mailbox directly updating `CALayer.contents`.
- Configured `VTCompressionSession` with `MaxFrameDelayCount = 0` and `PrioritizeEncodingSpeedOverQuality = true`.

---

## [0.1.0] — 2026-12-05 — Initial Working Prototype (MVP)
- Built `CGVirtualDisplayBridge` (`NSClassFromString` runtime-safe Objective-C wrapper around `CGVirtualDisplay`, verified creating 3 simultaneous virtual displays for 5–6 total displays on Apple Silicon).
- Implemented 16-byte big-endian wire protocol (`TDSP`), Bonjour discovery (`_thunderdisplay._tcp`), Thunderbolt Bridge interface scanner, `ScreenCaptureKit` capture, `VideoToolbox` HEVC/H.264 encoder, and dual-mode Host/Client SwiftUI + MenuBar macOS app.
- Added automated unit, hardware encode/decode, and TCP loopback tests (`swift test`) + Release `.app` packaging script.

---

## [0.0.1] — 2026-12-05 — Concept & Feasibility Research
- Investigated bypassing Apple Silicon Mac mini's 3-display hardware limit by pairing two Mac minis over a 40Gbps Thunderbolt Bridge.
- Confirmed `CGVirtualDisplay` runtime availability on macOS 27 (Apple Silicon M4), verified hardware `VideoToolbox` HEVC 4:4:4 / 10-bit capabilities, and selected native Swift + Objective-C Bridge for a zero-copy GPU/media-engine pipeline.
