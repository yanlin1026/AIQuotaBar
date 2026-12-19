#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
swiftc "${SWIFT_FLAGS[@]}" Sources/AIQuotaBar/ClaudeUsage.swift Sources/ClaudeStatus/main.swift -o build/claude-status-test
swiftc "${SWIFT_FLAGS[@]}" Sources/AIQuotaBar/{Models,ClaudeUsage,ClaudeIntegration,CodexProvider,OpenAICosts,OpenAIBilling,QuotaMonitor,Keychain,StatusBarLabel}.swift \
  Tests/*.swift -o build/model-tests
build/model-tests
