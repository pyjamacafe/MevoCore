#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="MevoCoreControl.app"
APP_DIR="$DIST_DIR/$APP_NAME"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_PATH="$ROOT_DIR/Resources/AppIcon.icns"

VERSION="${APP_VERSION:-}"
PACKAGE_ARCHIVES=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2#v}"
      shift 2
      ;;
    --package)
      PACKAGE_ARCHIVES=1
      shift
      ;;
    *)
      if [[ -z "$VERSION" ]]; then
        VERSION="${1#v}"
      fi
      shift
      ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  VERSION="$(sed -n 's/.*fallbackVersion = "\([^"]*\)".*/\1/p' "$ROOT_DIR/Sources/MevoCoreKit/ReleaseUpdater.swift" | head -n 1)"
  VERSION="${VERSION:-1.4.0}"
fi

if [[ ! -f "$ICON_PATH" ]]; then
  echo "Generating AppIcon.icns..."
  swift "$ROOT_DIR/scripts/generate-icon.swift" "$ICON_PATH"
fi

echo "Building release binaries v$VERSION (MevoCoreControl + mevoctl)..."
cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/MevoCoreControl" "$MACOS_DIR/MevoCoreControl"
cp "$BIN_DIR/mevoctl" "$DIST_DIR/mevoctl"
cp "$ICON_PATH" "$RESOURCES_DIR/AppIcon.icns"
chmod +x "$MACOS_DIR/MevoCoreControl" "$DIST_DIR/mevoctl"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MevoCoreControl</string>
    <key>CFBundleIdentifier</key>
    <string>com.pyjamacafe.mevocore.control</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Mevo Core Control</string>
    <key>CFBundleDisplayName</key>
    <string>Mevo Core Control</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>Mevo Core Control needs camera access to display live video preview and capture still snapshots from your Logitech Mevo Core.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Mevo Core Control needs microphone access to display live USB audio input metering from your Logitech Mevo Core.</string>
</dict>
</plist>
PLIST

echo "Ad-hoc signing $APP_NAME..."
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

if [[ "$PACKAGE_ARCHIVES" -eq 1 ]]; then
  APP_DMG="$DIST_DIR/MevoCoreControl-${VERSION}-macos.dmg"
  APP_ZIP="$DIST_DIR/MevoCoreControl-${VERSION}-macos.zip"
  CLI_TGZ="$DIST_DIR/mevoctl-${VERSION}-macos.tar.gz"
  SUMS_FILE="$DIST_DIR/SHA256SUMS.txt"

  rm -f "$APP_DMG" "$APP_ZIP" "$CLI_TGZ" "$SUMS_FILE"
  echo "Packaging release installer (.dmg) and archives..."
  chmod +x "$ROOT_DIR/scripts/create-dmg.sh"
  "$ROOT_DIR/scripts/create-dmg.sh" "$APP_DIR" "$APP_DMG" "Mevo Core Control ${VERSION}" "$ICON_PATH"
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$APP_ZIP"
  /usr/bin/tar -czf "$CLI_TGZ" -C "$DIST_DIR" mevoctl
  (cd "$DIST_DIR" && shasum -a 256 "$(basename "$APP_DMG")" "$(basename "$APP_ZIP")" "$(basename "$CLI_TGZ")" > "$SUMS_FILE")
  echo "  DMG:  $APP_DMG"
  echo "  Zip:  $APP_ZIP"
  echo "  CLI:  $CLI_TGZ"
  echo "  Sums: $SUMS_FILE"
fi

echo ""
echo "Build complete (v$VERSION):"
echo "  App: $APP_DIR"
echo "  CLI: $DIST_DIR/mevoctl"
