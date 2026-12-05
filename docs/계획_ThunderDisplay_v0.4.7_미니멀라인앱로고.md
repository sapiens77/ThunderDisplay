# 계획: ThunderDisplay v0.4.7 — 미니멀 라인 아트 앱 로고 및 macOS 앱 아이콘(`.icns`) 적용

## 1. 디자인 컨셉
- **스타일**: 심플하고 선명한 기하학 라인 아트 (Apple Pro macOS 앱 아이콘 규격 준수).
- **형태**: 표준 macOS 라운드 스퀘어클(`1024×1024` 캔버스, `824×824` 안전 영역, 미세한 유리질 외곽 림 하이라이트).
- **배경**: 딥 미드나잇 옵시디언 그라데이션(`#0B1120` → `#131C31`) + 중앙 은은한 시안/골드 라디얼 글로우.
- **심볼**: 좌측 메인 모니터와 우측 확장 모니터를 얇고 균일한 화이트 라인으로 그리고, 두 화면을 가로질러 연결하는 단일 전기 번개 라인(`⚡`, 시안→골드 그라데이션)으로 "40Gbps 썬더볼트 멀티 디스플레이 확장"의 정체성을 직관적으로 표현.

## 2. 적용 범위 (`v0.4.7`)
1. **결정론적 벡터 아이콘 생성기 (`scripts/generate_icon.swift`)**:
   - `16×16` ~ `1024×1024` 전 해상도(`@1x`/`@2x`) PNG를 CoreGraphics 벡터로 생성 후 `iconutil -c icns`로 `Resources/AppIcon.icns` 패키징 + README용 `docs/assets/app-icon.png`(`512×512`) 출력.
2. **macOS 앱 번들 아이콘 연동 (`scripts/build_app.sh`)**:
   - `Info.plist`에 `CFBundleIconFile = AppIcon`을 추가하고 `Resources/AppIcon.icns`를 `ThunderDisplay.app/Contents/Resources/AppIcon.icns`로 복사 (CI 자동 릴리즈 빌드 포함).
3. **앱 헤더 SwiftUI 로고 (`Sources/ThunderDisplayApp/ContentView.swift`)**:
   - 기존 기본 SF Symbol 대신 동일한 미니멀 라인 아트 벡터 로고(`ThunderDisplayLogoView`)를 상단 헤더에 적용.
4. **GitHub 문서 (`README.md`, `README.ko.md`)**:
   - 상단에 미니멀 앱 아이콘(`docs/assets/app-icon.png`) 배치.

## 3. 버전 및 검증 계획
- 버전 증가: `0.4.6` → **`0.4.7`** (`Version.swift`, `README.md`, `README.ko.md`, `CHANGELOG.md`, `ThunderDisplayCoreTests.swift`)
- 생성된 `app-icon.png` 및 `v0.4.7` 앱 창 헤더 스크린샷 육안 검수 + `swift test` 100% PASS → 양쪽 Mac 배포 → Git 커밋·푸시 및 `v0.4.7` 릴리즈
