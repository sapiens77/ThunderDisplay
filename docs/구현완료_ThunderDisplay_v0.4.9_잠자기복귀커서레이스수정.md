# 구현 완료: ThunderDisplay v0.4.9 — 잠자기 복귀 프로비저닝 직렬화 및 커서 자가치유

## 1. 버전 정보
- 이전 버전: `0.4.8`
- 갱신 버전: **`0.4.9`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift` 동기화 완료)

## 2. 구현 요약
1. **세대 토큰(`provisionGeneration`) 기반 프로비저닝 직렬화 (`Sources/ThunderDisplayCore/SessionControllers.swift`)**:
   - `launchSerializedProvision` 도입 및 `provisionAndStream` / `recoverCapturePipelinesInPlace`의 모든 `await` 경계에 세대 일치·취소 가드 적용.
   - 잠자기 복귀 시 `monitorInventory`와 `didWake`/`screenIsUnlocked` 복구가 겹쳐도 구 세대 작업이 폐기된 가상 모니터 ID로 `TDLiveCursorTracker`나 `capturePipelines`를 덮어쓰는 경합을 원천 차단.
2. **커서 트래커 1초 자가치유 동기화 (`SessionControllers.swift`, `CursorRelay.swift`)**:
   - `TDLiveCursorTracker.isActive` · `trackedDisplays` 노출 및 `syncCursorTrackerWithLiveDisplays()` 1초 주기 자가치유 감시 추가.
   - 활성 가상 디스플레이 ID 맵과 커서 트래커가 어긋나거나 중지된 경우 1초 내 자동 재동기화.
3. **빈/투명 커서 이미지 차단 가드 (`CursorRelay.swift`)**:
   - `TDSystemCursorCapture.hasVisiblePixels(in:)` 검증을 추가해 절전 해제 직후 과도기 빈 시스템 커서가 GPU 오버레이를 투명으로 덮어쓰지 않도록 방어.

## 3. 검증 결과
- **단위 테스트 (`swift test`)**: **19 / 19 실행 PASS** (`0.999s`, 0 failures, 경고 0건)
- **실환경 양쪽 Mac 배포**: Host Mac + Display Hub Mac 양쪽 `v0.4.9` Release 빌드 및 3대 확장 모니터(4채널 TCP `ESTABLISHED`) 확인 완료.
