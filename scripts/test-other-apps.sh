#!/bin/bash
# Lets AgentX's code use a small test app through Accessibility, the way Claude would.
# The terminal you run this in needs Accessibility (System Settings › Privacy & Security).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d)"
trap 'pkill -f "$WORK/Fixture.app" 2>/dev/null || true; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/Fixture.app/Contents/MacOS"
cat > "$WORK/Fixture.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>test.fixture.OtherApp</string>
<key>CFBundleName</key><string>Fixture</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
xcrun swiftc -o "$WORK/Fixture.app/Contents/MacOS/Fixture" scripts/fixtures/OtherApp.swift
codesign -s - "$WORK/Fixture.app" 2>/dev/null
open -g "$WORK/Fixture.app"
AGENTX_FIXTURE_APP=1 swift test --package-path AgentXKit --filter OtherAppLiveTests
