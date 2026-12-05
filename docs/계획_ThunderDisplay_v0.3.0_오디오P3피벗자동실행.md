# [계획서] ThunderDisplay v0.3.0 — Login Item·Display P3·시스템 오디오·세로 피벗 지원

- **작성일**: 2026-12-05
- **대상 버전**: `0.3.0` (`0.2.2` → `0.3.0`)
- **목표**: 실사용 편의성과 프로급 디스플레이 품질을 완성하는 4대 핵심 기능 탑재 및 GitHub `v0.3.0` 릴리즈.

---

## 1. 구현 항목

1. **부팅 시 자동 실행 (`LoginItemManager.swift`) & 자동 시작**
   - `ServiceManagement` (`SMAppService.mainApp`) 기반 macOS 로그인 항목 등록/해제 토글.
   - `TDUserPreferences`: `hostAutoStartOnLaunch`, `clientAutoConnectOnLaunch` 영구 저장.
2. **Display P3 광색역 (`TDColorSpace`)**
   - `TDVirtualDisplayBridge`: `useDisplayP3` 옵션 추가 → Display P3 원색 좌표(D65) 가상 모니터 생성.
   - `ScreenCapturePipeline`: `CGColorSpace.displayP3` / `CGColorSpace.sRGB` 선택 캡처.
   - `VideoCodec`: `VTCompressionSession`에 P3 컬러 프라이머리(`kCVImageBufferColorPrimaries_P3_D65`) 시그널링.
   - `DisplayRenderer`: 출력 `NSWindow.colorSpace = .displayP3` 적용.
3. **세로 피벗 모니터 자동 대응**
   - `TDMonitorSpec.rotationDegrees` (`CGDisplayRotation` 감지) 및 세로 종횡비(`isPortrait`) 지원.
   - 물리 mm 크기 자동 방향 정렬로 macOS HiDPI·포인터 이동 속도 1:1 유지.
4. **시스템 오디오 동시 전송 (`AudioEngine.swift`)**
   - `TDPacketType.audioFrame = 6` + `TDAudioPacketPayload` (48kHz Stereo 16-bit PCM, ~1.5Mbps 무압축 초저지연).
   - Host: 첫 번째 활성 스트림의 `ScreenCaptureKit` `.audio` 출력 캡처 (옵션 토글 `audioStreamingEnabled`).
   - Client: `AVAudioEngine` + `AVAudioPlayerNode`로 초저지연 재생 (옵션 토글 `audioPlaybackEnabled`).

---

## 2. 검증 계획
1. `swift test` 100% Pass:
   - `TDAudioPacketPayload` PCM 패킷 직렬화/역직렬화 & `AVAudioPCMBuffer` 변환 테스트
   - Display P3 가상 디스플레이 설정 및 `TDEncoderConfig` P3 컬러 프로파일 검증
   - 세로 피벗 모니터 `TDMonitorSpec` (`1080×1920`, `rotationDegrees = 90`) 왕복 테스트
   - `TDUserPreferences` 신규 v0.3.0 설정 영구 저장 테스트
2. 정식 서명 Release `.app` 빌드 → 양쪽 Mac 실전 40Gbps 배포 검증 → `README.md` / `README.ko.md` v0.3.0 갱신 → Git 커밋 & GitHub `v0.3.0` 태그 푸시.
