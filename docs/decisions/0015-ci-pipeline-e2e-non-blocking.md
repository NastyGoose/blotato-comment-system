# ADR 0015 — CI: a blocking base gate, a non-blocking e2e job, `format:check` over `format`

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-15 (CI/CD pipeline)

## Context

TASK-15 needed a GitHub Actions workflow mirroring TASK-14's local gate (`pnpm format && pnpm lint && pnpm
typecheck && pnpm test`). Three decisions had to be made: how to run `format` in CI without silently writing
fixes and passing anyway, whether/how to wire TASK-11's Playwright e2e tier (already done, along with
TASK-13's Compose Postgres, by the time this task was picked up), and how to bring up Postgres for that e2e
job without either duplicating `e2e/global-setup.ts`'s own bring-up logic or fighting it.

## Decision

1. **Add a `format:check` script (`biome format .`, no `--write`)** rather than reusing `pnpm format`
   (`biome format --write .`) in CI. Biome's formatter defaults to check-only when `--write` is omitted:
   non-zero exit and a printed diff, no file mutation — verified locally against both a clean tree (exit `0`)
   and a deliberately misformatted file (non-zero, file left untouched).
2. **Two jobs: `gate` (blocking) and `e2e` (non-blocking via `continue-on-error: true`)**, both on
   `push`/`pull_request`, `e2e` gated on `needs: gate` so it doesn't waste runner time on real Postgres/Docker
   work when the fast checks already failed.
3. **The `e2e` job runs nothing but `pnpm test:e2e`** — no GitHub Actions native `services:` Postgres block,
   no manual `docker compose up -d postgres` step. `e2e/global-setup.ts` (TASK-11) already brings up its own
   disposable Postgres via `docker compose run --rm -d -p 55432:5432 postgres`, reusing
   `docker-compose.yml`'s `postgres` service definition. Since GitHub-hosted `ubuntu-latest` runners ship
   Docker + Compose v2 preinstalled, that script runs unchanged in CI; adding a native `services:` block would
   either duplicate the bring-up or fight it (two Postgres instances, one unused).

## Alternatives considered

- **GitHub Actions' native `services:` block for Postgres**, instead of letting `e2e/global-setup.ts` bring
  its own up via Compose. Rejected: `services:` containers are keyed to a fixed image/port/env declared in
  the workflow file, which would either duplicate `docker-compose.yml`'s service definition in a second place
  (image, env, the `/docker-entrypoint-initdb.d` migration mount) or require editing
  `e2e/global-setup.ts`/`shared.ts` to point at a `services:`-provided host/port instead of the one it starts
  itself — out of this task's scope (TASK-15's own brief: read TASK-11/13's files, don't edit them) and pure
  duplication for no behavioral gain, since the script already works unchanged on a GitHub runner.
- **Republishing Postgres on port 5432 in CI** (i.e., editing or bypassing `e2e/global-setup.ts`'s hard-coded
  55432) on the premise that a clean GitHub runner has nothing squatting on 5432, unlike the local dev
  machine. Rejected after verification: the port-conflict workaround in `e2e/global-setup.ts` (ADR 0013) is a
  constant regardless of environment — the script always publishes to 55432 whether run locally or in CI — so
  there is no local-only workaround to strip out for CI; the same script simply runs the same way everywhere,
  and no file needed to change either way.
- **`biome ci`** (Biome's single all-in-one formatter+linter+import-sort command) instead of separate
  `format:check`/`lint` steps. Rejected: it would collapse two of the local gate's four independently-named
  checks into one opaque step, losing the "which check failed" signal `.husky/pre-commit`'s split already
  established (ADR 0014) and that the `gate` job's separate steps preserve in the Actions UI.
- **A second workflow file gated on a manual/schedule trigger** for the e2e tier, instead of
  `continue-on-error: true` in the same workflow. Rejected: a schedule-only run could go stale for days before
  a break is noticed, and a fully separate file duplicates the checkout/pnpm/Node setup steps for no benefit
  over a single `continue-on-error: true` line — the chosen approach keeps e2e results visible on every PR
  while still guaranteeing they can never flip the workflow's overall conclusion to failure.

## Consequences

- A PR's required-check surface stays exactly the four fast checks (`format:check`, `lint`, `typecheck`,
  `test`) — no Postgres/Docker dependency on the path that blocks merges.
- The e2e job's result is still visible on every PR (not hidden behind a schedule), so a real regression
  there gets noticed promptly even though it can't block anything by itself; a human still has to notice and
  act on a red non-blocking job.
- If `e2e/global-setup.ts`'s Postgres bring-up mechanism ever changes (e.g. moving to a native `services:`
  block for some other reason), this workflow's `e2e` job needs no changes on its own — it only ever runs
  `pnpm test:e2e` and defers entirely to whatever that script does.
- Full command-level detail (exact commands, verification transcript) lives in `docs/ci.md` and
  `roadmap/tasks/TASK-15-ci-cd-pipeline.md`'s `## Result` — this ADR covers the decisions and their rejected
  alternatives, not the full transcript.
