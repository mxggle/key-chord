#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
APP_PATH="$PWD/.build/KeyChord Window Fixture.app"
mkdir -p "$APP_PATH/Contents/MacOS"
xcrun swiftc -swift-version 6 -module-cache-path "$PWD/.build/fixture-module-cache" Tests/WindowFixture/main.swift -o "$APP_PATH/Contents/MacOS/WindowFixture"
cat > "$APP_PATH/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.harry.keychord.window-fixture</string>
<key>CFBundleExecutable</key><string>WindowFixture</string>
<key>CFBundleName</key><string>KeyChord Window Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP_PATH"
print "Fixture created: $APP_PATH"
