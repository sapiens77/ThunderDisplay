# 계획: ThunderDisplay v0.4.9 — 잠자기 복귀 시 프로비저닝 비동기 경합(Race Condition) 차단 및 커서 트래커 자가치유

## 1. 근본 원인 (라이브 포렌식 확인)
잠자기에서 깨어난 직후 확장 모니터의 영상은 복구되었으나 마우스 포인터가 전혀 표시되지 않는 현상을 라이브 프로세스 샘플링 및 소켓 카운터로 분석한 결과:
1. 절전 복귀 시 Display Hub의 `monitorInventory` 재전송(`provisionAndStream`)과 Host의 `didWake` / `screenIsUnlocked` 복구(`recoverCapturePipelinesInPlace`)가 **비동기 경합(Concurrent Overlap)**으로 동시 실행되었다.
2. 새 작업이 가상 모니터 `214, 215, 216`을 정상 생성한 뒤에도, 이미 폐기된 구 가상 모니터 `212`의 `SCShareableContent` 재시도 대기에 걸려 있던 이전 작업이 뒤늦게 깨어나며 `TDLiveCursorTracker`를 폐기된 디스플레이 ID 맵으로 덮어쓰거나 중지시켰다.
3. 폐기된 ID에 대한 `CGDisplayBounds(oldID)`는 `.zero`를 반환하므로 커서 패킷 송출이 영구 중단되었다.

## 2. 해결 방안 (`v0.4.9`)
1. **세대 번호(`provisionGeneration: UInt64`) 기반 단일 직렬 프로비저닝 (`SessionControllers.swift`)**:
   - `TDHostController`에 `provisionGeneration`과 `activeProvisionTask`를 도입한다.
   - `provisionAndStream` 및 `recoverCapturePipelinesInPlace` 시작 시 세대 번호를 증가시키고 이전 작업을 즉시 `cancel()`한다.
   - 모든 `await` 지점 직후 `guard provisionGeneration == myGen, !Task.isCancelled`를 검증해 구 세대 작업이 `virtualDisplayManager`, `capturePipelines`, `activeStreams`, `cursorTracker`를 절대 덮어쓰지 못하도록 차단한다.
2. **커서 트래커 1초 자가치유 동기화 (`SessionControllers.swift`, `CursorRelay.swift`)**:
   - `TDLiveCursorTracker`에 현재 실행 상태(`isActive`)와 등록된 디스플레이 맵(`trackedDisplays`) 조회 및 안전한 `updateVirtualDisplays`를 보강한다.
   - `TDHostController.updateLiveStats()`(1초 주기)에서 활성 스트림과 `hardwareCursorRelayEnabled`가 켜져 있을 때, 커서 트래커가 중지되었거나 보유한 `CGDirectDisplayID` 맵이 실제 `virtualDisplayManager.activeDisplays`와 다르면 즉시 자동 재시작·재동기화한다.
3. **투명/빈 커서 이미지 차단 가드 (`CursorRelay.swift`)**:
   - `TDSystemCursorCapture.captureCurrentSystemCursor`에서 래스터화된 `CGImage`의 유효 알파 픽셀 존재 여부를 검증해 잠자기 해제 과도기에 빈 커서가 전송되어 포인터가 투명해지는 현상을 원천 차단한다.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.8` → **`0.4.9`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift`)
- 단위 테스트: `TDLiveCursorTracker` 디스플레이 맵 추적 및 `TDSystemCursorCapture.hasVisiblePixels` 검증 추가 후 `swift test` 100% PASS
- 양쪽 Mac `v0.4.9` Release 빌드·배포 → 3대 확장 모니터 + 커서 트래커 활성 확인 → Git 커밋·푸시 및 `v0.4.9` 릴리즈 발행
