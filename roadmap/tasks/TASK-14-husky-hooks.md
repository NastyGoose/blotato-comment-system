---
id: TASK-14
title: Add Husky git hooks enforcing the local gate
status: done
priority: medium
depends_on: [TASK-1]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Add Husky-managed git hooks so the local gate can't be quietly skipped before code lands — a much smaller,
single-package-appropriate version of the `.claude/` kit's own lefthook-based enforcement described in
`.claude/orchestration/WORKFLOW.md`, which this project's `docs/reuse-from-claude-kit.md` already decided
not to stand up in full.

## Acceptance criteria

- `husky` added as a dev dependency, initialized via its standard setup (`.husky/` directory, a `prepare`
  script in `package.json` so hooks install automatically on `pnpm install`).
- `pre-commit` hook: runs the fast checks (`pnpm format`, `pnpm lint`). Consider scoping this to staged files
  only via `lint-staged` so commits stay fast as the codebase grows — a reasonable call either way, just
  state the trade-off if you skip it rather than silently leaving it repo-wide.
- `pre-push` hook: runs the slower checks (`pnpm typecheck`, `pnpm test`) — appropriate at push time, not
  every commit.
- Briefly document the hook behavior (a short paragraph in the README is enough) so someone running `git
  commit`/`git push` isn't surprised by hook output or a blocked commit.
- Verify the hooks actually fire: make a trivial change that should fail lint (or a failing test), confirm
  the relevant hook blocks the commit/push, then revert the deliberate breakage. Report this verification —
  don't just assert the hook files exist.

## Notes / pointers

- Process tooling, not product code — don't touch `src/` or existing tests.
- Keep it proportional to a single-package take-home: no lefthook, no multi-package/turbo wiring — that
  heavier machinery is exactly what this project already deliberately skipped
  (`docs/reuse-from-claude-kit.md`).

## Result

`husky` + `prepare` script + `.husky/pre-commit` (`format`+`lint`) and `.husky/pre-push`
(`typecheck`+`test`), verified by invoking the scripts directly (no real commits/pushes, per this session's
commit policy) — both a clean-tree pass and a deliberate break-then-revert for each hook, confirming they
actually fire and block. Caught and fixed a real bug during that verification: the first draft had no `set
-e`, so a failing `typecheck` in `pre-push` didn't abort the script and the hook's exit code came from
whichever command ran last, silently masking the failure — fixed and re-verified. Decided against
`lint-staged` (repo-wide format/lint already completes in single-digit ms at this size); both decisions
recorded as ADR 0014. README documents the hook behavior. Gate green: `pnpm format && pnpm lint && pnpm
typecheck && pnpm test` (86 tests passing).
