---
id: TASK-13
title: Wrap the stack in Docker Compose with a real Postgres service
status: done
priority: medium
depends_on: [TASK-3, TASK-6]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Provide a real, disposable Postgres via Docker Compose — this becomes the one place "how do we get a real
database" is decided, instead of every consumer (TASK-11's e2e tier, a future contributor, CI) re-deciding
its own mechanism. Everything so far (`test/schema.test.ts`, `src/db/postgres-comment.repository.test.ts`)
deliberately uses PGlite (embedded, in-process) for fast, external-service-free unit/integration tests — this
task is the complement: a real, bound Postgres server for the cases that genuinely need one.

## Acceptance criteria

- Root `docker-compose.yml` defines a `postgres` service (pick a concrete image/version and state why — e.g.
  `postgres:16-alpine`, matching a reasonable Supabase-compatible baseline), a named volume for persistence,
  a healthcheck, and connection details matching `.env.example`'s `DATABASE_URL` shape.
- `migrations/0001_init.sql` is auto-applied on first container start via Postgres's standard
  `/docker-entrypoint-initdb.d/` init-script mechanism — a fresh `docker compose up` needs no manual `psql`
  step to get a migrated database.
- Decide and state explicitly whether to also containerize the app itself (a `Dockerfile` + an `app` service
  running `pnpm dev`/a built `pnpm start`, wired to the `postgres` service via compose networking/env) or to
  keep the app running locally against a compose-managed Postgres only. Either is a legitimate scope call for
  this take-home — just don't leave it undecided or silently assumed.
- `docker compose up` (or `up -d postgres` if the app isn't containerized) is the one-command way to get a
  real, migrated Postgres a developer or CI job can point `DATABASE_URL` at.
- README gets a new "Run with Docker" section, additive to the existing manual instructions, not replacing
  them.
- No secrets committed — compose env values mirror `.env.example`'s dev-only placeholder values, nothing
  real.

## Notes / pointers

- This becomes the real-Postgres backbone TASK-11's e2e tier points at instead of deciding its own infra
  mechanism — keep the compose Postgres's connection shape (host/port/db name/credentials) simple, stable,
  and clearly documented so TASK-11 (and later TASK-15's CI job, if it wires an e2e run) can point straight
  at it without guessing.
- Pure infrastructure — don't touch `src/` application code or existing tests in this task.

## Result

Delivered `docker-compose.yml`: a single `postgres` service (`postgres:16-alpine`, named volume, healthcheck,
`migrations/0001_init.sql` auto-applied via `/docker-entrypoint-initdb.d/`) plus a new "Run with Docker"
section in `README.md`. Deliberately did **not** containerize the app itself (no `Dockerfile`/`app` service)
— `pnpm dev` against the Compose Postgres is simpler for a single-package take-home; full rationale + rejected
alternatives in ADR 0011. Verified live: brought the container up, confirmed `healthy` status, confirmed all
three tables + indexes/constraints/trigger present via `\dt`/`\d comments`, confirmed the init log showed
`0001_init.sql` running, then tore down cleanly. Ran in parallel with TASK-9 this wave on genuinely disjoint
files (confirmed via diff review — no collision). Gate green: `pnpm format && pnpm lint && pnpm typecheck &&
pnpm test` (79 tests passing).
