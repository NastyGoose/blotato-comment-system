# ADR 0014 — Husky hooks: repo-wide (no `lint-staged`), and `set -e` to fail fast

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-14 (Husky git hooks)

## Context

TASK-14 needed to decide how much of the local gate to run at `pre-commit` time (all of it vs. only fast
checks, repo-wide vs. staged-files-only) and how the hook scripts themselves should behave on a failing step.

## Decision

1. **`pre-commit` runs `pnpm format` + `pnpm lint` repo-wide, not scoped via `lint-staged`.** At this repo's
   current size (36 files), both commands complete in single-digit milliseconds — `lint-staged` would add a
   dependency and a config file to save time that isn't currently being spent.
2. **`pre-push` runs `pnpm typecheck` + `pnpm test`** — the slower checks, appropriate at push time rather
   than on every commit.
3. **Both hook scripts start with `set -e`.** Without it, a failing `pnpm typecheck` in `pre-push` did not
   abort the script under `sh`; the hook's overall exit code came from whichever command ran last
   (`pnpm test`), so a real type error was silently masked as a passing hook the first time this was tested.

## Alternatives considered

- **`lint-staged`, scoping `pre-commit` to staged files only.** Rejected for now — real cost (a new
  dependency + config) with no real benefit yet at this codebase's size. Revisit if `pnpm format`/`pnpm lint`
  ever become slow enough that full-repo runs on every commit are annoying.
- **No `set -e`, relying on each command's own exit code propagating.** This was the first draft, and it was
  wrong: a `sh` script's exit status is its *last* command's exit status by default, not the first failure's
  — discovered by deliberately breaking `typecheck` and observing the hook still report success. `set -e`
  (abort on first non-zero) was the fix, verified by re-running all four break/pass scenarios afterward.

## Consequences

- A future contributor relying on "the hook passed" as proof both `typecheck` and `test` succeeded can now
  actually trust that — before this fix, a passing hook only proved the *last* command in the script
  succeeded.
- If this repo grows into a multi-package/turborepo shape, `lint-staged` (and likely `lefthook`, the kit's own
  heavier tool this project already deliberately skipped) becomes worth revisiting — not a concern at this
  scope today.
- Verification detail (the specific break/pass runs for each hook) is in `roadmap/tasks/TASK-14-husky-hooks.md`'s
  `## Result` — this ADR covers the decision and the bug, not the full verification transcript.
