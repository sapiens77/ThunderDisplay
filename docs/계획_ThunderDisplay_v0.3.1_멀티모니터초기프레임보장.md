# [계획서] ThunderDisplay v0.3.1 — 정지 가상 모니터 초기 프레임 보장 및 즉시 키프레임 재송신

- **작성일**: 2026-12-05
- **대상 버전**: `0.3.1` (`0.3.0` → `0.3.1`)
- **원인 분석**:
  - 2대 이상의 모니터가 핫플러그/동시 연결될 때, 아무 창이나 커서 움직임이 없는 정지 가상 디스플레이에서 `ScreenCaptureKit`이 첫 프레임 이후 새 프레임을 방출하지 않음.
  - 전용 TCP 비디오 채널 바인딩 직후 `forceKeyframe()`이 호출되어도 다음 입력 프레임이 없어 키프레임이 송출되지 못하고 수신 창이 검은 화면("대기 중")에 머무는 현상 발생.
- **해결 방안**:
  1. `TDScreenCapturePipeline`에 최근 캡처된 `CVPixelBuffer`를 1장 보관(`lastPixelBuffer`).
  2. `forceKeyframe()` 호출 시 플래그 설정과 동시에 보관된 `lastPixelBuffer`가 있으면 즉시 `TDVideoEncoder.encode`를 1회 실행하여 정지 화면에서도 즉각 키프레임 송출.
  3. `start()` 직후 300ms 내 캡처 프레임이 0장이면 `SCScreenshotManager.captureSampleBuffer`로 초기 정지 프레임을 강제 캡처해 인코딩·송출.
  4. 버전 `0.3.1` 동기화, 테스트 통과, Release 빌드 및 양쪽 Mac 4모니터 실전 검증, GitHub `v0.3.1` 푸시.
