#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
VERSION="1.3.14"
mkdir -p dist dist/cli dist/arm64/cli ../dist

echo "==> Running unit tests..."
go test -v ./...

echo "==> Running Windows amd64/arm64 static vet..."
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go vet ./...
GOOS=windows GOARCH=arm64 CGO_ENABLED=0 go vet ./...

WINRES_BIN=""
if command -v go-winres >/dev/null 2>&1; then
  WINRES_BIN="$(command -v go-winres)"
elif [ -x "$HOME/go/bin/go-winres" ]; then
  WINRES_BIN="$HOME/go/bin/go-winres"
fi

if [ -n "$WINRES_BIN" ]; then
  echo "==> Embedding Windows icon, manifest & version resources ($WINRES_BIN)..."
  "$WINRES_BIN" make --in winres/winres.json --arch amd64,arm64 --product-version "${VERSION}.0" --file-version "${VERSION}.0" --out cmd/ai-netguard/rsrc
else
  echo "==> Warning: go-winres not found; building without embedded .syso icon"
fi

echo "==> Building Windows amd64 Desktop App (AI-NetGuard.exe)..."
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags="-H=windowsgui -s -w" -o dist/AI-NetGuard.exe ./cmd/ai-netguard

echo "==> Building Windows amd64 CLI (cli/ai-netguard.exe)..."
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o dist/cli/ai-netguard.exe ./cmd/ai-netguard

echo "==> Building Windows arm64 Desktop App & CLI..."
CGO_ENABLED=0 GOOS=windows GOARCH=arm64 go build -trimpath -ldflags="-H=windowsgui -s -w" -o dist/arm64/AI-NetGuard.exe ./cmd/ai-netguard
CGO_ENABLED=0 GOOS=windows GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o dist/arm64/cli/ai-netguard.exe ./cmd/ai-netguard

cat > dist/使用说明.txt <<'TXT'
AI NetGuard Windows 使用说明
============================
1. 日常使用：直接双击运行本目录下的 AI-NetGuard.exe（无黑框原生桌面窗口 + 右下角系统托盘常驻）。
2. 命令行/Agent 工具：cli\ai-netguard.exe（可在 PowerShell 中运行 cli\ai-netguard.exe install-cli 注册全局命令）。
3. 关闭窗口后软件会最小化到系统托盘继续在后台防漏保护；如需彻底退出请右键托盘图标选择「退出 AI NetGuard」。
TXT
cp dist/使用说明.txt dist/arm64/使用说明.txt

echo "==> Packaging clean portable zips in ../dist/..."
rm -f "../dist/AINetGuard-v${VERSION}-windows-amd64-portable.zip" "../dist/AINetGuard-v${VERSION}-windows-arm64-portable.zip"
(cd dist && zip -r -q "../../dist/AINetGuard-v${VERSION}-windows-amd64-portable.zip" AI-NetGuard.exe 使用说明.txt cli/ai-netguard.exe)
(cd dist/arm64 && zip -r -q "../../../dist/AINetGuard-v${VERSION}-windows-arm64-portable.zip" AI-NetGuard.exe 使用说明.txt cli/ai-netguard.exe)

echo "==> Done! Artifacts:"
ls -lh dist/AI-NetGuard.exe dist/cli/ai-netguard.exe ../dist/AINetGuard-v${VERSION}-windows-*.zip
