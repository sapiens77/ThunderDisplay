#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ThunderDisplay"
VERSION="$(sed -n 's/.*public static let current = "\([^"]*\)".*/\1/p' "$ROOT_DIR/Sources/ThunderDisplayCore/Version.swift" | head -n 1)"
VERSION="${VERSION:-0.4.2}"
BUNDLE_ID="${TD_BUNDLE_ID:-io.github.sapiens77.thunderdisplay}"
BUILD_DIR="$ROOT_DIR/.build/release"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"

echo "[1/4] Building ${APP_NAME} v${VERSION} (Release, arm64)..."
cd "$ROOT_DIR"
swift build -c release

echo "[2/4] Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

if [[ ! -f "$ROOT_DIR/Resources/AppIcon.icns" && -f "$ROOT_DIR/scripts/generate_icon.swift" ]]; then
    swift "$ROOT_DIR/scripts/generate_icon.swift" "$ROOT_DIR"
fi
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ko</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>ThunderDisplay uses Thunderbolt Bridge and local network to stream virtual displays between a Host Mac and a Display Hub Mac.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_thunderdisplay._tcp</string>
    </array>
    <key>NSScreenCaptureUsageDescription</key>
    <string>ThunderDisplay captures virtual displays on the Host Mac to stream them to physical monitors attached to a Display Hub Mac.</string>
</dict>
</plist>
EOF

SIGN_IDENTITY="${TD_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Developer ID Application|Apple Development' | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
fi
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="-"
    echo "[3/4] Ad-hoc code signing (no Apple Development identity found)..."
else
    echo "[3/4] Code signing with stable identity: ${SIGN_IDENTITY}..."
fi
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "[4/4] Done: $APP_BUNDLE"
ls -lh "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
