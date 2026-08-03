# ADR 0011 — Docker Compose provides Postgres only; the app itself stays uncontainerized

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-13 (Docker Compose Postgres)

## Context

Every test so far uses PGlite (embedded, in-process Postgres) deliberately, to keep `pnpm test` fast and
free of external services (`docs/schema.md`, the `testing` skill). That's the right default for unit/
integration tests, but it leaves a real gap: nothing in this project runs against an actual, bound Postgres
server the way a deployed instance (or TASK-11's planned e2e tier) would need. TASK-13 had to pick both a
concrete Postgres mechanism and decide how much of the stack Compose should own.

## Decision

`docker-compose.yml` defines exactly one service: `postgres` (`postgres:16-alpine`), with a named volume, a
healthcheck, and `migrations/0001_init.sql` auto-applied via Postgres's own `/docker-entrypoint-initdb.d/`
mechanism on first start — `docker compose up -d postgres` is the one command that produces an already-
migrated, real database with no manual `psql -f` step. **The app itself is not containerized** — no
`Dockerfile`, no `app` service. `pnpm dev` (already the normal dev workflow) is expected to run locally
against the Compose-managed Postgres, using the same `DATABASE_URL` shape already in `.env.example`.

## Alternatives considered

- **Containerize the app too** (a `Dockerfile` + an `app` service, full `docker compose up` bringing up
  everything). Rejected for this scope: it adds compose networking, a build step, and a rebuild-on-change
  story (bind mount + `tsx watch` inside a container, or an image rebuild per change) for a single Fastify
  process that already runs fine locally via `pnpm dev` — real added complexity with no corresponding new
  capability this take-home needs. Revisit if a deploy target is ever chosen (there isn't one yet, per
  `docs/reuse-from-claude-kit.md`).
- **A native Postgres install / manual `psql` migration**, i.e. leaving TASK-8's original manual instructions
  as the only path. Rejected as the sole option (kept as a documented alternative in the README) because a
  fresh contributor or CI job has to install and configure Postgres themselves and remember the manual
  migration step every time — Compose makes "a real, migrated Postgres" a single reproducible command.
- **`postgres:latest` or the newest available major version.** Rejected in favor of pinning `16-alpine`
  explicitly — reproducibility (a moving `latest` tag can silently change behavior between pulls) and
  Supabase-compatibility (Supabase's managed Postgres runs in the 15/16 range, so this version is a faithful
  stand-in, not a guess).

## Consequences

- TASK-11's e2e tier points at this same Compose Postgres rather than deciding its own mechanism
  (testcontainers, a second compose file, etc.) — one real-Postgres story for the whole project, not two.
- A future CI job (TASK-15) that wants a real Postgres for an e2e run can reuse this same compose file rather
  than reimplementing service/health-check/init-script wiring in GitHub Actions' own `services:` block.
- Anyone wanting a fully containerized one-command bring-up (Postgres *and* the app) doesn't get one from
  this task — that remains a stated, deliberate gap, not an oversight, and the natural next step if a real
  deploy target is chosen.
