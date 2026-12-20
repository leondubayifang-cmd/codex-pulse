#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$PWD/.build/windows-x64"
dotnet publish Windows/Pulse.Windows -c Release -r win-x64 --self-contained true \
    -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:EnableCompressionInSingleFile=true -p:DebugType=none -p:DebugSymbols=false -o "$dir"
GOOS=windows GOARCH=amd64 ./scripts/build-stats.sh "$dir/PulseStats.exe" "$dir/LICENSE"
printf '%s\n' "$dir"
