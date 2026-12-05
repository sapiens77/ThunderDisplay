# 구현 완료: ThunderDisplay v0.4.5 — 자기 연결 무한 루프 차단 및 모드 상호 배제

## 1. 버전 정보
- 이전 버전: `0.4.4`
- 갱신 버전: **`0.4.5`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift` 동기화 완료)

## 2. 구현 요약
1. **자기 자신 주소(Loopback / Local IP / Hostname) 연결 원천 차단 (`NetworkInterfaces.swift`, `SessionControllers.swift`)**:
   - `TDNetworkInterfaceScanner.isSelfAddress(_:localIPs:localHostNames:)` 구현.
   - `TDClientController.connectManual()` 및 `connect(to:)`에서 로컬 Mac 주소 감지 시 소켓을 열지 않고 즉시 경고 및 차단.
2. **가상 모니터(`vendorID == 0x5444`) 물리 모니터 목록 제외 (`DisplayRenderer.swift`)**:
   - `TDPhysicalDisplayScanner.currentMonitorSpecs()`가 ThunderDisplay 가상 디스플레이를 물리 모니터로 재스캔하지 않도록 필터링해 핫플러그 재귀 루프를 근본 차단.
3. **Host ↔ Display Hub 모드 상호 배제 UI 및 `연결 중지` 상시 노출 (`ContentView.swift`, `SessionControllers.swift`)**:
   - `TDClientController.isSessionActive` (`isReconnecting || connectionState != .idle`)를 도입해 연결 시도 중·재연결 대기 중에도 즉시 빨간 **`연결 중지`** 버튼으로 중단 가능.
   - Host 서버 실행 중 Display Hub 탭 진입 시 경고 배너와 `Host 서버 중지` 버튼을 표시하고 `수동 연결`/`원클릭 연결` 버튼을 잠금 (반대 방향도 동일).

## 3. 검증 결과
- **단위 테스트 (`swift test`)**: **18 / 18 실행 PASS** (`0.851s`, 0 failures, 1 opt-in live test skipped)
  - `testSelfAddressLoopbackGuard`: `127.0.0.1`, `localhost`, `::1`, 로컬 IP, 호스트명 차단 및 원격 피어 IP 허용 검증 완료.
- **실환경 양쪽 Mac 배포**: Host Mac(`--mode host`) + Display Hub Mac(`--mode client`) 양쪽 `v0.4.5` Release 배포 완료.
