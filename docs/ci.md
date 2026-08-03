# CI setup

`.github/workflows/ci.yml` — the CI-side mirror of the local gate `.husky/pre-commit` +
`.husky/pre-push` already enforce (TASK-14), running on every `push` to `main` and every `pull_request`. Two
jobs, one blocking and one not; see ADR [0015](decisions/0015-ci-pipeline-e2e-non-blocking.md) for the
reasoning, this doc for the mechanics.

## `gate` — blocking

Runs on every push/PR, no external services:

1. `actions/checkout@v4`
2. `pnpm/action-setup@v4` (pnpm 8, matching `pnpm-lock.yaml`'s `lockfileVersion: '6.0'`)
3. `actions/setup-node@v4` (Node 20, matching `package.json`'s `engines.node: ">=20"`, with pnpm-aware
   dependency caching)
4. `pnpm install --frozen-lockfile`
5. `pnpm format:check` → `pnpm lint` → `pnpm typecheck` → `pnpm test`

Same four checks as the local gate (`pnpm format && pnpm lint && pnpm typecheck && pnpm test`), run as
separate steps so a failure is attributed to the right one in the Actions UI. `pnpm test` already runs fully
against PGlite/fakes (see `docs/e2e-testing.md`), so this job needs no database, container, or other
external service — it's the fast, always-blocking check.

### `format:check`, not `format`

`pnpm format` (`biome format --write .`) mutates files — reusing it as-is in CI would silently reformat and
then report success even when a PR's formatting was wrong. `package.json` adds a dedicated `format:check`
script (`biome format .`, no `--write`): Biome's formatter defaults to check-only/dry-run when `--write` is
omitted, reporting non-zero and printing the diff without touching any file. Verified locally (`pnpm exec
biome format .` exits `0` on a clean tree; introducing a formatting violation makes it exit non-zero without
writing the fix) — see ADR 0015 for why `biome ci` (the all-in-one formatter+linter+import-sort command) was
considered and not used here.

## `e2e` — non-blocking

Runs after `gate`, on the same triggers, but `continue-on-error: true` at the job level: its outcome never
fails the overall workflow run, though it still executes and its pass/fail is visible in the checks list for
every push/PR.

Steps: checkout, pnpm/Node setup (same as `gate`), `pnpm install --frozen-lockfile`, then just `pnpm
test:e2e`. No `services:` block, no manual `docker compose up`, no Playwright browser install:

- **Postgres bring-up is already handled by `e2e/global-setup.ts`** (TASK-11), which runs `docker compose
  run --rm -d --name blotato-postgres-e2e -p 55432:5432 postgres` itself — reusing `docker-compose.yml`'s
  `postgres` service definition (image, env, the `/docker-entrypoint-initdb.d` migration mount), republished
  on port 55432. That script is what `playwright test` invokes as its `globalSetup`, so `pnpm test:e2e` is
  the entire job; there is nothing else for the workflow to bring up.
- **GitHub-hosted `ubuntu-latest` runners ship Docker Engine and the Compose v2 plugin preinstalled**, so
  `docker compose run` works with no extra setup step.
- **The local port-conflict workaround (port 55432 instead of 5432) is not something CI needs to solve
  differently.** `e2e/global-setup.ts` always publishes to port 55432 (`PG_HOST_PORT`, overridable via
  `E2E_PG_PORT`) regardless of environment — that choice was made to dodge an unrelated container
  (`payments-be-db-1`) bound to 5432 on the local dev machine (ADR 0013), not because port 5432 itself is
  ever unavailable on a fresh GitHub runner. Since the same script runs unchanged in CI, whether 5432 happens
  to be free on the runner is moot: nothing in this workflow touches port 5432 either way.
- **No Playwright browser install step.** `playwright.config.ts` uses API-request-only mode
  (`playwright.request`, no `page`/browser context anywhere in `e2e/`) — there is no browser to install.

### Why non-blocking

A container-startup-plus-real-network-I/O tier is slower and has more moving parts (Docker daemon
availability, image pull, container health) than the PGlite-backed `gate` job — exactly the profile that
should never gate a PR by itself (this is also `docs/e2e-testing.md`'s and TASK-15's own stated default). A
job-level `continue-on-error: true` was chosen over a separate workflow file or a manual/scheduled trigger:
it keeps the e2e result visible on every PR (unlike a schedule-only run, which could go stale for days
before anyone notices a break) while guaranteeing it can never flip the workflow's overall conclusion to
failure, without the duplication of a second workflow file repeating the same checkout/setup steps.

## What's out of scope

No deploy step, no branch-protection configuration (a GitHub repo setting, not a workflow file, and moot
until this repo has an actual remote — TASK-8's remaining submission steps). Genuinely minimal, per TASK-15.

## Validating this workflow without a remote

This repo has no GitHub remote yet (TASK-8), so no real Actions run could be triggered. Validated instead by:

- Parsing `.github/workflows/ci.yml` as YAML and confirming its structure.
- Running it through `@action-validator/cli` (schema-validates GitHub Actions workflow YAML) — no errors.
- Running every command the workflow invokes locally: `pnpm install --frozen-lockfile`, `pnpm format:check`,
  `pnpm lint`, `pnpm typecheck`, `pnpm test`, and `pnpm test:e2e` — all green (see
  `roadmap/tasks/TASK-15-ci-cd-pipeline.md`'s `## Result` for the transcript).
