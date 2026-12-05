# 구현 완료: ThunderDisplay v0.4.2 — 멀티 모니터 하드웨어 커서 미표시 수정

## 1. 버전 정보
- 이전 버전: `0.4.1`
- 갱신 버전: **`0.4.2`** (`Version.swift`, `scripts/build_app.sh` 동적 버전 추출, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift` 동기화 완료)

## 2. 구현 요약
1. **중앙 집중식 `TDRemoteCursorCoordinator` 도입 (`Sources/ThunderDisplayCore/CursorRelay.swift`)**:
   - Display Hub Mac의 단일 OS 커서를 다중 창(`TDDisplayRenderWindow`)이 개별 제어하던 구조를 단일 코디네이터로 통합.
   - `OSAllocatedUnfairLock`으로 `activeStreamID` 및 `isVisible`을 원자적으로 관리하여 모니터 #1 → #2 직행 시 지연 도착하는 이전 모니터의 `visible: false` 패킷을 무시(구석 워프·깜빡임 원천 차단).
   - Host 측 `TDLiveCursorTracker`에서 가상 모니터 간 직접 이동 시 중간 `hide` 패킷을 생략하고 외곽 1px 경계 클램핑을 추가.
2. **`CGDisplayHideCursor` 전역 카운트 버그 제거 및 즉시 커서 복원 (`Sources/ThunderDisplayCore/DisplayRenderer.swift`, `SessionControllers.swift`)**:
   - 멀티 모니터 환경에서 프로세스 전역 숨김 카운트가 2 이상으로 쌓여 커서가 영구 비표시되던 `CGDisplayHideCursor`/`CGDisplayShowCursor` 호출을 전면 제거.
   - 진입 시 전 창 `hidesLocalCursor = false` + `NSCursor.setHiddenUntilMouseMoves(false)` + `NSCursor.arrow.set()`으로 `CGWarpMouseCursorPosition` 직후에도 OS 화살표 커서가 즉시 표시되도록 수정.
   - 이탈 시 구석 `(maxX - 1, maxY - 1)` 파킹 + 전 창 투명 커서 적용으로 잔상을 제거하고, MainActor 비동기 전환 시에도 락 상태를 재검증해 경합을 차단.
3. **빌드 스크립트 버전 자동화 (`scripts/build_app.sh`)**:
   - `Version.swift`의 `ThunderDisplayVersion.current`를 자동 추출하도록 변경해 앱 번들 `Info.plist` 버전 불일치 재발을 방지.

## 3. 검증 결과
- **단위 테스트 (`swift test`)**: **16 / 16 실행 PASS** (0 failures, 1 opt-in live test skipped, `0.985s`)
  - 신규 추가: `testRemoteCursorCoordinatorMultiMonitorAndStaleHideSafety` (멀티 모니터 전환, stale hide 무시, 경계 클램핑, 이탈 파킹 전수 검증)
- **실환경 양쪽 Mac 배포 검증**:
  - Release 빌드 및 로컬 서명 후 Host Mac + Display Hub Mac 양쪽 재기동 완료
  - 40Gbps Thunderbolt Bridge Control + 전용 비디오 채널 2개(`ESTABLISHED`) 정상 연결 확인
