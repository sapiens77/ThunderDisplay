<p align="center">
  <img src="docs/assets/app-icon.png" width="112" height="112" alt="ThunderDisplay 앱 로고" />
</p>

# ⚡ ThunderDisplay

**여분의 Mac을 40Gbps 썬더볼트 멀티 디스플레이 허브로 — Apple Silicon 외장 모니터 개수 제한(1~3대)을 돌파해 총 5~6대 이상의 모니터를 하나의 네이티브 macOS 데스크톱으로 확장합니다.**

[English README](README.md) · [전체 변경 이력 (v0.0.1 → v0.4.7)](CHANGELOG.md)

---

## 실사용 셋업 (Apple M4 맥미니 2대 · 40Gbps 썬더볼트 브릿지)

| 듀얼 맥미니 M4 멀티 모니터 실사용 환경 | 확장 디스플레이 근접 촬영 (`HEVC 4:4:4` 칼선명 텍스트) |
| :---: | :---: |
| ![ThunderDisplay 멀티 모니터 실사용 셋업](docs/assets/desk-setup.jpg) | ![ThunderDisplay 확장 디스플레이 HEVC 4:4:4](docs/assets/extended-display-444.jpg) |
| *울트라와이드 아래에 배치된 Host Mac mini M4 + Display Hub Mac mini M4 2대가 40Gbps 썬더볼트 케이블 1선으로 통합 데스크톱 구동 중* | *확장된 Display Hub 모니터의 실사 화면 — 크로마 서브샘플링 번짐 없는 선명한 한글/코드 가독성 및 ~0.5ms 하드웨어 커서 릴레이* |

---

## 왜 ThunderDisplay인가?

Apple Silicon 맥미니(M4 / M4 Pro)는 하드웨어 물리 외장 모니터가 **최대 3대**로 제한되어 있고, 외장 SSD와 보조 맥을 꽂으면 포트도 꽉 찹니다.

**ThunderDisplay**는 `CGVirtualDisplay` + `ScreenCaptureKit` + Apple Silicon 하드웨어 `VideoToolbox` (**HEVC 4:4:4 / 10-bit 4:4:4**) + Zero-Copy `IOSurface` 렌더링을 **40Gbps 썬더볼트 브릿지** 위로 직결해, 보조 Mac을 **1:N 멀티 모니터 허브**로 만들어 줍니다.

```text
[Host Mac (본진)] ──────── 40Gbps Thunderbolt Bridge ──────── [Display Hub Mac (출력 허브)]
 ├─ HDMI    : 물리 모니터 #1                                   ├─ TB #1 : 썬더볼트 브릿지 직결
 ├─ TB #1   : 물리 모니터 #2                                   ├─ TB #2 : 물리 모니터 #3 ◀─ 가상 #3
 ├─ TB #2   : 외장 SSD                                         ├─ TB #3 : 물리 모니터 #4 ◀─ 가상 #4
 ├─ TB #3   : 썬더볼트 브릿지 (10.99.40.1) ──────────────────▶ └─ HDMI  : 물리 모니터 #5 ◀─ 가상 #5
 └─ 소프트웨어: 가상 모니터 #3, #4, #5 자동 생성
              (본진 마우스·키보드 하나로 5대 모니터 전체를 네이티브처럼 사용!)
```

### 핵심 기능
- **1:N 멀티 모니터 자동 허브**: Display Hub Mac에 물리 모니터 1~3대를 꽂으면 해상도·HiDPI·주사율을 자동 감지해 Host Mac에 똑같은 스펙의 가상 모니터를 자동 생성합니다.
- **칼선명 텍스트 (`HEVC 4:4:4` & `10-bit 4:4:4`)**: `32BGRA` 직입력 → Apple Silicon 하드웨어 `HEVC 4:4:4` 인코딩으로 코딩·터미널·엑셀 작은 글씨까지 색번짐 없이 선명합니다.
- **모니터별 독립 TCP 비디오 채널**: 각 디스플레이가 전용 TCP 소켓을 사용해 4K 다중 모니터 동시 전송 시에도 채널 간 간섭이 없습니다.
- **Zero-Copy `IOSurface` 렌더링 (`~1ms` 디코딩)**: `VTDecompressionSession` 동기 하드웨어 디코딩 + Latest-Frame-Wins Mailbox로 버벅임과 재생 버퍼 지연을 원천 제거했습니다.
- **모니터 핫플러그 자동 감지 & 자동 재연결**: Display Hub Mac에 모니터 케이블을 새로 꽂으면 1초 만에 Host Mac 화면이 자동 확장됩니다.
- **로컬 커서 자동 숨김 & 미니 HUD**: 전체화면 오버레이 시 Display Hub 쪽 OS 커서를 자동으로 숨겨 이중 커서를 방지합니다.
- **Display P3 광색역**: 가상 디스플레이 원색 좌표·캡처·인코딩·출력 창 전체에 Display P3 광색역을 네이티브 적용합니다.
- **시스템 오디오 동시 전송 (48kHz Stereo PCM)**: 선택 토글로 Host Mac의 시스템 사운드를 Display Hub Mac 스피커로 초저지연 전송합니다.
- **세로 피벗 모니터 자동 대응**: 세로로 회전된 코딩 모니터(`90°`/`270°`)를 자동 감지해 물리 크기·비율을 1:1로 맞춥니다.
- **수학적 100% 무손실 타일 엔진 (`LZ4`)**: 40Gbps 썬더볼트 전용 `64×64` 타일 Diff + Apple `COMPRESSION_LZ4` 모드로 **픽셀 0-비트 오차(완전 무손실)**를 구현합니다.
- **~0.5ms 하드웨어 커서 릴레이**: 영상 속 지연 커서 대신 12바이트 정규화 마우스 좌표를 240Hz로 직송해 Display Hub Mac의 네이티브 OS 커서를 직접 이동시켜 마우스 지연을 **`~35ms → ~0.5ms`**로 단축합니다.
- **10-bit Metal EDR / HDR 즉시 출력 파이프라인**: `CVMetalTextureCache` Zero-Copy + `CAMetalLayer` (`.rgba16Float`, `displaySyncEnabled = false` 즉시 스캔아웃) + 네이티브 10-bit `ARGB2101010LEPacked` 하드웨어 디코딩을 지원합니다.
- **로그인 시 자동 실행 (`SMAppService`) & 자동 연결**: 양쪽 Mac 전원만 켜면 손 안 대고 자동으로 멀티 모니터를 복원합니다.

---

## 실측 성능 (Apple M4 ↔ Apple M4, Thunderbolt 4 Bridge)

| 항목 | Wi-Fi + VPN | ⚡ Thunderbolt Bridge (40 Gb/s) |
|---|---:|---:|
| 평균 핑 RTT (최소) | 32.6 ms (6.9 ms) | **0.44 ms (0.36 ms)** |
| 지터 (흔들림) | 20.1 ms | **0.06 ms** |
| `HEVC 10-bit 4:4:4` → `IOSurface` 디코딩 | — | **1.07 ms / frame** |
| `HEVC 4:2:0` → `IOSurface` 디코딩 | — | **0.96 ms / frame** |
| 권장 비트레이트 | 25~40 Mbps | **150~250 Mbps** |

---

## 빠른 시작

### 1. 빌드
```bash
git clone https://github.com/sapiens77/ThunderDisplay.git
cd ThunderDisplay
./scripts/build_app.sh
```
생성된 `dist/ThunderDisplay.app`을 양쪽 Mac에 복사합니다.

### 2. 썬더볼트 브릿지 연결
- **반드시 양쪽 Mac의 후면 썬더볼트 포트끼리** 번개(⚡) 마크 Thunderbolt 3/4/5 또는 USB4(40Gbps) 케이블로 연결합니다. (M4 맥미니 전면 USB-C 포트는 썬더볼트 미지원)
- `시스템 설정 > 네트워크 > Thunderbolt Bridge`에서 수동 IP 설정 권장:
  - Host Mac: `10.99.40.1` / `255.255.255.0`
  - Display Hub Mac: `10.99.40.2` / `255.255.255.0`

### 3. 실행 및 연결
1. **Host Mac**: `ThunderDisplay.app` 실행 → `Host Mac (Sender)` 선택 → 화면 기록 권한 허용 → **Host 서버 시작**
2. **Display Hub Mac**: `ThunderDisplay.app` 실행 → `Display Hub (Receiver)` 선택 → `10.99.40.1` 입력 후 **수동 연결** (또는 Bonjour 원클릭 연결)
3. **Host Mac**의 `시스템 설정 > 디스플레이`에서 모니터 위치를 책상 배치대로 정렬하면 완료!

### 단축키 (Display Hub Mac)
- `⌘ + ⌥ + ⇧ + Esc`: 전체화면 오버레이 숨김/복귀 (Display Hub Mac 직접 조작 시)
- `⌘ + ⌥ + ⇧ + H`: 실시간 미니 상태 HUD 토글

### 주의사항 (클릭이 안 될 때)
- Host Mac에서 **유니버설 컨트롤(Universal Control)**이 켜져 있으면 마우스가 가상 모니터 대신 보조 Mac으로 넘어가 버립니다.
  - `시스템 설정 > 디스플레이 > 고급...` → **"포인터와 키보드가 근처에 있는 Mac이나 iPad 사이를 이동하도록 허용"**을 **꺼주세요!**

---

## 라이선스
MIT License — [LICENSE](LICENSE) 참조.
