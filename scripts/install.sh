#!/usr/bin/env bash
set -euo pipefail

REPO="pyjamacafe/MevoCore"
APP_NAME="MevoCoreControl.app"
INSTALL_DIR="/Applications"
CLI_DIR="/usr/local/bin"
INSTALL_CLI=0
OPEN_APP=1
VERSION_TAG=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --with-cli)
      INSTALL_CLI=1
      shift
      ;;
    --no-open)
      OPEN_APP=0
      shift
      ;;
    --dest)
      INSTALL_DIR="$2"
      shift 2
      ;;
    --version)
      VERSION_TAG="$2"
      shift 2
      ;;
    -h|--help)
      cat <<'HELP'
Install Mevo Core Control from GitHub Releases (pyjamacafe/MevoCore).

Usage:
  curl -fsSL https://raw.githubusercontent.com/pyjamacafe/MevoCore/main/scripts/install.sh | bash
  curl -fsSL https://raw.githubusercontent.com/pyjamacafe/MevoCore/main/scripts/install.sh | bash -s -- --with-cli

Options:
  --with-cli         Also install the `mevoctl` CLI binary into /usr/local/bin
  --version <tag>    Install a specific release tag (e.g. v1.4.0); defaults to latest
  --dest <dir>       Target Applications directory (default: /Applications)
  --no-open          Do not automatically launch Mevo Core Control after installing
HELP
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Mevo Core Control is a macOS application." >&2
  exit 1
fi

if [[ -n "$VERSION_TAG" ]]; then
  [[ "$VERSION_TAG" == v* ]] || VERSION_TAG="v${VERSION_TAG}"
  API_URL="https://api.github.com/repos/${REPO}/releases/tags/${VERSION_TAG}"
else
  API_URL="https://api.github.com/repos/${REPO}/releases/latest"
fi

echo "Fetching release metadata from ${REPO}..."
RELEASE_JSON="$(curl -fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: MevoCore-Installer" "$API_URL")"

PARSED="$(/usr/bin/python3 -c '
import json, sys
data = json.load(sys.stdin)
tag = data.get("tag_name", "")
assets = data.get("assets", [])
dmg = next((a["browser_download_url"] for a in assets if a["name"].endswith(".dmg")), "")
cli = next((a["browser_download_url"] for a in assets if "mevoctl" in a["name"] and a["name"].endswith(".tar.gz")), "")
print(tag)
print(dmg)
print(cli)
' <<< "$RELEASE_JSON")"

TAG="$(echo "$PARSED" | sed -n '1p')"
DMG_URL="$(echo "$PARSED" | sed -n '2p')"
CLI_URL="$(echo "$PARSED" | sed -n '3p')"

if [[ -z "$DMG_URL" ]]; then
  echo "Error: could not find a .dmg installer in release '${TAG:-latest}'." >&2
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR%/}/mevocore-install-XXXXXX")"
MOUNT_DIR="$WORK_DIR/mnt"
MOUNTED=0
mkdir -p "$MOUNT_DIR"

cleanup() {
  if [[ "$MOUNTED" -eq 1 ]]; then
    /usr/bin/hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
    MOUNTED=0
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

DMG_FILE="$WORK_DIR/MevoCoreControl.dmg"
echo "Downloading Mevo Core Control ${TAG}..."
curl -fL --progress-bar "$DMG_URL" -o "$DMG_FILE"

echo "Mounting installer image..."
/usr/bin/hdiutil attach "$DMG_FILE" -nobrowse -readonly -mountpoint "$MOUNT_DIR" >/dev/null 2>&1
MOUNTED=1

SOURCE_APP="$MOUNT_DIR/$APP_NAME"
if [[ ! -d "$SOURCE_APP" ]]; then
  echo "Error: $APP_NAME not found inside downloaded .dmg." >&2
  exit 1
fi

TARGET_APP="$INSTALL_DIR/$APP_NAME"
if [[ "$INSTALL_DIR" == "/Applications" ]]; then
  pkill -x MevoCoreControl >/dev/null 2>&1 || true
  sleep 0.3
fi

mkdir -p "$INSTALL_DIR" 2>/dev/null || true
echo "Installing to $TARGET_APP..."
if [[ -w "$INSTALL_DIR" ]]; then
  rm -rf "$TARGET_APP"
  /usr/bin/ditto "$SOURCE_APP" "$TARGET_APP"
  /usr/bin/xattr -cr "$TARGET_APP" 2>/dev/null || true
else
  sudo rm -rf "$TARGET_APP"
  sudo /usr/bin/ditto "$SOURCE_APP" "$TARGET_APP"
  sudo /usr/bin/xattr -cr "$TARGET_APP" 2>/dev/null || true
fi

/usr/bin/hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
MOUNTED=0

/usr/bin/codesign --verify --deep --strict "$TARGET_APP"
echo "Installed $APP_NAME ($TAG) and cleared quarantine attributes."

if [[ "$INSTALL_CLI" -eq 1 && -n "$CLI_URL" ]]; then
  CLI_TGZ="$WORK_DIR/mevoctl.tar.gz"
  echo "Downloading mevoctl CLI ($TAG)..."
  curl -fL --progress-bar "$CLI_URL" -o "$CLI_TGZ"
  /usr/bin/tar -xzf "$CLI_TGZ" -C "$WORK_DIR"
  if [[ -w "$CLI_DIR" ]]; then
    install -m 755 "$WORK_DIR/mevoctl" "$CLI_DIR/mevoctl"
    /usr/bin/xattr -c "$CLI_DIR/mevoctl" 2>/dev/null || true
  else
    sudo mkdir -p "$CLI_DIR"
    sudo install -m 755 "$WORK_DIR/mevoctl" "$CLI_DIR/mevoctl"
    sudo /usr/bin/xattr -c "$CLI_DIR/mevoctl" 2>/dev/null || true
  fi
  echo "Installed mevoctl to $CLI_DIR/mevoctl."
fi

echo ""
echo "Done! On first launch, grant Camera and Microphone permissions in:"
echo "  System Settings → Privacy & Security → Camera / Microphone"

if [[ "$OPEN_APP" -eq 1 ]]; then
  open "$TARGET_APP"
fi
