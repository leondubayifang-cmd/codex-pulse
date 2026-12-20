#!/bin/bash
# Build the offline engine and collect license notices for the modules actually linked.
set -euo pipefail
cd "$(dirname "$0")/../Engine"
output="$1"
notices="$2"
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
