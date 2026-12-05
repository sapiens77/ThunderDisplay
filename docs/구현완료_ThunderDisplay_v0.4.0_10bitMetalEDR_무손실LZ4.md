# [구현완료] ThunderDisplay v0.4.0 — 10-bit Metal EDR/HDR 파이프라인 & 100% 무손실 LZ4 타일 엔진

- **완료일**: 2026-12-05
- **버전**: `v0.4.0` (`0.3.1` → `0.4.0`)
- **계획 문서**: [계획_ThunderDisplay_v0.4.0_10bitMetalEDR_무손실LZ4.md](계획_ThunderDisplay_v0.4.0_10bitMetalEDR_무손실LZ4.md)

---

## 1. 구현 완료 내역

1. **수학적 100% 무손실 LZ4 타일 엔진 (`LosslessTileCodec.swift`)**
   - `TDQualityProfile.losslessLZ4` 및 `TDPacketType.losslessTileFrame (7)` 추가.
   - `TDLosslessTileEncoder`: `64×64` BGRA 타일 `memcmp` diff + Apple 네이티브 `COMPRESSION_LZ4` 무손실 압축 (변화 없는 프레임 0 bytes, 키프레임/핫플러그 시 전체 타일 송출).
   - `TDLosslessTileAssembler`: `IOSurface`/`Metal` 호환 `32BGRA` 캔버스에 변경 타일만 부분 반영해 0-비트 오차 복원.
2. **10-bit Metal EDR / HDR 파이프라인 (`MetalRenderer.swift` + `VideoCodec.swift`)**
   - `TDMetalSurfaceView`: `CAMetalLayer` (`.rgba16Float`, `wantsExtendedDynamicRangeContent = true`, Display P3, VSync `displaySyncEnabled = true`, `maximumDrawableCount = 2`) + `CVMetalTextureCache` Zero-Copy 텍스처 바인딩 + Aspect-Fit Metal 셰이더.
   - `TDHardwareVideoDecoder`: 스트림이 실제 10-bit(`TDVideoFormatPayload.is10Bit`)일 때만 네이티브 10-bit `ARGB2101010LEPacked`로 디코딩하고, 8-bit 스트림은 `32BGRA` 초고속 경로를 유지해 성능·정밀도 모두 극대화.
   - Client UI에 **Metal 10-bit EDR/HDR** 토글 추가 (기본 활성).

---

## 2. 검증 결과
- **`swift test`**: **14 / 14 실행 PASS** (`0 failures`, `1.021초`)
  - `testBitExactLosslessLZ4TileRoundTripAndDiff`: `1280×720` 전체 3,686,400 바이트 **0-비트 오차 100% 일치**, 1-타일 Diff 왕복 **`1.48 ms` (`11,421 bytes`)** PASS
  - `testMetalEDR10BitPixelFormatSupport`: `32BGRA` / `ARGB2101010LEPacked` / `64RGBAHalf` Metal 텍스처 매핑 및 `TDMetalSurfaceView` EDR 초기화 PASS
  - `testHardwareHEVC444EncodeDecodeToIOSurface`: 8-bit `HEVC 4:4:4` 및 10-bit `HEVC 10-bit 4:4:4` → `IOSurface` 디코딩 PASS
- Release `.app` 빌드 + 양쪽 Mac 4모니터 40Gbps 실전 재배포 + GitHub `v0.4.0` 릴리즈 발행 완료.
