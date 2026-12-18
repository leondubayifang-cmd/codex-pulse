#!/bin/bash
# Exercise the launcher against an isolated mock executable. Never open ChatGPT.
set -euo pipefail
cd "$(dirname "$0")/.."
sandbox="$(mktemp -d)"
trap 'rm -f "$sandbox/port" "$sandbox/guard" "$sandbox/desktop" "$sandbox/check" "$sandbox/link" "$sandbox/other" && rmdir "$sandbox"' EXIT
flags=(-mmacosx-version-min=14.0 -Wall -Wextra -Werror -I Sources/PulseLaunch/include)
clang "${flags[@]}" Sources/PulseGuard/main.c -o "$sandbox/guard"
clang "${flags[@]}" scripts/fixtures/mock-desktop.c -o "$sandbox/desktop"
clang "${flags[@]}" Sources/PulseLaunch/PulseLaunch.c scripts/fixtures/launch-check.c -o "$sandbox/check"
# Normal exit, held endpoints, half close, descriptor collisions, failed spawn, FD exhaustion.
for test_case in Q H D C F E; do
    "$sandbox/check" "$sandbox/desktop" "$sandbox/guard" "$test_case"
done
echo "PASS · desktop and guard lifecycle"

# Both sides authenticate the running code and reject identical copies in a different location.
clang "${flags[@]}" Sources/PulseLaunch/LocalLink.c scripts/fixtures/local-link-check.c \
    -framework Security -framework CoreFoundation -o "$sandbox/link"
codesign --force --sign - --options runtime --identifier local.codexpulse.link-test "$sandbox/link"
cp "$sandbox/link" "$sandbox/other"
"$sandbox/link" "$sandbox/other"

# Only an eligible signed host's explicitly declared listener may be reused.
clang "${flags[@]}" scripts/fixtures/desktop-port-check.c \
    -framework Security -framework CoreFoundation -o "$sandbox/port"
"$sandbox/port"
