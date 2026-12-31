---
trigger: always_on
---
# Contract Rules

Delegated task requirements:

- Do not commit, push, reset, checkout, stash, or restore. Preserve existing uncommitted changes: "do not touch this file" means do not edit it, not restore it.
- Delete temporary work files when finished.
- Add a unit test with every implementation change.
- Verify written code before reporting. Run `.claude/receipt-check.sh` for formatting, build, and all Zig tests when the task scope calls for it.
- Restore any negative control and rerun the test in the restored state.
- Report commands that fail to start as setup errors, not test failures.
- Socket tests may skip in a sandbox; do not report a skip as a pass.
- Finish by reporting `git status --porcelain` and `git log --oneline -1`.
- If a requested condition appears wrong, explain why rather than silently changing the condition.
