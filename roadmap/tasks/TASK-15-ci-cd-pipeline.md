---
id: TASK-15
title: Add a minimum CI/CD GitHub Actions pipeline
status: done
priority: medium
depends_on: [TASK-1]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

A minimal GitHub Actions workflow that runs the local gate on every push/PR — the CI-side equivalent of what
TASK-14's `pre-push` hook already checks locally, so `main` and every PR are verified the same way a human
running the gate would be. "Minimum" is deliberate: no deploy step, no branch-protection configuration (a
GitHub repo setting, not a workflow file, and moot until TASK-8's repo actually exists).

## Acceptance criteria

- `.github/workflows/ci.yml` (or similarly named), triggered on `push` (to `main`) and `pull_request`.
- Steps: checkout, set up pnpm + Node (matching the `engines.node` range in `package.json`), `pnpm install
  --frozen-lockfile`, then run format/lint/typecheck/test. Format must run in **check** mode in CI (fail if
  reformatting is needed), never write-and-pass silently — add a `format:check`-style script if Biome's CLI
  needs a separate flag for that, rather than reusing the write-mode `pnpm format` script as-is.
- No real Postgres or other external service required for this base job — `pnpm test` already runs fully
  against PGlite/fakes with no live DB, so the core CI job stays fast and simple.
- Explicitly decide and document whether/how TASK-11's Playwright e2e tier is included: the recommended
  default is a separate, non-blocking job (or a manual/scheduled trigger) so a slower or flakier
  Postgres-backed e2e run never blocks a PR on its own — state the reasoning either way rather than silently
  omitting it. If TASK-11/TASK-13 aren't done yet when this task is picked up, it's fine to land the base gate
  job now and leave a clearly-marked follow-up note for wiring the e2e job later.
- Briefly document the CI setup (README section or a short `docs/ci.md`) — what runs, what doesn't, and why.

## Notes / pointers

- Keep this genuinely minimal and honest about scope — no deploy target exists for this take-home
  (`docs/reuse-from-claude-kit.md`), so there is no deploy step to add.
- If TASK-11 (Playwright e2e) and TASK-13 (Docker Compose Postgres) are already done by the time this is
  picked up, it's fine — arguably better — to wire the e2e job for real using TASK-13's compose setup, rather
  than leaving a stub. Don't block this task's core (the base gate workflow) on that being true, though.

## Result

`.github/workflows/ci.yml`: a blocking `gate` job (checkout, pnpm 8 + Node 20, `pnpm install
--frozen-lockfile`, then `format:check`/`lint`/`typecheck`/`test` as separate steps) plus a non-blocking `e2e`
job (`continue-on-error: true`, gated on `needs: gate`) running `pnpm test:e2e` — TASK-11's own
`e2e/global-setup.ts` already brings up its own disposable Postgres via Docker Compose unchanged on a GitHub
runner, so no native `services:` block or edits to TASK-11's files were needed. Added `format:check` (`biome
format .`, no `--write`) so CI fails on unformatted code instead of silently reformatting and passing.
Verified every command locally (install, format:check, lint, typecheck, test, test:e2e all green) plus the
YAML's well-formedness via a parser and an Actions schema validator, since no real Actions run is possible
without a remote yet. Documented in `docs/ci.md`; decisions + rejected alternatives recorded in ADR 0015
(written by the subagent itself, matching the project's established ADR format — reviewed and accepted
as-is). Gate green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (86 tests passing).
