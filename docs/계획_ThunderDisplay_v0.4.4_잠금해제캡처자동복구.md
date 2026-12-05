# 계획: ThunderDisplay v0.4.4 — Host 화면 잠금·깨어남 시 캡처 스트림 자동 복구

## 1. 문제 진단 (Root Cause)
Host Mac에서 화면 꺼짐 및 잠금(로그인 화면 전환) 후 다시 로그인해 복귀하면, Display Hub Mac의 확장 모니터 화면이 마지막 프레임에서 멈춘 채 프리징되는 현상이 발생한다.

1. macOS WindowServer는 화면 잠금/로그인 화면 전환 시 활성 `SCStream`(`ScreenCaptureKit`)을 시스템 정책으로 강제 중지(`stream(_:didStopWithError:)`)하거나 프레임 송출을 중단한다.
2. 현재 `TDScreenCapturePipeline.stream(_:didStopWithError:)`는 오류 로그만 남기고 스트림을 재기동하지 않으며, `TDHostController`에도 화면 잠금 해제(`com.apple.screenIsUnlocked`), 디스플레이 깨어남(`NSWorkspace.screensDidWakeNotification`), 세션 복귀(`NSWorkspace.sessionDidBecomeActiveNotification`), 시스템 잠자기 해제(`NSWorkspace.didWakeNotification`) 옵저버가 없다.
3. 만약 잠금 해제 시 `virtualDisplayManager.removeAll()`로 가상 모니터까지 재생성하면 확장 모니터에 배치된 모든 앱 창이 본 모니터로 쏠리는 부작용이 발생한다.

## 2. 해결 방안 (`v0.4.4`)
1. **잠금·복귀 상태 머신 (`TDHostRecoveryPolicy`) 도입**:
   - `screenLocked` / `screenUnlocked` / `screensDidWake` / `didWake` / `sessionDidBecomeActive` / `streamStopped` 이벤트를 결정론적으로 처리한다.
   - 잠금 상태에서 발생한 `streamStopped` 또는 `screensDidWake`는 즉시 재시도하지 않고 `pendingRecovery = true`로 보류했다가, 잠금 해제(`screenUnlocked`) 또는 세션 복귀(`sessionDidBecomeActive`) 시점에 즉시 복구를 실행한다.
   - 잠금 해제 상태에서 `streamStopped`가 발생하면 즉각 복구를 트리거한다.
2. **가상 모니터 유지 인플레이스(In-Place) 캡처 파이프라인 복구 (`TDHostController.recoverCapturePipelines`)**:
   - 기존 `CGVirtualDisplay` ID가 `CGGetOnlineDisplayList`에 살아 있으면 **가상 모니터를 제거하지 않고 유지**해 창 배치가 깨지지 않게 보존한다. (만약 macOS가 가상 모니터를 해제한 경우에만 자동 재생성)
   - 기존 `TDScreenCapturePipeline`(`SCStream` + `TDVideoEncoder`)만 정지 후 새 인스턴스로 재기동하고, 정지 화면에서도 즉시 갱신되도록 키프레임(`forceKeyframe`)을 송출한다.
   - WindowServer 전환 직후 일시적으로 실패할 수 있으므로 최대 3회 지수 백오프(0.4s → 1.0s → 2.0s)로 재시도한다.
   - `TDLiveCursorTracker`도 현재 가상 모니터 맵으로 재동기화한다.
3. **`TDScreenCapturePipeline` 종료 콜백 추가 (`ScreenCapturePipeline.swift`)**:
   - `onStreamStopped: (@Sendable (UInt16, String) -> Void)?` 콜백을 추가해 `SCStreamDelegate.stream(_:didStopWithError:)` 발생 시 `TDHostController`에 즉시 통지한다.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.3` → **`0.4.4`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift`)
- 단위 테스트: `testHostRecoveryPolicyLockUnlockAndStreamStop` 추가 (잠금 중 보류 → 해제 시 즉시 복구, 비잠금 중 스트림 중단 즉시 복구, 중복 잠금 해제 안전성 검증)
- `swift test` 100% PASS → Release 빌드 및 양쪽 Mac 실시간 배포 → Git 커밋·푸시 및 `v0.4.4` 릴리즈 발행
