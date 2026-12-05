# 구현 완료: ThunderDisplay v0.4.4 — Host 화면 잠금·깨어남 시 캡처 스트림 자동 복구

## 1. 버전 정보
- 이전 버전: `0.4.3`
- 갱신 버전: **`0.4.4`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift` 동기화 완료)

## 2. 구현 요약
1. **`TDScreenCapturePipeline` 시스템 중단 콜백 보강 (`Sources/ThunderDisplayCore/ScreenCapturePipeline.swift`)**:
   - `onStreamStopped: (@Sendable (UInt16, String) -> Void)?` 콜백 및 `isStopping` 가드 플래그 추가.
   - macOS WindowServer가 잠금/절전 등으로 `SCStream`을 강제 중지(`stream(_:didStopWithError:)`)할 때 의도적 정지와 구분해 `TDHostController`에 즉시 통지.
2. **Host 잠금·복귀 상태 머신 (`TDHostRecoveryPolicy`) 및 인플레이스 복구 (`Sources/ThunderDisplayCore/SessionControllers.swift`)**:
   - `DistributedNotificationCenter` (`com.apple.screenIsLocked`, `com.apple.screenIsUnlocked`) 및 `NSWorkspace` (`screensDidWakeNotification`, `didWakeNotification`, `sessionDidBecomeActiveNotification`) 옵저버 등록.
   - 잠금 중 발생한 스트림 중단/화면 깨어남은 보류(`pendingRecovery`)했다가 로그인·잠금 해제 직후 단일 디바운스 복구로 실행.
   - **`recoverCapturePipelinesInPlace`**: 기존 `CGVirtualDisplay`가 온라인 상태이면 제거하지 않고 그대로 재사용(확장 모니터 창 배치 유지)하면서 `SCStream` + `TDVideoEncoder`만 최대 3회 백오프(`0.45s → 1.0s → 2.0s`)로 재기동하고, 즉시 키프레임 송출 및 `TDLiveCursorTracker` 재동기화 수행.

## 3. 검증 결과
- **단위 테스트 (`swift test`)**: **17 / 17 실행 PASS** (`1.011s`, 0 failures, 1 opt-in live test skipped)
  - `testHostRecoveryPolicyLockUnlockAndStreamStop` 통과 (잠금 중 보류 → 해제 시 즉시 복구, 비잠금 스트림 중단 즉시 복구, 세션 활성화 복구 검증)
- **실환경 양쪽 Mac 배포**: Host Mac + Display Hub Mac 양쪽 `v0.4.4` Release 빌드 및 재기동 완료.
