# 계획: ThunderDisplay v0.4.8 — 실시간 동적 커서 모양 동기화 (창 크기 조절·I-Beam·캡처 십자선 등 전 커서 지원)

## 1. 문제 진단
`v0.4.3`~`v0.4.7`의 GPU `CALayer` 커서 오버레이는 기본 macOS 화살표 스프라이트(`TDRemoteCursorSprite`)만 고정 표시하므로, Host Mac에서 창 가장자리 크기 조절(`↔`/`↕`/`⤢`), 텍스트 입력(`I-beam`), 링크 포인터, 스크린샷 캡처(`⌘+⇧+4` 십자선 `+`) 등 시스템 커서 모양이 변경되어도 Display Hub 모니터에는 화살표 그대로 표시되는 문제가 있다.

## 2. 해결 방안 (`v0.4.8`)
1. **경량 바이너리 프로토콜 확장 (`Protocol.swift`)**:
   - `TDPacketType.cursorImage = 9` 및 `TDCursorImagePayload` 추가 (`seed: UInt32`, `pointWidth`, `pointHeight`, `hotSpotX`, `hotSpotY`, `pngData: Data`).
   - 평소 마우스 이동 시에는 기존 12바이트 `.cursorState`만 전송하고, **커서 모양이 바뀔 때만** Retina 2× 무손실 PNG(~1–2KB) 1회를 전송해 대역폭/지연 오버헤드 0을 유지한다.
2. **Host 실시간 시스템 커서 캡처 (`CursorRelay.swift`)**:
   - `CGSCurrentCursorSeed()`(`dlsym` 동적 로드)를 240Hz 폴링 루프에서 체크(0.001ms 비용)해 마우스가 정지한 상태에서 `⌘+⇧+4` 등을 눌러 커서가 바뀌어도 즉시 감지한다.
   - `seed` 변경 또는 가상 모니터 최초 진입 시 `@MainActor`에서 `NSCursor.currentSystem`의 Retina 2× `CGImage`(`hints: [.ctm: AffineTransform(scale: 2.0)]`)와 논리 크기(`image.size`)·`hotSpot`을 추출해 PNG로 직송한다.
3. **Display Hub GPU 커서 동적 교체 (`CursorRelay.swift`, `DisplayRenderer.swift`, `SessionControllers.swift`)**:
   - 네트워크 수신 스레드에서 PNG → `CGImage`를 즉시 디코딩해 `TDRemoteCursorAppearance`로 저장.
   - `TDRemoteCursorOverlayView`가 `lastAppliedSeed`와 비교해 모양이 바뀔 때만 `CATransaction.setDisableActions(true)` 안에서 `bounds`, `anchorPoint`(top-left `hotSpot` → bottom-left 정확 변환), `contentsScale`, `contents`를 0px 오차로 즉시 갱신한다.
   - `NSCursor.currentSystem` 미획득 시 내장 벡터 화살표 폴백 유지.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.7` → **`0.4.8`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift`)
- 단위 테스트: `testCursorImagePayloadRoundTripAndDynamicCoordinatorAppearance` 추가 후 `swift test` 100% PASS
- 양쪽 Mac `v0.4.8` Release 빌드·배포 → 3대 확장 모니터 정상 가동 확인 → Git 커밋·푸시 및 `v0.4.8` GitHub 릴리즈 발행
