#!/usr/bin/env bash
set -euo pipefail

# Creates a compressed, drag-to-Applications macOS .dmg installer for MevoCoreControl.app.
# Usage: ./scripts/create-dmg.sh <path-to-MevoCoreControl.app> <output.dmg> [volume-name] [icon.icns]

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <App.app> <Output.dmg> [VolumeName] [AppIcon.icns]" >&2
  exit 1
fi

APP_PATH="$1"
OUTPUT_DMG="$2"
VOLUME_NAME="${3:-Mevo Core Control}"
ICON_PATH="${4:-}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "Error: app bundle not found at '$APP_PATH'" >&2
  exit 1
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mevocore-dmg-XXXXXX")"
cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

mkdir -p "$(dirname "$OUTPUT_DMG")"
rm -f "$OUTPUT_DMG"

# Copy app bundle preserving signatures and symlinks
/usr/bin/ditto "$APP_PATH" "$STAGING_DIR/$(basename "$APP_PATH")"

# Add /Applications drag-install symlink
ln -s /Applications "$STAGING_DIR/Applications"

# Optional custom mounted volume icon
if [[ -n "$ICON_PATH" && -f "$ICON_PATH" ]]; then
  cp "$ICON_PATH" "$STAGING_DIR/.VolumeIcon.icns"
  if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$STAGING_DIR" || true
  fi
fi

echo "Creating compressed DMG at $OUTPUT_DMG..."
/usr/bin/hdiutil create \
  -volname "$VOLUME_NAME" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$OUTPUT_DMG"

echo "Verifying DMG integrity..."
/usr/bin/hdiutil verify "$OUTPUT_DMG"
echo "Created DMG: $OUTPUT_DMG"
