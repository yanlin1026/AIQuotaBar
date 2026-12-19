#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/module-cache build/AIQuotaBar.app/Contents/MacOS
source scripts/swift-env.sh
swiftc "${SWIFT_FLAGS[@]}" -O Sources/AIQuotaBar/ClaudeUsage.swift Sources/ClaudeStatus/main.swift \
  -o build/AIQuotaBar.app/Contents/MacOS/claude-status
codesign --force --sign - build/AIQuotaBar.app/Contents/MacOS/claude-status
swiftc "${SWIFT_FLAGS[@]}" -O \
  Sources/AIQuotaBar/*.swift -o build/AIQuotaBar.app/Contents/MacOS/AIQuotaBar
cp Resources/Info.plist build/AIQuotaBar.app/Contents/Info.plist
mkdir -p build/AIQuotaBar.app/Contents/Resources
cp Resources/AppIcon.icns build/AIQuotaBar.app/Contents/Resources/AppIcon.icns
codesign --force --sign - build/AIQuotaBar.app
codesign --verify --strict build/AIQuotaBar.app
echo "构建完成：$PWD/build/AIQuotaBar.app"
