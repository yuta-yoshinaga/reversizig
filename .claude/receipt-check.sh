#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if ! command -v zig >/dev/null 2>&1; then
    PATH="$HOME/.local/bin:$PATH"
    export PATH
fi

if [[ -z ${ZIG_GLOBAL_CACHE_DIR:-} ]]; then
    ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"
    export ZIG_GLOBAL_CACHE_DIR
fi

zig fmt --check build.zig build.zig.zon src tests
zig build
[[ ${1:-} == quick ]] || zig build test test-web test-golden
