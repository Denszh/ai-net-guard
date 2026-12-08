#!/usr/bin/env bash
set -euo pipefail

REPO="Denszh/ai-net-guard"
APP_NAME="AINetGuard"
VERSION="${VERSION:-latest}"
INSTALL_DIR="${INSTALL_DIR:-}"
NO_LAUNCH="${NO_LAUNCH:-0}"
NO_CLI="${NO_CLI:-0}"

usage() {
  cat <<'EOF'
AI NetGuard macOS One-Click Installer

Usage:
  curl -fsSL https://raw.githubusercontent.com/Denszh/ai-net-guard/main/install.sh | bash
  curl -fsSL https://raw.githubusercontent.com/Denszh/ai-net-guard/main/install.sh | bash -s -- [options]

Options:
  --version <tag>   Install a specific release tag (e.g. v1.3.15). Default: latest
  --dir <path>      Target Applications directory (default: /Applications if writable, else ~/Applications)
  --no-cli          Skip installing the `ai-netguard` CLI symlink
  --no-launch       Do not launch AINetGuard.app after installation
  -h, --help        Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      shift
      [ $# -gt 0 ] || { echo "Missing value for --version" >&2; exit 1; }
      VERSION="$1"
      ;;
    --dir)
      shift
      [ $# -gt 0 ] || { echo "Missing value for --dir" >&2; exit 1; }
      INSTALL_DIR="$1"
      ;;
    --no-cli)
      NO_CLI=1
      ;;
    --no-launch)
      NO_LAUNCH=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
  shift
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "This script is for macOS. On Windows, run:" >&2
  echo "  irm https://raw.githubusercontent.com/Denszh/ai-net-guard/main/install.ps1 | iex" >&2
  exit 1
fi

RAW_ARCH="$(uname -m)"
case "$RAW_ARCH" in
  arm64|aarch64)
    ARCH_SLUG="arm64"
    ;;
  x86_64|amd64)
    ARCH_SLUG="x64"
    ;;
  *)
    echo "Unsupported macOS architecture: $RAW_ARCH" >&2
    exit 1
    ;;
esac

if [ -z "$INSTALL_DIR" ]; then
  if [ -d "/Applications" ] && [ -w "/Applications" ]; then
    INSTALL_DIR="/Applications"
  else
    INSTALL_DIR="$HOME/Applications"
  fi
fi

mkdir -p "$INSTALL_DIR"

if [ "$VERSION" = "latest" ]; then
  API_URL="https://api.github.com/repos/${REPO}/releases/latest"
else
  TAG="$VERSION"
  case "$TAG" in
    v*) ;;
    *) TAG="v${TAG}" ;;
  esac
  API_URL="https://api.github.com/repos/${REPO}/releases/tags/${TAG}"
fi

echo "==> Querying GitHub Release (${VERSION}) for macOS ${ARCH_SLUG}..."
RELEASE_JSON="$(curl -fsSL \
  -H "Accept: application/vnd.github+json" \
  -H "User-Agent: AINetGuard-Installer" \
  "$API_URL")"

PARSED="$(python3 - "$ARCH_SLUG" "$RELEASE_JSON" <<'PY'
import json, sys

arch = sys.argv[1]
data = json.loads(sys.argv[2])
tag = data.get("tag_name") or ""
assets = data.get("assets") or []

def pick_asset():
    zips = [a for a in assets if (a.get("name") or "").lower().endswith(".zip") and "macos" in (a.get("name") or "").lower()]
    for a in zips:
        if arch in (a.get("name") or "").lower():
            return a
    for a in zips:
        if "universal" in (a.get("name") or "").lower():
            return a
    return zips[0] if zips else None

asset = pick_asset()
if not asset:
    sys.exit(2)

digest = asset.get("digest") or ""
if digest.startswith("sha256:"):
    digest = digest[len("sha256:"):]

print(tag)
print(asset.get("name") or "")
print(asset.get("browser_download_url") or "")
print(digest)
PY
)" || {
  echo "Failed to find a matching macOS (${ARCH_SLUG}) release asset from ${API_URL}" >&2
  exit 1
}

TAG_NAME="$(printf '%s\n' "$PARSED" | sed -n '1p')"
ASSET_NAME="$(printf '%s\n' "$PARSED" | sed -n '2p')"
DOWNLOAD_URL="$(printf '%s\n' "$PARSED" | sed -n '3p')"
EXPECTED_SHA="$(printf '%s\n' "$PARSED" | sed -n '4p')"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ainetguard-install.XXXXXX")"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

ZIP_PATH="${TMP_DIR}/${ASSET_NAME}"
EXTRACT_DIR="${TMP_DIR}/extracted"
mkdir -p "$EXTRACT_DIR"

echo "==> Downloading ${ASSET_NAME} (${TAG_NAME})..."
curl -fL --progress-bar -o "$ZIP_PATH" "$DOWNLOAD_URL"

if [ -n "$EXPECTED_SHA" ]; then
  ACTUAL_SHA="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
  if [ "$(printf '%s' "$ACTUAL_SHA" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$EXPECTED_SHA" | tr '[:upper:]' '[:lower:]')" ]; then
    echo "SHA-256 checksum mismatch! Expected ${EXPECTED_SHA}, got ${ACTUAL_SHA}" >&2
    exit 1
  fi
  echo "==> SHA-256 verified (${ACTUAL_SHA:0:16}...)"
fi

echo "==> Extracting bundle..."
ditto -x -k "$ZIP_PATH" "$EXTRACT_DIR"

STAGED_APP="${EXTRACT_DIR}/${APP_NAME}.app"
if [ ! -d "$STAGED_APP" ]; then
  STAGED_APP="$(find "$EXTRACT_DIR" -maxdepth 3 -name "${APP_NAME}.app" -type d | head -n 1 || true)"
fi
if [ -z "$STAGED_APP" ] || [ ! -x "${STAGED_APP}/Contents/MacOS/${APP_NAME}" ]; then
  echo "Extracted archive does not contain ${APP_NAME}.app" >&2
  exit 1
fi

xattr -dr com.apple.quarantine "$STAGED_APP" 2>/dev/null || true

TARGET_APP="${INSTALL_DIR}/${APP_NAME}.app"
BACKUP_APP="${TMP_DIR}/${APP_NAME}.app.bak"

if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
  echo "==> Stopping running ${APP_NAME}..."
  pkill -TERM -x "$APP_NAME" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
    sleep 0.25
  done
fi

if [ -e "$TARGET_APP" ]; then
  mv "$TARGET_APP" "$BACKUP_APP"
fi

if mv "$STAGED_APP" "$TARGET_APP"; then
  rm -rf "$BACKUP_APP"
else
  [ -e "$BACKUP_APP" ] && mv "$BACKUP_APP" "$TARGET_APP"
  echo "Failed to install ${TARGET_APP}" >&2
  exit 1
fi

if [ "$NO_CLI" != "1" ]; then
  echo "==> Installing CLI symlink..."
  "${TARGET_APP}/Contents/MacOS/${APP_NAME}" install-cli || true
fi

if [ "$NO_LAUNCH" != "1" ]; then
  echo "==> Launching ${APP_NAME}..."
  open "$TARGET_APP"
fi

echo ""
echo "✓ AI NetGuard ${TAG_NAME} installed to ${TARGET_APP}"
echo "  Repo: https://github.com/${REPO}"
