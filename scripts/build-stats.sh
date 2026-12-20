#!/bin/bash
# Build the offline engine and collect license notices for the modules actually linked.
set -euo pipefail
cd "$(dirname "$0")/../Engine"
output="$1"
notices="$2"
# A clean macOS build machine may have only the Apple command line tools.
# Use a verified temporary Go SDK without changing the system installation.
if ! command -v go >/dev/null 2>&1; then
    case "$(uname -s)-$(uname -m)" in
        Darwin-arm64)
            arch=arm64
            digest=8b4ad658d0e26c675a8ea1577dd19720e0abaa71d1b74745fb780e271889674d ;;
        Darwin-x86_64)
            arch=amd64
            digest=2fe7122cfcb50fd1e41e804402900c9ff142bd00aa9e4ffaa0de4f0340b0b5e6 ;;
        *) echo 'Install Go 1.26 or later to build PulseStats.' >&2; exit 1 ;;
    esac
    sdk="$(mktemp -d "${TMPDIR:-/tmp}/pulse-go.XXXXXXXX")"
    trap 'rm -rf "$sdk"' EXIT
    echo "Downloading Go 1.26.12 for macOS $arch into a temporary directory" >&2
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 --max-time 240 \
        "https://go.dev/dl/go1.26.12.darwin-$arch.tar.gz" -o "$sdk/go.tar.gz"
    (cd "$sdk" && printf '%s  go.tar.gz\n' "$digest" | shasum -a 256 -c -)
    tar -xzf "$sdk/go.tar.gz" -C "$sdk"
    export GOROOT="$sdk/go" PATH="$sdk/go/bin:$PATH" GOTOOLCHAIN=local
fi
export CGO_ENABLED=0
flags="-s -w"
if [[ "$(go env GOOS)" == windows ]]; then flags+=" -H=windowsgui"; fi
go build -trimpath -buildvcs=false -ldflags="$flags" -o "$output" .
{
    printf '\n\nGo runtime\n\n'
    cat "$(go env GOROOT)/LICENSE"
    go list -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}}{{end}}{{end}}' . |
        LC_ALL=C sort -u | while read -r module version dir; do
        printf '\n\n%s %s\n\n' "$module" "$version"
        test -s "$dir/LICENSE"
        for license in "$dir"/LICENSE* "$dir"/SQLITE-LICENSE "$dir"/NOTICE; do
            if [[ -f "$license" ]]; then cat "$license"; printf '\n'; fi
        done
    done
} >> "$notices"
