#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
swift build -c release --product PulseGuard
bin_dir="$(swift build -c release --show-bin-path)"
dist="$PWD/.build/package"
app="$dist/Codex Pulse.app"
iconset="$dist/Pulse.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers" "$iconset"
install -m 755 "$bin_dir/CodexPulse" "$app/Contents/MacOS/CodexPulse"
install -m 755 "$bin_dir/PulseGuard" "$app/Contents/Helpers/PulseGuard"
# Remove the build machine's paths before signing the distributable binaries.
strip -S "$app/Contents/MacOS/CodexPulse" "$app/Contents/Helpers/PulseGuard"
codesign --force --sign - --options runtime --identifier local.codexpulse.guard "$app/Contents/Helpers/PulseGuard"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
install -m 644 Resources/Composer.js "$app/Contents/Resources/Composer.js"
install -m 644 Resources/Dashboard.html "$app/Contents/Resources/Dashboard.html"
install -m 644 LICENSE "$app/Contents/Resources/LICENSE"
./scripts/build-stats.sh "$app/Contents/Helpers/PulseStats" "$app/Contents/Resources/LICENSE"
codesign --force --sign - --options runtime --identifier local.codexpulse.stats "$app/Contents/Helpers/PulseStats"
swift scripts/icon.swift "$iconset"
iconutil -c icns -o "$app/Contents/Resources/Pulse.icns" "$iconset"
codesign --force --sign - --options runtime --identifier local.codexpulse.monitor "$app"
codesign --verify --strict --deep "$app"
printf '%s\n' "$app"
