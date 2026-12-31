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
- `scripts/coverage.sh` measures unit test line coverage and fails below 80%; it needs Docker.
- `scripts/api-docs.sh` builds the API documentation in `_site/`.
- `scripts/hooks-test.sh` runs the shared hook tests.
- `scripts/verify-deploy.sh <base-url> <commit-sha>` waits for production to run the expected commit or one with the same site files.
- `.claude/receipt-check.sh` runs formatting, build, and all tests.
- `scripts/shared-page.sh check` checks the shared page copy.
- `scripts/smoke-image.sh reversizig` checks a built Docker image.

## Architecture

`src/domain/` contains the board, rules, CPU, and game state. `src/usecase/` runs game operations. `src/adapter/` translates requests and builds replies. `src/infrastructure/` serves HTTP routes, assets, sessions, and cookies. `src/web.zig` defines the HTTP boundary.

Agent rules are in `.agents/rules/` and `.claude/rules/zig.md`. Agent skills are in `.claude/skills/`, including `land-pr` and `mutation-proof`.

The session store is in memory. After a restart, the game is restored from the browser's game cookie. Keep dependencies pointed inward: infrastructure to adapter to usecase to domain.

The authoritative page and server contract is [reversigo's `docs/page-server-contract.md`](https://github.com/yuta-yoshinaga/reversigo/blob/develop/docs/page-server-contract.md).

`public/` is a copy of the shared page. Do not edit it here. Make page changes in reversigo, then sync the shared page using `scripts/shared-page.sh`.

`tests/golden/` records the behavior of reversigo v1.9.3 (102 games, 8,092 steps, made by `tests/golden/generate.sh`). Do not change expected results to match an implementation. Keep `tests/golden.zig` and `tests/golden/` unchanged. The CI Coverage job requires at least 80% line coverage; `scripts/coverage.sh` excludes test lines and `src/main.zig` from measurement.

Zig's version is not updated by Renovate, so manually keep the version and SHA-256 in `Dockerfile`, both Zig-installing jobs in `ci.yml`, and the job in `api-docs.yml`, and the version in `README.md` and `CLAUDE.md`, in sync.

`.github/workflows/api-docs.yml` builds documentation from the `///` and `//!` comments with Zig's standard documentation generator, and publishes it at https://yuta-yoshinaga.github.io/reversizig/ on every push to `develop`. A file or public declaration without a description fails the build.

## Shared hooks

The files in `.claude/hooks/shared-hooks.manifest` are exact copies from go_trumpcards, at the commit in `scripts/shared-hooks.conf`. CI fails when a copy differs. Change them in go_trumpcards, then run `scripts/shared-hooks.sh sync <SHA>` here with a commit of its `develop`. Run `scripts/hooks-test.sh` after changing `.claude/` or `.agents/`.

## Testing

Run the relevant Zig test step after changes. Use `scripts/shared-page.sh check` after page-related changes. CI builds and smoke tests the Docker image and runs the shared page browser tests against this server.

## Git workflow

`develop` is the default branch and the target for pull requests. A push to `master` deploys production and creates a GitHub Release. Pushes, pull requests, and merges require an explicit instruction in the current session.

The Verify Deploy workflow checks production after pushes to `master` and daily. Render deploys `master` using the root Dockerfile. The service is `reversizig`, its health check is `/`, and its Build Filter is `Dockerfile, .dockerignore, build.zig, build.zig.zon, src/**, public/**`. When adding a file used by the image, add it to this list and to Render's Build Filter. When changing Render's Build Filter, update `scripts/verify-deploy.sh` to keep its site file list in sync.

`/version` returns the commit that is running.

## Commit message format

Use Conventional Commits: `<type>[optional scope]: <description>`. Use a short, lowercase, imperative description without a period. Common types are `feat`, `fix`, `refactor`, `perf`, `docs`, `test`, `ci` and `chore`.

## Core principles

- Keep Zig behavior aligned with the Go golden records.
- Use only Zig's standard library; do not add external dependencies.
- Keep the shared page unchanged in this repository; update it in reversigo and sync its release tag.
- Preserve the page and server contract when changing the HTTP interface or cookies.
