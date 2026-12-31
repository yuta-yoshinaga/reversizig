# ReversiZig

## Overview

ReversiZig serves a browser Reversi game. The Zig server applies the game rules, chooses CPU moves, and returns drawing events to the shared page.

## Requirements

Use Zig 0.17.1 and the standard library only. Download the Linux x86_64 tarball from `https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz`, verify SHA-256 `3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a`, and extract it. Set `ZIG_GLOBAL_CACHE_DIR` to `.zig-cache/global` when building in a sandbox.

## Commands

- `PORT=8080 zig build run` starts the server from the repository root. `PORT` defaults to 80.
- `zig build test` runs unit tests.
- `zig build test-web` runs HTTP boundary tests.
- `zig build test-golden` compares behavior with the Go golden records.
- `.claude/receipt-check.sh` runs formatting, build, and all tests.
- `scripts/shared-page.sh check` checks the shared page copy.
- `scripts/smoke-image.sh reversizig` checks a built Docker image.

## Architecture

`src/domain/` contains the board, rules, CPU, and game state. `src/usecase/` runs game operations. `src/adapter/` translates requests and builds replies. `src/infrastructure/` serves HTTP routes, assets, sessions, and cookies. `src/web.zig` defines the HTTP boundary.

The session store is in memory. After a restart, the game is restored from the browser's game cookie. Keep dependencies pointed inward: infrastructure to adapter to usecase to domain.

`public/` is a copy of the shared page. Do not edit it here. Make page changes in reversigo, then sync the shared page using `scripts/shared-page.sh`.

`tests/golden/` records the behavior of reversigo v1.9.3 (102 games, 8,092 steps, made by `tests/golden/generate.sh`). Do not change expected results to match an implementation. Keep `tests/golden.zig` and `tests/golden/` unchanged. Coverage has not been measured.

## Testing

Run the relevant Zig test step after changes. Use `scripts/shared-page.sh check` after page-related changes. CI builds and smoke tests the Docker image and runs the shared page browser tests against this server.

## Core principles

- Keep Zig behavior aligned with the Go golden records.
- Use only Zig's standard library; do not add external dependencies.
- Keep the shared page unchanged in this repository; update it in reversigo and sync its release tag.
- Preserve the page and server contract when changing the HTTP interface or cookies.
- Write commit messages as conventional commits, such as `fix: keep the session of a slow player`.
