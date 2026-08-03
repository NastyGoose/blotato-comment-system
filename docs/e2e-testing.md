# A fourth test tier: real HTTP end-to-end (Playwright)

TASK-11's tier, on top of the three the project already had: unit (`src/**/*.test.ts` against fakes),
PGlite-backed schema/repository integration (`test/schema.test.ts`,
`src/db/postgres-comment.repository.test.ts`), and Fastify `app.inject()` route integration
(`src/routes/comments.route.test.ts`). This doc states why a fourth tier earns its place, exactly what it
catches that the other three structurally cannot, and how the split from `pnpm test` is enforced.

## Why `app.inject()` isn't enough

`app.inject()` (TASK-6) builds the Fastify app in-process and dispatches a request directly into its router
— genuinely useful for fast route/validation/error-mapping coverage, but it structurally never:

- **Binds a real port.** No TCP stack, no host/port resolution, no "is something actually listening" check.
- **Boots via the real entrypoint.** Tests construct the app themselves (wiring a fake repository); they
  never run `src/index.ts`'s actual `main()` — `loadEnv()` against real process env, the real pino/redact
  setup, the real `createPool` → `createPostgresCommentRepository` → `createCommentService` →
  `registerCommentRoutes` chain in that order.
- **Talks to a real database over a real connection.** Every existing DB-touching test (`test/schema.test.ts`,
  `postgres-comment.repository.test.ts`) uses PGlite — a real Postgres engine, but embedded in-process, no
  network hop, no connection pool exhaustion/latency/auth behavior.

This e2e tier closes exactly that gap: a real child process, spawned the same way a developer or deploy
pipeline would run it, bound to a real ephemeral port, talking over a real TCP connection to a real
(disposable, Docker Compose) Postgres. It found a real, previously-uncaught bug the first time it ran (see
"What this tier already caught," below) — the concrete proof the gap was real, not theoretical.

## What this tier deliberately does NOT re-test

Ordering/pagination correctness, threading resolution, idempotency-window arithmetic, and the full HTTP
error-status matrix are already covered exhaustively by the unit/PGlite/`app.inject()` tiers — re-asserting
all of that here over real HTTP would just make this tier slow without adding coverage. The four scenarios in
`e2e/comments.e2e-spec.ts` are chosen to each prove one thing the other tiers cannot: auth actually gates a
real bound endpoint, a real sync against a real (stubbed) adapter actually lands rows in a real database and
a real read serves them back, and a real reply call round-trips through the real service/repository/adapter
chain (including — see below — a case where it currently doesn't).

## How it's wired

- **Bootstrap: spawn `src/index.ts` as a real child process**, not an in-process import of `main()`'s logic.
  `e2e/global-setup.ts` runs `node <tsx-cli> src/index.ts` with `PORT=0` (OS-assigned ephemeral port) and real
  env vars (`DATABASE_URL`, `BLOTATO_API_KEY`, `TENANT_ID` pointed at the e2e Postgres). `NODE_ENV=production`
  is set purely so Fastify's own startup log ("Server listening at ...") comes out as parseable plain JSON
  instead of `pino-pretty`'s colorized text — that log line is the only place the OS-assigned port is
  observable, so stdout is parsed for it. **Why spawn instead of import:** importing `main()`'s logic into the
  test process would still exercise real port binding and real SQL, but not a genuinely separate process
  re-running `loadEnv()` against its own environment and its own module graph — the more literal "does the
  actual thing boot" proof a fresh OS process gives, at the cost of a little more setup complexity (parsing
  stdout for the port rather than reading it off an in-process `server.address()`).
- **Database: TASK-13's Docker Compose Postgres, not a second mechanism** — but not on its committed
  `5432:5432` mapping. This machine already has an unrelated container (`payments-be-db-1`, nothing to do
  with this repo) bound to host port 5432, so `docker compose up -d postgres` as written would fail on a port
  conflict having nothing to do with this project. Rather than edit `docker-compose.yml`'s committed port
  mapping to route around another project's container, `e2e/global-setup.ts` runs `docker compose run --rm -d
  --name blotato-postgres-e2e -p 55432:5432 postgres` — reusing the exact same service definition (image, env,
  the `/docker-entrypoint-initdb.d` migration mount) from the committed compose file, just republished onto a
  different host port for this run only, via a flag on the command this test's own setup code runs, never a
  change to the tracked file.
- **Seeding:** the same pattern `src/db/postgres-comment.repository.test.ts` already established — insert a
  `social_accounts` row (`tenant_id`, `platform = 'x'`) then a `posts` row referencing it. `platform_post_id`
  is `tweet-root-1`, the one root tweet `src/platforms/adapters/x.adapter.ts`'s in-memory stub recognizes, so
  `GET .../comments` syncs real (if fixture) data through the real (stubbed) adapter with no network call.
  Since the Compose Postgres's data lives in a named volume that survives this run's container being
  recreated, setup deletes any prior rows scoped to this fixture's own fixed `tenant_id` before re-seeding —
  making repeated local runs idempotent without touching any other data the shared volume might hold.
- **Teardown:** `e2e/global-teardown.ts` `SIGTERM`s the spawned app and stops the `--rm` Postgres container
  (which then auto-removes). The disposable e2e container is torn down every run — it's meant to be exactly
  that, disposable — while the persistent dev `blotato-postgres` service (and the unrelated
  `payments-be-db-1` container) are never touched by any of this.

## The tier split — why a separate `pnpm test:e2e`, not part of `pnpm test`

`pnpm test` (the `testing` skill's contract) must stay fast and require no external services, so a fresh
`pnpm install` can run it with nothing else running. This tier needs Docker, a real port, and several seconds
of container/process startup — the opposite profile. `package.json` keeps them as two scripts:
`"test": "vitest run"` (untouched) and a new `"test:e2e": "playwright test"`, and nothing in this task adds
the e2e script to the default gate. Run it explicitly, locally or in a CI job that has Docker available.

## What this tier already caught

The very first real run surfaced a genuine bug: `POST /v2/comments/:commentId/replies` returns `500` against
real Postgres, always. Root cause — `findCommentForTenant`
(`src/db/postgres-comment.repository.ts`) selects the shared, unqualified `COMMENT_COLUMNS` constant (`id,
post_id, ...`) across a `comments c join social_accounts a` — both tables have an `id` column, so Postgres
rejects the query as ambiguous (`42702`) the moment a join is involved. No existing test caught this:
`postgres-comment.repository.test.ts` (PGlite) never calls this specific method, and both
`comments.route.test.ts` and `comment.service.test.ts` exercise the reply path only through
`FakeCommentRepository`, whose in-memory implementation has no SQL to be ambiguous in.

This is exactly the class of bug this tier exists to catch — a query correctness issue invisible to every
tier that never sends real SQL to a real database through this exact call path — and per this task's own
scope (infrastructure, not a license to patch `src/` route/service logic), the fix is **recorded, not made
here**: `roadmap/tasks/TASK-16-fix-find-comment-for-tenant-ambiguous-column.md` (`origin: followup`, `parent:
TASK-11`). The two affected scenarios in `e2e/comments.e2e-spec.ts` (reply, dedupe) are written with
Playwright's `test.fail(...)` — the assertions encode the *intended* behavior, so the moment TASK-16 lands,
these two tests will unexpectedly start passing and Playwright will flag exactly that, which is the signal
to remove `test.fail()` there. Until then, `pnpm test:e2e` reports fully green (`4 passed`) with two of those
passes being expected, tracked failures — not two disabled tests silently dropped from the suite.
