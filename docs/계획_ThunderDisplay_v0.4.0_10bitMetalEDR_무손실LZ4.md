# [계획서] ThunderDisplay v0.4.0 — 10-bit Metal EDR/HDR 파이프라인 & 100% 무손실 LZ4 타일 엔진

- **작성일**: 2026-12-05
- **대상 버전**: `0.4.0` (`0.3.1` → `0.4.0`)
- **사전 하드웨어 검증 (Apple M4)**:
  - `32BGRA` → `.bgra8Unorm` (`CVMetalTextureCache`: OK)
  - `ARGB2101010LEPacked` (10-bit) → `.bgr10a2Unorm` (`CVMetalTextureCache`: OK)
  - `64RGBAHalf` (16-bit Float HDR/EDR) → `.rgba16Float` (`CVMetalTextureCache`: OK)

---

## 1. 구현 목표

### 1) 수학적 100% 무손실 타일 엔진 (`LosslessTileCodec.swift`)
- `TDQualityProfile.losslessLZ4` 및 `TDPacketType.losslessTileFrame = 7` 추가.
- `64×64` 타일 단위로 직전 프레임과 `memcmp` 비교해 **변경된 타일만 추출** (키프레임 요청 시 전체 타일 전송).
- Apple `Compression` 프레임워크(`COMPRESSION_LZ4`)로 초고속 무손실 압축·해제 (원본 픽셀과 복원 픽셀의 비트 단위 100% 일치 보장).
- 수신 측 `TDLosslessTileAssembler`가 `IOSurface`-backed `CVPixelBuffer` 캔버스에 변경 타일만 부분 반영해 Metal/CALayer로 Zero-Copy 출력.

### 2) 10-bit Metal EDR / HDR 파이프라인 (`MetalRenderer.swift` + `VideoCodec.swift`)
- `TDMetalSurfaceView` (`CAMetalLayer` + `CVMetalTextureCache` + 런타임 컴파일 Metal 셰이더):
  - `pixelFormat`: 8-bit(`.bgra8Unorm`), 10-bit(`.bgr10a2Unorm`), HDR/EDR(`.rgba16Float` + `wantsExtendedDynamicRangeContent = true`).
  - `colorspace`: Display P3 (`CGColorSpace.displayP3`) 및 EDR 시 `CGColorSpace.extendedLinearDisplayP3`.
  - `displaySyncEnabled = true`, `maximumDrawableCount = 2` (최저 지연 + 티어링 제로).
- `TDHardwareVideoDecoder`: 10-bit 프로파일/EDR 활성화 시 `kCVPixelFormatType_ARGB2101010LEPacked` (또는 `64RGBAHalf`) 출력 지원 + 안전 폴백.
- `TDDisplayRenderWindow`: `useMetalEDR` 모드에서 `TDMetalSurfaceView` 직결 렌더링 (Metal 불가 시 `CALayer` 자동 폴백).

---

## 2. 검증 계획
1. `swift test` 100% Pass:
   - **비트 단위(Bit-Exact) 100% 무손실 검증 테스트**: 랜덤/그래디언트/텍스트 패턴 `32BGRA` 프레임 → `TDLosslessTileEncoder` → LZ4 패킷 → `TDLosslessTileAssembler` → 원본 바이트와 `XCTAssertEqual` 100% 일치 + 부분 변경(Diff) 타일 수 검증 + 인코딩/디코딩 실측 시간(ms) 벤치마크!
   - **10-bit `HEVC 10-bit 4:4:4` → `ARGB2101010LEPacked` 10-bit `CVPixelBuffer` 하드웨어 디코딩 & Metal 텍스처 바인딩 검증 테스트**!
2. 정식 서명 Release `.app` 빌드 → SMES & m4mes 40Gbps 실전 배포 검증 → `README.md` / `README.ko.md` 갱신 → Git 커밋 & GitHub `v0.4.0` 릴리즈 발행!
