#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
cache="${TEST_BUILD:-$PWD/build}"
mkdir -p "$cache"
cache="$(cd "$cache" && pwd)"
xcrun clang -O2 -fsanitize=address,undefined -framework CoreAudio Tests/render_test.c Sources/Render.c -o "$cache/render_test"
"$cache/render_test"
xcrun clang -target "$(uname -m)-apple-macos14.4" -O2 -c Sources/Render.c -o "$cache/test_render.o"
xcrun swiftc -target "$(uname -m)-apple-macos14.4" -module-cache-path "$cache/Modules" -import-objc-header Sources/Render.h Sources/Audio.swift Sources/Mixer.swift Tests/ownership.swift "$cache/test_render.o" -o "$cache/ownership"
"$cache/ownership" "$@"
