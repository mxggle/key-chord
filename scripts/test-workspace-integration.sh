#!/bin/zsh
# Live workspace checks against the disposable Window Fixture only (build it with
# scripts/build-window-fixture.sh and open it first). Needs Accessibility for the
# process running this script; exits 77 without prompting if it is missing.
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/workspace-integration
xcrun swiftc -swift-version 6 -module-cache-path "$PWD/.build/fixture-module-cache" \
  Sources/KeyChord/Models.swift Sources/KeyChord/ApplicationSwitcher.swift Sources/KeyChord/WindowSwitcher.swift \
  Sources/KeyChord/WorkspaceSwitcher.swift \
  Tests/WorkspaceIntegration/main.swift -o .build/workspace-integration/WorkspaceIntegration
.build/workspace-integration/WorkspaceIntegration "$@"
