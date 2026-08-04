---
id: TASK-11
title: Add a few Playwright end-to-end tests against the real HTTP server
status: done
priority: medium
depends_on: [TASK-6, TASK-13]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Add a genuine end-to-end tier: Playwright driving real HTTP requests against the actual Fastify server bound
to a port, backed by a real (ephemeral/test) Postgres — distinct from TASK-6's `app.inject()` integration
tests, which exercise routes in-process and never bind a port or exercise the full boot path (env loading,
pool creation, migration, real SQL over a real connection). This project has no browser UI — the kit's
`web-verify`/`live-verifier` Playwright skills were already explicitly skipped for that reason
(`docs/reuse-from-claude-kit.md`) — this task uses Playwright's `request` API-testing mode, not browser
automation, specifically to close the "does the whole thing actually boot and answer over the wire" gap.

## Acceptance criteria

- Playwright installed as a dev dependency, configured for API testing (`playwright.request`) — no
  `page`/browser context needed anywhere in this suite.
- Use TASK-13's Docker Compose Postgres service as this tier's real database — don't stand up a second,
  separate mechanism (no testcontainers, no ad hoc second compose file). Point this suite's bootstrap at the
  already-running compose Postgres (or bring it up as a setup step if it isn't already running), and apply
  `migrations/0001_init.sql` the same way TASK-13 already does.
- Start the actual `src/index.ts` server (or an equivalent bootstrap) bound to an ephemeral port, with real
  env vars pointing at the test DB.
- A handful of true end-to-end scenarios (a few, not a full suite): e.g. missing auth header → `401` over
  real HTTP; list comments for a seeded post → `200` with the expected shape; reply to a comment → `201`,
  then an identical repeated request within the dedupe window → the same reply, not a duplicate (proving ADR
  0008's behavior holds through the entire real stack, not just the service's unit tests).
- These are explicitly a separate, slower tier from `pnpm test` (which stays fast and external-service-free
  per the `testing` skill) — a new script (e.g. `pnpm test:e2e`) keeps them out of the default gate; document
  the split and why in `docs/design-decisions.md` or a short testing note.
- State plainly what this tier catches that TASK-6's `app.inject()` tests structurally cannot (real process
  boot, real env loading, real SQL over a real connection, real port binding) — that's the actual
  justification for adding a fourth test tier on top of the three that already exist.

## Notes / pointers

- New test infrastructure, not new product code — don't touch `src/` route/service logic unless a genuine
  bug surfaces during setup; if one does, record it as its own followup task rather than silently fixing it
  inside this one.
- Real Postgres for this tier (rather than PGlite) is deliberate: PGlite already covers "does the SQL behave
  correctly" (TASK-3/TASK-5's tests) — this tier's whole point is "does the real thing boot and talk to a
  real database," so reusing PGlite here would just retest what's already covered and miss the actual gap.

## Result

Delivered a fourth test tier (`playwright.config.ts`, `e2e/`, `pnpm test:e2e` — kept fully separate from the
default gate) spawning `src/index.ts` as a real child process against TASK-13's Compose Postgres, republished
on an ephemeral host port to avoid an unrelated container squatting on 5432 without touching the committed
compose file. Recorded as ADR 0013. Documented in full in `docs/e2e-testing.md`, including exactly what this
tier catches that the other three structurally cannot.

**Found a real, production-breaking bug on its first run**: `POST /v2/comments/:commentId/replies` 500s
against real Postgres — `findCommentForTenant` selects the unqualified `COMMENT_COLUMNS` constant across a
join, ambiguous the moment a join is involved. No existing test caught it (PGlite repository tests never
called this method; route/service tests only exercise the fake repository). Correctly recorded as a followup
rather than fixed inline (out of this task's own infra-only scope): `roadmap/tasks/TASK-16-fix-find-comment
-for-tenant-ambiguous-column.md` (`origin: followup`, `parent: TASK-11`, `priority: high`). The two affected
e2e scenarios use `test.fail()` to encode intended behavior rather than silently passing or being dropped.
**Orchestrator verified the bug independently before accepting it** and found it's broader than the followup
task first stated: `comments` and `social_accounts` share four column names (`id`, `platform`, `created_at`,
`deleted_at`), not just `id` — amended TASK-16 so its fix qualifies all four in one pass rather than
whack-a-moling through sequential ambiguous-column errors. Default gate confirmed unaffected: `pnpm format &&
pnpm lint && pnpm typecheck && pnpm test` (82 tests passing, no Docker/network dependency).
