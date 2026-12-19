#!/bin/bash
# 生成 Resources/AppIcon.icns（AIQuotaBar 图标）。
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
mkdir -p build/icon
swiftc "${SWIFT_FLAGS[@]}" scripts/make-icon.swift -o build/icon/make-icon
build/icon/make-icon build/icon
iconutil -c icns build/icon/AppIcon.iconset -o Resources/AppIcon.icns
echo "已生成 $PWD/Resources/AppIcon.icns"
