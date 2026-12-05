# 계획: ThunderDisplay v0.4.6 — 3대 이상 다중 가상 모니터 2단계 배치 생성 및 캡처 시작 재시도 안정화

## 1. 문제 진단 (실측 확인)
Display Hub Mac에 **물리 모니터 3대**(`2560×1440`, `1920×1080`, `1600×1066`)를 동시 연결했을 때, 1·2번 스트림은 정상 송출되나 3번째 스트림(`1600×1066`)이 `0 bytes`로 비활성화되는 현상이 확인되었다.

- 단독 검증 결과: Apple Silicon M4에서 3개 동시 `HEVC 4:4:4` `VTCompressionSession` 및 3개 동시 `SCStream` 시작은 모두 정상 동작함.
- 근본 원인: 기존 `provisionAndStream`이 `for` 루프 안에서 **가상 모니터 1대 생성 → 즉시 `SCStream` 시작**을 3번 연달아 수행하면서 macOS WindowServer 디스플레이 재구성이 3연속 중첩되었고, 3번째 가상 모니터 등록이 `12 × 150ms (1.8초)` 제한을 넘기거나 재구성 도중 일시 오류를 만나 재시도 없이 탈락했다.

## 2. 해결 방안 (`v0.4.6`)
1. **2단계 배치 프로비저닝 (`SessionControllers.swift`)**:
   - **1단계**: 활성 모니터 N대의 `CGVirtualDisplay`를 먼저 한꺼번에 생성하고 `500ms` 1회 대기해 WindowServer 디스플레이 재구성을 1회로 통합한다.
   - **2단계**: 각 가상 모니터의 `TDScreenCapturePipeline.start()` 실행 시 일시적 재구성 오류가 발생하면 최대 3회 백오프(`0.5s → 1.0s`)로 자동 재시도한다.
2. **`SCShareableContent` 탐색 대기 시간 확대 (`ScreenCapturePipeline.swift`)**:
   - 가상 모니터 등록 대기 루프를 `12 × 150ms (1.8초)`에서 **`30 × 200ms (6.0초)`**로 늘리고 `onScreenWindowsOnly: false`로 조회 안정성을 높인다.
3. **모니터 이름 폴백 + `os.Logger` 진단 로깅 + 로그 콘솔 자동 스크롤 (`DisplayRenderer.swift`, `SessionControllers.swift`, `ContentView.swift`)**:
   - EDID 이름이 비어 있는 모니터(`""`)는 `"External Display #N"`으로 깔끔히 표기한다.
   - Host/Client 로그를 `os.Logger`에도 동시 기록하고 UI `LogConsoleView`가 최신 로그로 자동 스크롤되게 개선한다.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.5` → **`0.4.6`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift`)
- `swift test` 100% PASS → 양쪽 Mac `v0.4.6` 배포 → `netstat -anv`로 **3개 비디오 채널 모두 `txbytes > 0`** 및 Host UI `활성 가상 모니터 스트림 (3대)` 실측 확인 → Git 커밋·푸시 및 `v0.4.6` 릴리즈
