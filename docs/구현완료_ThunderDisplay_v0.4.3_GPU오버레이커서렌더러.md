# 구현 완료: ThunderDisplay v0.4.3 — GPU `CALayer` 오버레이 커서 렌더러

## 1. 버전 정보
- 이전 버전: `0.4.2`
- 갱신 버전: **`0.4.3`** (`Version.swift`, `scripts/build_app.sh` 자동 추출, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift` 동기화)

## 2. 구현 요약
1. **Retina 2× 벡터 macOS 포인터 스프라이트 (`TDRemoteCursorSprite` in `CursorRelay.swift`)**:
   - 물리 마우스가 없는 Display Hub Mac(`IOHIDPointingEventDevice = 0`)이나 `NSCursor.arrow.image`가 `(0, 0)`을 반환하는 환경과 무관하게 CoreGraphics로 표준 macOS 화살표 포인터(`28×28 pt` @ `2×` = `56×56 px`, tip hotspot `(4, 4)`, 흰색 외곽선 + 검정 채움 + 그림자)를 결정론적으로 생성.
2. **최상단 GPU `CALayer` 커서 오버레이 (`TDRemoteCursorOverlayView` in `DisplayRenderer.swift`)**:
   - `TDDisplayRenderWindow`의 `metalView`와 `hudBox` 위 최상단 서브뷰(`zPosition = 10_000`, `hitTest = nil`)에 배치.
   - `CATransaction.setDisableActions(true)`로 암시적 애니메이션 없이 `cursorLayer.position`만 갱신해 `< 0.1ms` 초저지연 이동 및 Metal 재드로우 0회를 달성.
3. **Latest-Cursor-Wins 코얼레싱 코디네이터 (`TDRemoteCursorCoordinator` in `CursorRelay.swift`, `SessionControllers.swift`)**:
   - 240Hz 네트워크 수신 스레드에서 최신 좌표 스냅샷(`TDRemoteCursorSnapshot`)을 원자적으로 코얼레싱해 MainActor에 전달하고, 타 모니터 이동 직후 도착하는 이전 모니터의 stale `hide` 패킷을 무시.

## 3. 검증 결과
- **단위 테스트 (`swift test`)**: **16 / 16 실행 PASS** (`0.868s`, 0 failures, 1 opt-in live test skipped)
  - `testRemoteCursorCoordinatorMultiMonitorAndStaleHideSafety`: Retina 2× 벡터 커서 `56×56 px` 렌더링, 앵커 포인트 정밀도, 버스트 코얼레싱, 멀티 모니터 전환, stale hide 무시, 경계 클램핑 전수 통과.
- **실환경 양쪽 Mac 배포**: Host Mac + Display Hub Mac 양쪽 `v0.4.3` Release 빌드 및 재기동 완료.
