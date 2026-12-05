# 계획: ThunderDisplay v0.4.5 — 자기 연결 무한 루프 차단 및 모드 상호 배제 안전장치

## 1. 문제 진단 (Root Cause)
Host Mac(Sender)으로 이미 동작 중인 Mac에서 사용자가 `Display Hub (Receiver)` 탭으로 전환해 자기 자신의 IP(예: `10.99.40.1`)로 수동 연결을 누르면 다음과 같은 연쇄 루프가 발생한다.
1. **자기 연결(Self-Connection)**: 로컬 Client가 같은 Mac의 Host 서버(`59100`)에 접속하여 기존 Display Hub Mac의 Control 세션을 강제 교체하고, Display Hub Mac의 2초 자동 재연결과 서로 끊고 붙기를 무한 반복한다.
2. **가상 모니터 재스캔 루프**: `TDPhysicalDisplayScanner`가 `CGVirtualDisplay`(`vendorID == 0x5444`)를 물리 모니터로 오인해 핫플러그 재동기화를 연쇄 유발한다.
3. **모드 상호 배제 부재**: UI 탭 전환만으로 반대쪽 모드가 백그라운드에서 계속 실행되며, 연결 시도/재연결 대기(`.connecting` / `.failed`) 중에는 `연결 해제` 버튼이 노출되지 않아 사용자가 즉시 중단할 수 없다.

## 2. 해결 방안 (`v0.4.5`)
1. **자기 IP / 루프백 연결 원천 차단 (`NetworkInterfaces.swift`, `SessionControllers.swift`)**:
   - `TDNetworkInterfaceScanner.isSelfAddress(_ host:localIPs:localHostNames:)` 헬퍼를 추가해 `127.0.0.1`, `localhost`, `::1`, `0.0.0.0`, 로컬 호스트명, 그리고 현재 Mac의 활성 IPv4 인터페이스 목록과 일치하는 주소를 판별한다.
   - `TDClientController.connectManual()`에서 자기 주소가 감지되면 소켓을 열지 않고 즉시 차단·경고 메시지를 표시한다.
2. **가상 모니터(`0x5444`) 물리 모니터 스캔 제외 (`DisplayRenderer.swift`)**:
   - `TDPhysicalDisplayScanner.currentMonitorSpecs()`에서 `CGDisplayVendorNumber(displayID) == 0x5444`인 ThunderDisplay 가상 모니터를 필터링한다.
3. **Host ↔ Display Hub 상호 배제 UI 및 `연결 중지` 상시 노출 (`ContentView.swift`, `SessionControllers.swift`)**:
   - `TDClientController.isSessionActive` 프로퍼티를 추가해 `.connecting`, `.ready`, 자동 재연결 대기 중 언제든 **`연결 중지`** 버튼으로 즉시 중단할 수 있게 개선한다.
   - Host 서버 실행 중 Display Hub 탭을 열면 경고 배너 + `Host 서버 중지` 버튼을 띄우고 수동/원클릭 연결 버튼을 비활성화한다. 반대로 Display Hub 활성 중 Host 탭에서는 `Host 서버 시작`을 비활성화하고 `Display Hub 연결 해제` 버튼을 제공한다.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.4` → **`0.4.5`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift`)
- 단위 테스트: `testSelfAddressLoopbackGuard` 추가 후 `swift test` 100% PASS
- 양쪽 Mac `v0.4.5` 빌드·배포(Host Mac은 `Host` 모드로 정상 기동, Display Hub Mac은 `Client` 모드 대기) → Git 커밋·푸시 및 `v0.4.5` 릴리즈 발행
