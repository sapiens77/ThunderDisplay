# [계획서] ThunderDisplay v0.4.1 — 0.5ms 하드웨어 커서 릴레이 & Metal 즉시 출력 최적화

- **작성일**: 2026-12-05
- **대상 버전**: `0.4.1` (`0.4.0` → `0.4.1`)
- **목표**: 마우스 체감 딜레이를 영상 파이프라인(`~35ms`)에서 분리해 **`~0.5ms`** 네이티브 즉각 반응 수준으로 단축하고, Metal VSync 대기를 제거해 창 드래그·스크롤 지연까지 최소화한다.

---

## 1. 구현 항목

1. **초경량 커서 프로토콜 (`TDPacketType.cursorState = 8`)**
   - 12바이트 고정 빅엔디안 `TDCursorStatePayload`: `[visible:1B][style:1B][normX:4B][normY:4B][reserved:2B]`.
   - 정규화 좌표(`0...1_000_000`) 사용으로 Host 가상 모니터와 Display Hub 물리 모니터 간 HiDPI/해상도 차이 없이 1:1 픽셀 정확도 유지.
2. **Host 커서 추적 엔진 (`CursorRelay.swift`)**
   - 글로벌 마우스 이벤트(`mouseMoved` / `Dragged`) + 240Hz `DispatchSourceTimer` 하이브리드 추적 (`CGEvent(source: nil)?.location`, 추가 권한 불필요).
   - 커서가 활성 가상 모니터 영역 안에 있을 때만 좌표 변화 발생 시 `TCP_NODELAY`로 즉시 송출; 가상 모니터를 벗어나면 `visible = false` 1회 송출.
   - `hardwareCursorRelayEnabled` 활성 시 `ScreenCaptureKit`의 `showsCursor = false`로 영상 속 지연 커서 제거.
3. **Display Hub 0.5ms 하드웨어 커서 반영 (`DisplayRenderer.swift`)**
   - 네트워크 수신 스레드에서 `@MainActor` 경유 없이 직접 `CGWarpMouseCursorPosition` 호출 (`~0.05ms`).
   - `visible` 상태 전이 시에만 로컬 커서 표시/숨김(투명 커서 + 코너 주차) 전환하여 유령 커서 0%.
4. **Metal 즉시 출력 & 최소 캡처 큐 (`MetalRenderer.swift`, `ScreenCapturePipeline.swift`)**
   - `CAMetalLayer.displaySyncEnabled = false`로 VSync 8~16ms 대기 제거.
   - `SCStreamConfiguration.queueDepth = 2`로 캡처 파이프라인 내부 버퍼 최소화.
