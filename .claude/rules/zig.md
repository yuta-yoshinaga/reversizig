---
globs: ["**/*.zig"]
---
# Zig Development Rules

- Format Zig files with `zig fmt`.
- Run all checks with `.claude/receipt-check.sh`. Zig has no clippy equivalent.
- Follow TDD: write a failing test, make it pass, then refactor.
- Run unit tests with `zig build test`; these are `test` blocks under `src/`. Run `zig build test-web` and `zig build test-golden` for the tests under `tests/`.
- Dependencies point inward: infrastructure -> adapter -> usecase -> domain.
- Keep tests deterministic by replacing randomness with `Picker`.
- Do not change `tests/golden.zig` or `tests/golden/` expected values to match an implementation.
- Keep line coverage at 80% or higher with `scripts/coverage.sh`.
