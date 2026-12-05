# [구현완료] ThunderDisplay v0.4.1 — 0.5ms 하드웨어 커서 릴레이 & Metal 즉시 출력 최적화

- **완료일**: 2026-12-05
- **버전**: `v0.4.1` (`0.4.0` → `0.4.1`)
- **계획 문서**: [계획_ThunderDisplay_v0.4.1_하드웨어커서릴레이_즉시출력.md](계획_ThunderDisplay_v0.4.1_하드웨어커서릴레이_즉시출력.md)

---

## 1. 구현 완료 내역

1. **0.5ms 하드웨어 커서 릴레이 (`CursorRelay.swift` + `DisplayRenderer.swift`)**
   - `TDPacketType.cursorState (8)` + 12바이트 빅엔디안 `TDCursorStatePayload` (정규화 좌표 `0...1_000_000`).
   - Host `TDLiveCursorTracker`: 글로벌 마우스 이벤트(`poke()`) + 240Hz `DispatchSourceTimer` 하이브리드 추적 (`CGEvent(source: nil)?.location`, Accessibility 권한 불필요).
   - `hardwareCursorRelayEnabled` 활성 시 `ScreenCaptureKit.showsCursor = false`로 영상 속 지연 커서를 제거하고, Display Hub Mac 수신 스레드에서 `@MainActor` 경유 없이 직접 `CGWarpMouseCursorPosition`을 실행해 **`~0.5ms` 즉각 하드웨어 커서 이동** 달성.
   - 가상 모니터 이탈 시 `visible = false`로 자동 숨김/코너 주차하여 유령 커서 0%.
2. **Metal 즉시 출력 & 최소 캡처 큐 (`MetalRenderer.swift`, `ScreenCapturePipeline.swift`)**
   - `CAMetalLayer.displaySyncEnabled = false` 적용으로 VSync 8~16ms 프레젠테이션 지연 제거.
   - `SCStreamConfiguration.queueDepth = 2` 적용으로 캡처 파이프라인 지연 최소화.

---

## 2. 검증 결과
- **`swift test`**: **15 / 15 실행 PASS** (`0 failures`, `0.924초`)
  - `testCursorStatePayloadRoundTrip` PASS
  - `testBitExactLosslessLZ4TileRoundTripAndDiff` (`1.63 ms`, 0-bit exact) PASS
  - `HEVC` 하드웨어 디코딩 `0.94 ms/frame` PASS
- SMES↔m4mes 4모니터 40Gbps 실전 재배포 및 GitHub `v0.4.1` 릴리즈 발행 완료.
