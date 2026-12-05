# 구현 완료: ThunderDisplay v0.4.8 — 실시간 동적 커서 모양 동기화

## 1. 버전 정보
- 이전 버전: `0.4.7`
- 갱신 버전: **`0.4.8`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift` 동기화 완료)

## 2. 구현 요약
1. **이벤트 기반 커서 이미지 프로토콜 추가 (`Sources/ThunderDisplayCore/Protocol.swift`)**:
   - `TDPacketType.cursorImage = 9` 및 `TDCursorImagePayload` (24바이트 고정 바이너리 헤더 + Retina 2× PNG) 추가.
   - 평소 마우스 이동 시에는 기존 12바이트 `.cursorState`만 240Hz로 전송하고, 커서 모양이 바뀔 때만 1회 `.cursorImage`를 전송해 대역폭/지연 오버헤드 최소화.
2. **Host 실시간 시스템 커서 감지·캡처 (`Sources/ThunderDisplayCore/CursorRelay.swift`)**:
   - `TDSystemCursorCapture`: `CGSCurrentCursorSeed()`(`dlsym`)로 커서 모양 변경을 0.001ms 비용으로 감지 (마우스가 정지한 상태에서 `⌘+⇧+4` 캡처 십자선으로 바뀌어도 4ms 내 즉시 감지).
   - 변경 시 `@MainActor`에서 `NSCursor.currentSystem`의 Retina 2× `CGImage` + 논리 크기(`image.size`) + `hotSpot`을 무손실 PNG로 추출해 전송.
3. **Display Hub GPU 커서 동적 교체 (`CursorRelay.swift`, `DisplayRenderer.swift`, `SessionControllers.swift`)**:
   - 수신 스레드에서 PNG → `CGImage` 디코딩 후 `TDRemoteCursorAppearance`로 저장.
   - `TDRemoteCursorOverlayView`가 `seed` 변경 시 `CATransaction.setDisableActions(true)` 안에서 `bounds`, `anchorPoint`(0px 오차), `contentsScale`, `contents`를 즉시 교체.

## 3. 검증 결과
- **단위 테스트 (`swift test`)**: **19 / 19 실행 PASS** (0 failures, 1 opt-in live test skipped)
  - `testCursorImagePayloadRoundTripAndDynamicCoordinatorAppearance`: 바이너리 직렬화/역직렬화, Retina PNG 디코딩, 십자선 핫스팟 `(16,16) → (0.5, 0.5)` 앵커 정밀도, 코디네이터 즉시 갱신 트리거 검증 완료.
- **실환경 양쪽 Mac 배포**: Host Mac + Display Hub Mac 양쪽 `v0.4.8` Release 빌드 및 3대 확장 모니터 정상 연결 확인.
