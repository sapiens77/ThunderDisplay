# 계획: ThunderDisplay v0.4.3 — GPU `CALayer` 오버레이 커서 렌더러 (무마우스 Display Hub 완벽 대응)

## 1. 근본 원인 (실측 확인)
Display Hub Mac에 물리 마우스가 연결되어 있지 않은 상태(`IOHIDPointingEventDevice = 0`)에서 macOS WindowServer는 OS 네이티브 하드웨어 커서를 화면에 렌더링하지 않으며, `CGWarpMouseCursorPosition`만으로는 숨겨진 OS 커서가 다시 표시되지 않는다. 또한 Display Hub Mac에서 다른 앱(예: 활성 상태 보기, Finder 등)이 최전면일 때는 `NSCursor` API도 무시된다.

## 2. 아키텍처 해결 방안 (`v0.4.3`)
OS 하드웨어 커서(`CGWarpMouseCursorPosition` / `NSCursor`)에 의존하지 않고, **Display Hub의 `TDDisplayRenderWindow` 최상단 서브뷰에 GPU `CALayer` 기반 전용 커서 오버레이**를 직접 합성한다.

1. **Retina 2× 벡터 macOS 포인터 `CGImage` 생성 (`TDRemoteCursorSprite`)**:
   - `NSCursor.arrow.image`가 헤드리스/CLI/특정 환경에서 `(0, 0)`을 반환하는 문제를 회피하기 위해 CoreGraphics 벡터 경로로 표준 macOS 화살표 커서(검정 채움 + 선명한 흰색 외곽선 + 부드러운 그림자, `28×28 pt` @ `2×` = `56×56 px`, tip hotspot `(4, 4)`)를 결정론적으로 생성한다.
   - `CALayer.anchorPoint`를 정확히 `(4/28, 1 - 4/28)`에 맞춰 클릭 지점과 0.0px 오차로 일치시킨다.
2. **최상단 GPU `CALayer` 오버레이 (`TDRemoteCursorOverlayView` in `DisplayRenderer.swift`)**:
   - `TDDisplayRenderWindow`의 `containerView`에서 `metalView`와 `hudBox` **이후 최상단 서브뷰**로 추가해 `CAMetalLayer` 위에 항상 렌더링되도록 보장한다.
   - 위치 업데이트 시 `CATransaction.begin(); CATransaction.setDisableActions(true)`로 암시적 애니메이션을 끄고 `cursorLayer.position`만 갱신한다 (`< 0.1ms`, Metal 재드로우 없음, 영상 파이프라인과 완전 분리).
3. **Latest-Cursor-Wins 코디네이터 (`TDRemoteCursorCoordinator` in `CursorRelay.swift`)**:
   - 네트워크 수신 스레드에서 `(activeStreamID, isVisible, normalizedX, normalizedY)` 스냅샷을 락 보호 메일박스에 기록하고, MainActor 업데이트가 중복 쌓이지 않도록 코얼레싱(`isUpdateScheduled`)하여 GPU 레이어에 즉시 반영한다.
   - 모니터 #1 → #2 전환 시 stale `visible: false` 패킷 무시 및 이탈 시 모든 오버레이 창에서 커서 즉시 숨김을 유지한다.
   - Display Hub에 물리 마우스가 꽂혀 있는 경우에도 이중 커서가 생기지 않도록 초기 1회 로컬 커서 구석 파킹(`parkAtCornerIfHidden`)을 유지한다.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.2` → **`0.4.3`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift`)
- 단위 테스트:
  - `TDRemoteCursorSprite.makeArrowCursorImage()`의 비-nil, `56×56` 픽셀 크기, 유효 알파 픽셀 검증
  - `TDRemoteCursorCoordinator`의 스냅샷 좌표/가시성 전이 및 코얼레싱 검증
- `swift test` 100% PASS 후 양쪽 Mac에 Release 빌드·실시간 재배포 및 커서 표시 확인
