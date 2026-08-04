---
id: TASK-27
title: Fix .env.example's non-UUID TENANT_ID default and validate it at boot
status: done
priority: high
depends_on: [TASK-26]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

Found while writing a launch manual for a real user to follow verbatim. `.env.example` ships
`TENANT_ID=dev-tenant`, but `social_accounts.tenant_id` is a `uuid` column, and `opts.tenantId`
(sourced directly from `TENANT_ID`) flows into every tenant-scoping query (`findPostForTenant`,
`findCommentForTenant`) as a bind parameter compared against that `uuid` column. A non-UUID string
there isn't silently coerced or non-matching — Postgres rejects the query outright.

**Confirmed by direct reproduction**: following `.env.example` literally and then making *any* request
against a real (non-PGlite, non-fake) Postgres fails on every single call:

```
ERROR:  invalid input syntax for type uuid: "dev-tenant"
```

This surfaces as an unmapped `500` (same class of gap as TASK-26 — `error-response.ts`'s `mapDomainError`
has no case for a raw Postgres error). Every automated test tier missed this because none of them use the
literal `.env.example` default: `postgres-comment.repository.test.ts` and `e2e/global-setup.ts` both hard-code
a real UUID (`11111111-...`, `99999999-...`) for their own tenant scoping, bypassing the broken default
entirely. This is a first-impression bug: it breaks the exact "clone, `cp .env.example .env`, run it" path a
new user (or reviewer) would follow first.

## Acceptance criteria

- Change `.env.example`'s `TENANT_ID` default to an actual valid UUID.
- Add fail-fast validation in `src/config/env.ts`'s `loadEnv()`: reject a non-UUID-shaped `TENANT_ID` at
  **boot time** with a clear error message, instead of letting the app start successfully and then 500 on
  every real request. This is a legitimate system-boundary validation (env var → later used as a typed DB
  column value), not scope creep — state the exact check you used (a UUID-format regex is sufficient, no
  need for a full RFC-4122 validator).
- New test(s) for `loadEnv()` proving: a non-UUID `TENANT_ID` throws a clear error at load time; a
  well-formed UUID passes through unchanged. (No `env.test.ts` exists yet — create one, matching this
  project's existing unit-test conventions.)
- Local gate stays green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.
- Re-verify manually against real Postgres (Docker Compose) that following `.env.example` verbatim (copy,
  seed a `social_accounts` row with that same tenant id, start the app, hit both endpoints) now works
  end-to-end with no error.

## Notes / pointers

- Small, contained fix — one config default, one validation addition, one new test file. Should not need a
  full subagent dispatch round-trip; the orchestrator may fix this directly given the diagnosis above is
  already complete.
- Per the branch/PR convention (see the `wave-execution` skill), this lands as its own `fix/TASK-27-*`
  branch and PR.

## Result

Fixed directly by the orchestrator (small, contained, already fully diagnosed — no subagent dispatch
needed). `.env.example`'s `TENANT_ID` now defaults to a valid UUID
(`00000000-0000-4000-8000-000000000000`). `loadEnv()` validates `TENANT_ID` against a UUID-shape regex and
throws a clear error at boot if it isn't one, instead of letting every subsequent request 500 opaquely. New
`src/config/env.test.ts` (7 tests: valid load, non-UUID rejection, case-insensitivity, each missing-var
case, `PORT` default/parse) — no `env.test.ts` existed before this. Gate green: 111 tests (104 + 7 new).

Re-verified end-to-end from a **genuinely fresh** Docker volume (not a reused one, to rule out any
leftover-state masking): migrations auto-applied, seeded a tenant/account/post using the corrected default
value verbatim, booted the real app with the exact `.env.example` defaults, and ran the full documented flow
— `GET` comments (200), two distinct replies (both 201, distinct ids — also re-confirms TASK-26's fix), and
a repeated identical reply correctly deduping to the same reply id. All green.

