#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/window-integration
xcrun swiftc -swift-version 6 -module-cache-path "$PWD/.build/fixture-module-cache" \
  Sources/KeyChord/Models.swift Sources/KeyChord/ApplicationSwitcher.swift Sources/KeyChord/WindowSwitcher.swift Sources/KeyChord/WorkspaceSwitcher.swift \
  Sources/KeyChord/HotKeyManager.swift Sources/KeyChord/UsageStatistics.swift Sources/KeyChord/ShortcutRecorder.swift \
  Tests/WindowIntegration/main.swift -o .build/window-integration/WindowIntegration
.build/window-integration/WindowIntegration "$@"
