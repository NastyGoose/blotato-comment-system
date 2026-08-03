# ADR 0013 — E2E tier: spawn the real process, isolate the port, encode a found bug rather than mask it

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-11 (Playwright e2e)

## Context

TASK-11 needed a fourth test tier proving the real process boots and talks to a real database over real
HTTP — something none of the existing three tiers (unit, PGlite-backed integration, `app.inject()`) can do by
construction. Three concrete decisions had to be made to build it: how to start the app under test, how to
get a real Postgres without colliding with an unrelated container already using the default port, and what
to do about a real bug the tier immediately found.

## Decision

1. **Spawn `src/index.ts` as a genuine child process** (`node <tsx-cli> src/index.ts`, `PORT=0`, real env
   vars), not an in-process import of `main()`'s logic. `NODE_ENV=production` is set only so the startup log
   is parseable plain JSON (the OS-assigned ephemeral port is only observable via that log line).
2. **Reuse TASK-13's Compose Postgres service definition, republished on a different host port for this run
   only** (`docker compose run --rm -d --name blotato-postgres-e2e -p 55432:5432 postgres`), rather than
   editing `docker-compose.yml`'s committed `5432:5432` mapping. This machine has an unrelated project's
   container (`payments-be-db-1`) already bound to 5432 — a coincidence of this environment, not a project
   fact worth hard-coding a permanent port change for.
3. **A bug the tier found on its first run is recorded and encoded, not silently patched or hidden.**
   `findCommentForTenant`'s ambiguous-column bug (see ADR-adjacent detail in
   `roadmap/tasks/TASK-16-fix-find-comment-for-tenant-ambiguous-column.md`) is out of this task's own scope to
   fix (infrastructure task, not a license to patch route/service/repository logic). The two affected
   scenarios use Playwright's `test.fail(...)`, asserting the *intended* behavior — so the suite reports green
   now, with two tracked, expected failures, and will self-flag (an unexpected pass) the moment the follow-up
   fix lands, which is the cue to remove the annotation.

## Alternatives considered

- **Import `main()`'s logic in-process** instead of spawning a child process. Rejected: it would still
  exercise real port binding and real SQL, but not a genuinely separate process re-running `loadEnv()`
  against its own environment and its own fresh module graph — the whole point of this tier is proving "the
  actual thing boots," and an in-process import shares the test runner's module cache and environment in a
  way the real deploy/dev workflow never does.
- **Edit `docker-compose.yml`'s committed port mapping** to dodge the local conflict. Rejected: that file is
  the project's own tracked infrastructure, meant to work the same way for every developer; permanently
  changing its port to work around one machine's unrelated container would be fixing a local, incidental
  problem in a way that ships to everyone else.
- **Silently skip or delete the two scenarios the bug broke**, or quietly loosen their assertions to match the
  broken behavior. Rejected outright: either would hide a real, production-breaking bug behind a
  green test run — exactly the failure mode a genuine e2e tier exists to prevent. `test.fail()` keeps the bug
  visible and trackable instead.

## Consequences

- The e2e suite's runtime cost (container start, process spawn, real network I/O) is real and deliberate —
  this is why it stays a separate `pnpm test:e2e` script, never folded into the default `pnpm test` gate (see
  `docs/e2e-testing.md`).
- `test.fail()`-marked scenarios need a human (or the next dispatch) to notice and remove the annotation once
  TASK-16 lands — an unexpected pass is Playwright's own signal for this, not a silent no-op.
- Full mechanism detail (exact commands, seeding, teardown) lives in `docs/e2e-testing.md` — this ADR
  intentionally doesn't duplicate that, only the decisions and their rejected alternatives.
