---
name: mutation-proof
description: Check that a focused Zig test detects a one-literal mutation and restore the source bytes exactly.
allowed-tools: Read, Grep, Glob, Bash
argument-hint: "<file> <old-literal> <new-literal> -- <test command...>"
---

# Mutation Proof

Use a small change that should break a real assertion. This example changes a one-off literal in this repository and runs its focused test:

```bash
bash .claude/skills/mutation-proof/scripts/mutate.sh src/domain/board.zig 'board_size > 20' 'board_size > 19' -- zig build test --summary all
```

The old literal must occur exactly once. The script restores the original bytes, including CRLF, before the baseline run. It reads Zig's `zig build test --summary all` line `run test 55 pass, 1 fail (56 total)` and standalone `zig test` summaries such as `All 11 tests passed.` and `8 passed; 0 skipped; 3 failed.`. Skipped tests do not count as executed. A test that `zig build test` reports as `crash` or `timeout` counts as failed. `zig test` prints no summary after a panic, so that is `INCONCLUSIVE`. Compile errors are `INCONCLUSIVE`. `PROVEN` requires at least one executed test and at least one failure after mutation, then a successful restored run. A successful mutated command with tests executed is `NOT PROVEN`. Zero executed tests, or a mutated command that fails without a failed test, is `INCONCLUSIVE`. A failed restored command is `BROKEN BASELINE`. All outcomes except `PROVEN` exit 1. An ambiguous literal exits 3 without editing the file.
