#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

mkdir -p bin

echo "==> Building maildeck (host)..."
go build -trimpath -ldflags="-s -w" -o bin/maildeck ./cmd/maildeck
chmod +x bin/maildeck

if [[ "${1:-}" == "--all" ]]; then
    echo "==> Cross-compiling release targets..."
    GOOS=darwin  GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o bin/maildeck-darwin-arm64 ./cmd/maildeck
    GOOS=darwin  GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o bin/maildeck-darwin-amd64 ./cmd/maildeck
    GOOS=linux   GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o bin/maildeck-linux-amd64 ./cmd/maildeck
    GOOS=windows GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o bin/maildeck-windows-amd64.exe ./cmd/maildeck
fi

echo "==> Done:"
ls -lh bin/
