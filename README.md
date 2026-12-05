<p align="center">
  <img src="docs/assets/app-icon.png" width="112" height="112" alt="ThunderDisplay App Icon" />
</p>

# ⚡ ThunderDisplay

**Turn a spare Mac into a multi-monitor 40Gbps Thunderbolt Display Hub — bypass Apple Silicon external display limits and run 5–6+ monitors as a single native macOS desktop.**

[한국어 문서 (Korean)](README.ko.md) · [Full Changelog (v0.0.1 → v0.4.7)](CHANGELOG.md)

![CI](https://github.com/sapiens77/ThunderDisplay/actions/workflows/ci.yml/badge.svg)
![Platform](https://img.shields.io/badge/platform-macOS%2015%2B%20(Apple%20Silicon)-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6.0-orange?logo=swift)
![License](https://img.shields.io/badge/license-MIT-blue)
![Version](https://img.shields.io/badge/version-0.4.7-brightgreen)

---

## Real-World Setup (2× Apple M4 Mac mini · 40Gbps Thunderbolt Bridge)

| Multi-Monitor Desk Setup (Dual Mac mini M4) | Extended Display Close-Up (`HEVC 4:4:4` Razor-Sharp Text) |
| :---: | :---: |
| ![ThunderDisplay Multi-Monitor Desk Setup](docs/assets/desk-setup.jpg) | ![ThunderDisplay Extended Display HEVC 4:4:4](docs/assets/extended-display-444.jpg) |
| *Host Mac mini M4 + Display Hub Mac mini M4 stacked under the ultrawide, driving extended native macOS monitors over a single 40Gbps Thunderbolt cable* | *Zero chroma subsampling blur on the extended Display Hub monitor — crisp small CJK & code typography with ~0.5ms hardware cursor relay* |

---

## Why ThunderDisplay?

Apple Silicon Mac minis (M4 / M4 Pro) are limited to **3 physical external displays** — and once you plug in an external SSD and a second Mac, your ports are full.

**ThunderDisplay** uses macOS's `CGVirtualDisplay` + `ScreenCaptureKit` + Apple Silicon `VideoToolbox` (**HEVC 4:4:4 & 10-bit 4:4:4**) + Zero-Copy `IOSurface` rendering over **Thunderbolt Bridge (40 Gb/s)** to turn a second Mac into a **1:N multi-monitor display hub**:

```text
[Host Mac (Primary)] ──────── 40Gbps Thunderbolt Bridge ──────── [Display Hub Mac (Secondary)]
 ├─ HDMI    : Physical Monitor #1                                 ├─ TB #1 : Thunderbolt Link
 ├─ TB #1   : Physical Monitor #2                                 ├─ TB #2 : Physical Monitor #3 ◀─ Virtual #3
 ├─ TB #2   : External NVMe SSD                                   ├─ TB #3 : Physical Monitor #4 ◀─ Virtual #4
 ├─ TB #3   : Thunderbolt Bridge (10.99.40.1) ──────────────────▶ └─ HDMI  : Physical Monitor #5 ◀─ Virtual #5
 └─ Software: Auto-spawns Virtual Displays #3, #4, #5
              (Single unified macOS desktop — use your primary mouse & keyboard across all 5 displays!)
```

### Key Features
- **1:N Automatic Multi-Monitor Hub**: Plug 1, 2, or 3 physical monitors into your Display Hub Mac — ThunderDisplay automatically reports their exact resolutions, HiDPI scaling, and refresh rates, and spawns matching virtual displays on the Host Mac.
- **Razor-Sharp Text (`HEVC 4:4:4` & `10-bit 4:4:4`)**: Captures `32BGRA` straight into Apple Silicon's hardware `HEVC Main 4:4:4` encoder with zero chroma subsampling blur.
- **Dedicated Per-Display TCP Channels**: Each extended monitor streams over its own dedicated low-latency TCP socket (`TCP_NODELAY`, `interactiveVideo` QoS), eliminating Head-of-Line blocking even across multiple 4K displays.
- **Zero-Copy `IOSurface` Rendering (~1ms Decode)**: Replaces `AVSampleBufferDisplayLayer` playback buffering with direct `VTDecompressionSession` synchronous hardware decoding into an `IOSurface`-backed `CALayer` (Latest-Frame-Wins Mailbox).
- **Hot-Plug & Auto-Reconnect**: Plugging a new monitor into the Display Hub Mac automatically expands the Host Mac's desktop within 1 second. Survives sleep/wake and cable reconnects.
- **Clean Dual-Mode App (`~1.6 MB`)**: Single native Swift app runs as both **Host Mac (Sender)** and **Display Hub (Receiver)**, with local cursor hiding on the Display Hub and a toggleable mini stats HUD.
- **Display P3 Wide Color Gamut**: Native Display P3 primaries for virtual displays, capture, VideoToolbox colorimetry, and rendering window.
- **Lossless System Audio Streaming (48kHz Stereo PCM)**: Optional ultra-low-latency system audio forwarding from Host Mac to Display Hub Mac speakers via `ScreenCaptureKit` + `AVAudioEngine`.
- **Portrait / Pivot Monitor Support**: Automatically detects rotated vertical monitors (`CGDisplayRotation`) and aligns physical dimensions 1:1.
- **100% Mathematical Bit-Exact Lossless Mode (`LZ4` Tile Diff)**: Optional 64×64 tile-diff engine using Apple's `Compression` framework (`COMPRESSION_LZ4`) — **0-bit pixel error** and ~1.48ms diff round-trip over 40Gbps Thunderbolt Bridge.
- **~0.5ms Hardware Cursor Relay**: Decouples the mouse cursor from video capture (`showsCursor = false`) and streams 12-byte normalized coordinates at 240Hz directly to the Display Hub Mac's native OS hardware cursor — cutting perceived mouse lag from ~35ms to **~0.5ms**.
- **10-bit Metal EDR / HDR Pipeline**: Zero-Copy `CVMetalTextureCache` + immediate scanout `CAMetalLayer` (`.rgba16Float`, `wantsExtendedDynamicRangeContent = true`, `displaySyncEnabled = false`, Display P3) paired with native 10-bit `ARGB2101010LEPacked` hardware decoding.
- **Launch at Login (`SMAppService`) & Auto-Connect**: Power on both Macs for hands-free multi-monitor setup.

---

## Real-World Benchmarks (Apple M4 ↔ Apple M4 over Thunderbolt 4 Bridge)

| Metric | Wi-Fi + VPN | ⚡ Thunderbolt Bridge (40 Gb/s) |
|---|---:|---:|
| Ping RTT (avg / min) | 32.6 ms / 6.9 ms | **0.44 ms / 0.36 ms** |
| Network Jitter (stddev) | 20.1 ms | **0.06 ms** |
| Hardware Decode (`HEVC 10-bit 4:4:4` → `IOSurface`) | — | **1.07 ms / frame** |
| Hardware Decode (`HEVC 4:2:0` → `IOSurface`) | — | **0.96 ms / frame** |
| Bit-Exact Lossless Tile Diff (`1280×720` LZ4, 0-bit error) | — | **1.48 ms** (99.7% reduction on 1-tile update) |
| Recommended Bitrate | 25–40 Mbps | **150–250 Mbps** |

---

## Quick Start

### Requirements
- Two Macs running **macOS 15+** (Apple Silicon recommended)
- A **Thunderbolt 3 / 4 / 5 or USB4 (40 Gb/s)** cable connected between the **rear** Thunderbolt ports of both Macs *(front USB-C ports on Mac mini M4 are USB 3 only and do not support Thunderbolt Bridge)*

### 1. Download Pre-Built App or Build from Source

**Option A — Download from [GitHub Releases](https://github.com/sapiens77/ThunderDisplay/releases/latest):**
1. Download `ThunderDisplay-vX.Y.Z-arm64.zip` and unzip `ThunderDisplay.app`.
2. Since the public zip is ad-hoc signed (not notarized), remove the quarantine attribute once:
   ```bash
   xattr -cr ThunderDisplay.app
   ```
3. Copy `ThunderDisplay.app` to both Macs.

**Option B — Build locally (recommended for persistent macOS Screen Recording permissions):**
```bash
git clone https://github.com/sapiens77/ThunderDisplay.git
cd ThunderDisplay
./scripts/build_app.sh
```
The signed app bundle is created at `dist/ThunderDisplay.app`. Copy the same `ThunderDisplay.app` to both Macs.

> **Tip (Persistent Screen Recording Permission):** `build_app.sh` automatically signs using your keychain's `Apple Development` or `Developer ID Application` certificate if available, so macOS Screen Recording permission stays intact across rebuilds.

### 2. Configure Thunderbolt Bridge (One-Time)
On both Macs, open **System Settings → Network → Thunderbolt Bridge**:
- **Host Mac**: Manual IP `10.99.40.1`, Subnet Mask `255.255.255.0` (or use link-local `169.254.x.x`)
- **Display Hub Mac**: Manual IP `10.99.40.2`, Subnet Mask `255.255.255.0`

### 3. Run & Connect
1. **On Host Mac**:
   - Launch `ThunderDisplay.app` → select **Host Mac (Sender)**
   - Grant **Screen & System Audio Recording** permission when prompted
   - Click **Host 서버 시작 (Start Host)** (default `HEVC 4:4:4`, `150 Mbps`, `60 fps`)
2. **On Display Hub Mac**:
   - Launch `ThunderDisplay.app` → select **Display Hub (Receiver)**
   - Enter the Host's Thunderbolt Bridge IP (`10.99.40.1`) or click the Bonjour peer → **Connect**
   - Arrange your displays in **Host Mac → System Settings → Displays**!

### CLI Automation (Optional)
```bash
# Start Host automatically
open -n ThunderDisplay.app --args --mode host --port 59100 --auto-start

# Start Display Hub and connect over Thunderbolt Bridge
open -n ThunderDisplay.app --args --mode client --host 10.99.40.1 --port 59100 --auto-start
```

---

## Keyboard Shortcuts (Display Hub Mac)

| Shortcut | Action |
|---|---|
| `⌘ + ⌥ + ⇧ + Esc` | Toggle fullscreen overlay visibility (access Display Hub Mac locally) |
| `⌘ + ⌥ + ⇧ + H` | Toggle compact live performance HUD (FPS, Mbps, RTT) |

---

## Troubleshooting

- **Mouse moves onto the Display Hub screen, but clicking does nothing?**
  Disable **Universal Control** on the Host Mac: **System Settings → Displays → Advanced... → turn OFF "Allow your pointer and keyboard to move between any nearby Mac or iPad."** Otherwise macOS intercepts the cursor at the screen edge and hands it to the secondary Mac instead of your virtual display.
- **Thunderbolt Bridge shows `inactive`?**
  Make sure you are using a certified Thunderbolt/USB4 cable (with the ⚡ icon) plugged into the **rear** Thunderbolt ports on both Macs, and replug once after wake if needed.

---

## Roadmap
- [x] `v0.2.x`: `CGVirtualDisplay` 1:N hub, `HEVC 4:4:4` & `10-bit 4:4:4`, dedicated TCP streams, hot-plug, auto-reconnect, local cursor hiding, mini HUD
- [x] `v0.3.x`: Launch at Login (`SMAppService`), Display P3 wide color gamut, optional System Audio streaming (`ScreenCaptureKit` → `AVAudioEngine`), portrait/pivot display rotation sync, static display initial frame guarantee
- [x] `v0.4.0`: **10-bit Metal EDR/HDR (`CAMetalLayer` + `CVMetalTextureCache`)** & **100% Bit-Exact Mathematical Lossless `LZ4` Tile Diff Engine**
- [ ] `v0.5.0`: Multi-Hub (`1:N` Display Hub Macs for 6–9+ display walls), Homebrew Cask & `.dmg` installer

---

## License

MIT License — see [LICENSE](LICENSE).
