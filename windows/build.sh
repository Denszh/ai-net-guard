#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
mkdir -p dist

echo "==> Running unit tests..."
go test -v ./...

echo "==> Running Windows amd64/arm64 static vet..."
GOOS=windows GOARCH=amd64 go vet ./...
GOOS=windows GOARCH=arm64 go vet ./...

echo "==> Building dist/ai-netguard-windows-amd64.exe..."
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o dist/ai-netguard-windows-amd64.exe ./cmd/ai-netguard

echo "==> Building dist/ai-netguard-tray-windows-amd64.exe (GUI windowless tray)..."
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags="-H=windowsgui -s -w" -o dist/ai-netguard-tray-windows-amd64.exe ./cmd/ai-netguard

echo "==> Building dist/ai-netguard-windows-arm64.exe..."
CGO_ENABLED=0 GOOS=windows GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o dist/ai-netguard-windows-arm64.exe ./cmd/ai-netguard

echo "==> Done! Artifacts:"
ls -lh dist/
