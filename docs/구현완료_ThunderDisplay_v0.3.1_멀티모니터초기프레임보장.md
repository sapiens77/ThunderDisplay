# [구현완료] ThunderDisplay v0.3.1 — 정지 가상 모니터 초기 프레임 보장 및 즉시 키프레임 재송신

- **완료일**: 2026-12-05
- **버전**: `v0.3.1` (`0.3.0` → `0.3.1`)
- **계획 문서**: [계획_ThunderDisplay_v0.3.1_멀티모니터초기프레임보장.md](계획_ThunderDisplay_v0.3.1_멀티모니터초기프레임보장.md)

---

## 1. 수정 내역
- `Sources/ThunderDisplayCore/ScreenCapturePipeline.swift`:
  - `lastBuffer` 캐시 도입: 최근 캡처된 `CVPixelBuffer` 1장을 유지하고 `forceKeyframe()` 호출 시 정지 화면에서도 즉시 키프레임 재인코딩·송출.
  - `SCScreenshotManager.captureSampleBuffer`: `start()` 300ms 후에도 정지 가상 모니터에서 프레임이 0장일 경우 초기 정지 프레임을 강제 캡처해 송출.
- `Sources/ThunderDisplayCore/SessionControllers.swift`:
  - `provisionAndStream`: 각 파이프라인 시작 500ms 후 전용 TCP 채널 바인딩 완료 타이밍에 맞춰 `forceKeyframe()` 1회 보장.
- `Version.swift`, `scripts/build_app.sh`, `ThunderDisplayCoreTests.swift`: `v0.3.1` 동기화.

## 2. 검증 결과
- `swift test`: **12 / 12 실행 PASS** (`0 failures`, `0.923초`).
- 4모니터(Host 2 + Display Hub 2) 40Gbps 실전 검증:
  - Control 채널 + Stream #1(`2560×1440`, 1.68MB+) + Stream #2(`1600×1066`, 600KB+) 3개 소켓 동시 `ESTABLISHED` 및 양쪽 모니터 즉시 표시 확인.
  - Apple M4 `VTEncoderXPCService` 2채널 동시 `HEVC 4:4:4` CPU `8.0%`.
