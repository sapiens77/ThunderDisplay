# 계획: ThunderDisplay v0.4.2 — 멀티 모니터 하드웨어 커서 미표시 수정

## 1. 문제 진단 (Root Cause)
Display Hub Mac에 **2대 이상의 물리 모니터**가 연결되어 있고 `ThunderDisplay`가 최전면(Frontmost) 앱 상태일 때, 하드웨어 커서 릴레이 중 마우스 커서가 표시되지 않는 현상이 발생한다.

1. **`CGDisplayHideCursor` 전역 참조 카운트 불균형**:
   - macOS Quartz의 `CGDisplayHideCursor(displayID)`는 디스플레이별 독립 상태가 아니라 **프로세스 전역 숨김 카운터(+1)**를 증가시킨다.
   - 2대 모니터가 각각 `show()` 시 `CGDisplayHideCursor`를 호출하면 숨김 카운터가 `2`가 되며, 마우스가 모니터 #1에 진입해도 `CGDisplayShowCursor`가 1회만 호출되어 카운터가 `1`로 남아 커서가 영구 비표시 상태가 된다.
2. **`transparentCursor` 미복원 (`CGWarpMouseCursorPosition` 특성)**:
   - `TDCursorHidingView`가 1×1 투명 `NSCursor`를 설정한 상태에서 `CGWarpMouseCursorPosition`을 호출해도 AppKit의 `cursorUpdate` 이벤트가 자동 트리거되지 않으므로 `invalidateCursorRects`만으로는 기본 화살표 커서(`NSCursor.arrow`)로 즉시 복귀하지 않는다.
3. **다중 창 간 비동기 숨김/코너 워프 경합(Race Condition)**:
   - 모니터 #1 → 모니터 #2로 커서가 직행할 때, 모니터 #1의 비동기 `DispatchQueue.main.async { hideLocalCursor() }`가 모니터 #2의 수신 스레드 워프보다 늦게 실행되면 커서가 모니터 #1 구석으로 되돌아가며 숨겨진다.

## 2. 해결 방안 (`v0.4.2`)
1. **`TDRemoteCursorCoordinator` 중앙 집중식 커서 상태 머신 도입 (`CursorRelay.swift`)**:
   - Display Hub Mac의 단일 OS 하드웨어 커서를 개별 `TDDisplayRenderWindow`가 아닌 단일 코디네이터가 `OSAllocatedUnfairLock`으로 원자적으로 관리한다.
   - `visible == true` 수신 시 즉시 수신 스레드에서 `CGWarpMouseCursorPosition`으로 워프하고 `activeStreamID = streamID`를 갱신한다.
   - `visible == false` 수신 시 **현재 `activeStreamID == streamID`인 경우에만** 비활성 전환 및 구석 파킹을 수행하여 타 모니터로의 이동 직후 도착하는 이전 모니터의 `hide` 패킷이 커서를 덮어쓰지 않도록 방지한다.
   - MainActor 가시성 전환 콜백에서도 락을 재확인하여(stale transition drop) 경합을 원천 차단한다.
2. **`CGDisplayHideCursor` 전면 제거 + `NSCursor.arrow.set()` / `setHiddenUntilMouseMoves(false)` 명시 복원 (`DisplayRenderer.swift`)**:
   - 참조 카운트 꼬임을 유발하는 `CGDisplayHideCursor`/`CGDisplayShowCursor` 호출을 제거한다.
   - 커서 표시 전환 시 모든 오버레이 창의 `hidesLocalCursor = false`로 일괄 해제하고 `NSCursor.setHiddenUntilMouseMoves(false)` + `NSCursor.arrow.set()`을 즉시 실행한다.
   - 커서 비표시(Host 물리 모니터로 복귀) 시 구석 `(maxX - 1, maxY - 1)` 파킹 + 전 오버레이 창 `hidesLocalCursor = true` + 투명 커서 적용으로 1px 잔상까지 차단한다.
   - `TDCursorHidingView.resetCursorRects()`에서 `hidesLocalCursor == false`일 때 명시적으로 `.arrow` 커서 영역을 등록한다.
3. **Host 측 경계 1px 클램핑 보강 (`CursorRelay.swift`)**:
   - 우측/하단 끝 경계 픽셀에서도 커서가 끊기지 않도록 경계 판정과 `[0, 1]` 클램핑을 보강한다.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.1` → **`0.4.2`** (`Version.swift`, `README.md`, `CHANGELOG.md`, 테스트 동기화)
- 단위 테스트: `TDRemoteCursorCoordinator` 상태 전이(단일/다중 모니터 전환, stale hide 무시, 비활성 복귀) 및 버전 검증 추가 후 `swift test` 100% PASS
- 실환경 배포 및 검증: 로컬 및 Display Hub Mac 양쪽에 `v0.4.2` 빌드·재배포 후 2대 확장 모니터에서 커서 즉시 표시 확인
