#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="AINetGuard"
VERSION="1.3.19"
INSTALL_DIR="$HOME/Applications"
INSTALL_APP="$INSTALL_DIR/${APP_NAME}.app"
DIST_DIR="$PROJECT_DIR/dist"

ARCH="$(uname -m)"
DO_INSTALL=0
DO_PACKAGE=0
PACKAGE_ALL=0
DO_NOTARIZE=1
DO_NOTARIZE_EXPLICIT=0
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-AINetGuard-Notary}"

while [ $# -gt 0 ]; do
  case "$1" in
    --install)
      DO_INSTALL=1
      ;;
    --package)
      DO_PACKAGE=1
      ;;
    --package-all)
      DO_PACKAGE=1
      PACKAGE_ALL=1
      ;;
    --notarize)
      DO_NOTARIZE=1
      DO_NOTARIZE_EXPLICIT=1
      ;;
    --no-notarize)
      DO_NOTARIZE=0
      DO_NOTARIZE_EXPLICIT=1
      ;;
    --arch)
      shift
      if [ $# -eq 0 ]; then
        echo "Missing value for --arch (expected arm64 or x86_64)" >&2
        exit 1
      fi
      ARCH="$1"
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: ./build-app.sh [--arch arm64|x86_64] [--install] [--package] [--package-all] [--notarize] [--no-notarize]" >&2
      exit 1
      ;;
  esac
  shift
done

if [ -z "$CODESIGN_IDENTITY" ]; then
  CODESIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1 || true)"
fi

sign_app_bundle() {
  local TARGET_APP="$1"
  if [ -n "$CODESIGN_IDENTITY" ]; then
    echo "Signing $TARGET_APP with $CODESIGN_IDENTITY (Hardened Runtime + timestamp)..."
    codesign --force --deep --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$TARGET_APP"
  else
    echo "Signing $TARGET_APP with ad-hoc signature..."
    codesign --force --deep --sign - "$TARGET_APP"
  fi
}

cd "$PROJECT_DIR"
if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi
export TMPDIR="/tmp"
export CLANG_MODULE_CACHE_PATH="/tmp/ainetguard-clang-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH"

build_for_arch() {
  local TARGET_ARCH="$1"
  local ARCH_SLUG="$TARGET_ARCH"
  if [ "$TARGET_ARCH" = "x86_64" ] || [ "$TARGET_ARCH" = "x64" ]; then
    TARGET_ARCH="x86_64"
    ARCH_SLUG="x64"
  elif [ "$TARGET_ARCH" = "arm64" ]; then
    TARGET_ARCH="arm64"
    ARCH_SLUG="arm64"
  else
    echo "Unsupported macOS arch: $TARGET_ARCH (expected arm64 or x86_64)" >&2
    exit 1
  fi

  local SCRATCH_PATH="$PROJECT_DIR/.build"
  if [ "$TARGET_ARCH" != "$(uname -m)" ]; then
    SCRATCH_PATH="/tmp/ainetguard-build-${TARGET_ARCH}"
  fi
  local STAGE_APP="$SCRATCH_PATH/release/${APP_NAME}.app"

  local EXTRA_SWIFT_FLAGS=()
  local SDK_PATH
  SDK_PATH="$(xcrun --show-sdk-path 2>/dev/null || true)"
  if [ -n "$SDK_PATH" ] && grep -q "NSStatusItemExpandedInterfaceDelegate" "$SDK_PATH/System/Library/Frameworks/AppKit.framework/Headers/NSStatusItem.h" 2>/dev/null; then
    EXTRA_SWIFT_FLAGS+=(-Xswiftc -DHAS_MACOS27_SDK)
  fi

  swift build -c release --disable-sandbox --arch "$TARGET_ARCH" --scratch-path "$SCRATCH_PATH" --cache-path /tmp/ainetguard-spm-cache ${EXTRA_SWIFT_FLAGS[@]+"${EXTRA_SWIFT_FLAGS[@]}"}

  local BIN_PATH="$SCRATCH_PATH/release/${APP_NAME}"
  if [ ! -x "$BIN_PATH" ]; then
    echo "Binary not found at $BIN_PATH" >&2
    exit 1
  fi

  rm -rf "$STAGE_APP"
  mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
  cp "$BIN_PATH" "$STAGE_APP/Contents/MacOS/${APP_NAME}"
  chmod +x "$STAGE_APP/Contents/MacOS/${APP_NAME}"

  for lproj in en zh-Hans; do
    if [ -d "$PROJECT_DIR/Sources/AINetGuard/Resources/${lproj}.lproj" ]; then
      mkdir -p "$STAGE_APP/Contents/Resources/${lproj}.lproj"
      cp "$PROJECT_DIR/Sources/AINetGuard/Resources/${lproj}.lproj/Localizable.strings" "$STAGE_APP/Contents/Resources/${lproj}.lproj/Localizable.strings"
    fi
  done

  if [ -d "$PROJECT_DIR/docs/icons" ]; then
    mkdir -p "$STAGE_APP/Contents/Resources/ClientIcons"
    for icon_file in shadowrocket.png clash-verge.png clash.png surge.png quantumultx.png loon.png surfboard.png singbox.png; do
      if [ -f "$PROJECT_DIR/docs/icons/$icon_file" ]; then
        cp "$PROJECT_DIR/docs/icons/$icon_file" "$STAGE_APP/Contents/Resources/ClientIcons/$icon_file"
      fi
    done
  fi

  local ICON_SRC="$PROJECT_DIR/assets/AppIcon.png"
  swift - "$STAGE_APP/Contents/Resources/AppIcon.icns" "$ICON_SRC" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outPath = CommandLine.arguments[1]
let srcPath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""
let srcImage: CGImage? = {
    guard !srcPath.isEmpty,
          let url = URL(fileURLWithPath: srcPath) as CFURL?,
          let imgSrc = CGImageSourceCreateWithURL(url, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(imgSrc, 0, nil)
}()

func renderPNG(size: Int) -> Data {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { exit(1) }

    let scale = CGFloat(size) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let rect = CGRect(x: 80, y: 80, width: 864, height: 864)
    let bgPath = CGPath(roundedRect: rect, cornerWidth: 200, cornerHeight: 200, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    if let img = srcImage {
        ctx.interpolationQuality = .high
        ctx.draw(img, in: rect)
    } else {
        let colors = [
            CGColor(red: 0.06, green: 0.56, blue: 0.45, alpha: 1.0),
            CGColor(red: 0.08, green: 0.28, blue: 0.58, alpha: 1.0)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 80, y: 944), end: CGPoint(x: 944, y: 80), options: [])
        }
    }
    ctx.restoreGState()

    if srcImage == nil {
        let shield = CGMutablePath()
        shield.move(to: CGPoint(x: 512, y: 790))
        shield.addLine(to: CGPoint(x: 730, y: 700))
        shield.addCurve(to: CGPoint(x: 512, y: 240), control1: CGPoint(x: 726, y: 470), control2: CGPoint(x: 640, y: 310))
        shield.addCurve(to: CGPoint(x: 294, y: 700), control1: CGPoint(x: 384, y: 310), control2: CGPoint(x: 298, y: 470))
        shield.closeSubpath()

        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
        ctx.setLineWidth(44)
        ctx.setLineJoin(.round)
        ctx.addPath(shield)
        ctx.drawPath(using: .fillStroke)

        let check = CGMutablePath()
        check.move(to: CGPoint(x: 418, y: 505))
        check.addLine(to: CGPoint(x: 488, y: 435))
        check.addLine(to: CGPoint(x: 616, y: 585))
        ctx.setLineCap(.round)
        ctx.setLineWidth(50)
        ctx.addPath(check)
        ctx.strokePath()
    }

    let out = NSMutableData()
    guard let cgImg = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
        exit(1)
    }
    CGImageDestinationAddImage(dest, cgImg, nil)
    guard CGImageDestinationFinalize(dest) else { exit(1) }
    return out as Data
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    data.append(Data(bytes: &be, count: 4))
}

let chunks: [(String, Int)] = [("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024)]
var body = Data()
for (tag, sz) in chunks {
    let png = renderPNG(size: sz)
    body.append(tag.data(using: .ascii)!)
    appendUInt32BE(&body, UInt32(8 + png.count))
    body.append(png)
}

var icns = Data("icns".data(using: .ascii)!)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)
try icns.write(to: URL(fileURLWithPath: outPath))
SWIFT

  cat > "$STAGE_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh_CN</string>
        <string>en</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>AINetGuard</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.denszh.ainetguard</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AINetGuard</string>
    <key>CFBundleDisplayName</key>
    <string>AI NetGuard</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>10</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

  sign_app_bundle "$STAGE_APP"
  echo "Staged app ($TARGET_ARCH) at: $STAGE_APP"

  if [ "$DO_PACKAGE" -eq 1 ]; then
    mkdir -p "$DIST_DIR"
    local ZIP_PATH="$DIST_DIR/${APP_NAME}-v${VERSION}-macos-${ARCH_SLUG}.zip"
    rm -f "$ZIP_PATH"
    ditto -c -k --sequesterRsrc --keepParent "$STAGE_APP" "$ZIP_PATH"
    if [ "$DO_NOTARIZE" -eq 1 ]; then
      if [ -z "$CODESIGN_IDENTITY" ]; then
        if [ "$DO_NOTARIZE_EXPLICIT" -eq 1 ]; then
          echo "Error: --notarize requires a Developer ID Application signing identity." >&2
          exit 1
        fi
        echo "No Developer ID identity available, skipping notarization."
      else
        echo "Submitting $ZIP_PATH for Apple notarization (profile: $NOTARY_PROFILE)..."
        xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
        echo "Stapling notarization ticket to $STAGE_APP..."
        xcrun stapler staple "$STAGE_APP"
        rm -f "$ZIP_PATH"
        ditto -c -k --sequesterRsrc --keepParent "$STAGE_APP" "$ZIP_PATH"
        spctl --assess --type execute --verbose=2 "$STAGE_APP" || true
      fi
    fi
    echo "Packaged zip at: $ZIP_PATH"
  fi

  if [ "$DO_INSTALL" -eq 1 ] && [ "$TARGET_ARCH" = "$(uname -m)" ]; then
    mkdir -p "$INSTALL_DIR"
    rm -rf "$INSTALL_APP"
    cp -R "$STAGE_APP" "$INSTALL_APP"
    sign_app_bundle "$INSTALL_APP"
    echo "Installed app at: $INSTALL_APP"
  fi
}

if [ "$PACKAGE_ALL" -eq 1 ]; then
  build_for_arch "arm64"
  build_for_arch "x86_64"
else
  build_for_arch "$ARCH"
fi
