# Blotato comment system (take-home)

This is a take-home deliverable for the **Senior Fullstack Software Engineer** role at
[Blotato](https://blotato.com) (AI social-media automation, founder Sabrina). The brief: design and
partially implement a **comment system** for a multi-platform social-media scheduling API — retrieve
comments for a published post, reply to a comment, support multiple platforms (9 today, more expected),
and expose it all through a REST API. It is **not** a real Blotato repo; the verbatim brief and interview
context are recorded in [`docs/research/takehome-brief.md`](docs/research/takehome-brief.md).

The stack mirrors Blotato's real one: **Fastify + TypeScript + Postgres** (portable SQL — no vendor-only
Supabase features), tests in **vitest**, formatting/linting via **Biome**.

## Running it

```bash
pnpm install
```

Apply the schema migration (there is no migration-runner script wired up — this is a single hand-applied
file for this scope):

```bash
psql "$DATABASE_URL" -f migrations/0001_init.sql
```

Configure environment variables (copy the example, then adjust values as needed — see
[`.env.example`](.env.example) for `DATABASE_URL`, `BLOTATO_API_KEY`, `TENANT_ID`, `PORT`):

```bash
cp .env.example .env
```

Run the dev server:

```bash
pnpm dev
```

Run the tests:

```bash
pnpm test
```

Other scripts: `pnpm build` (compile), `pnpm typecheck`, `pnpm lint`, `pnpm format`. The full local gate
used throughout this project is:

```bash
pnpm format && pnpm lint && pnpm typecheck && pnpm test
```

### Git hooks

`pnpm install` runs Husky's `prepare` script, which installs two git hooks from `.husky/`:
`pre-commit` runs `pnpm format` + `pnpm lint` (the fast checks) before a commit is created;
`pre-push` runs `pnpm typecheck` + `pnpm test` (the slower checks) before a push goes out. Either
step exiting non-zero blocks the commit/push — fix the reported issue (or `git commit`/`push`
`--no-verify` to bypass deliberately) and try again. Hooks run repo-wide rather than scoped to
staged files via `lint-staged`: at this repo's size the full run is already sub-10ms for
format/lint, so the extra dependency and config wouldn't pay for itself — worth revisiting if the
codebase grows enough that `pnpm lint`/`format` become slow.

## Run with Docker

For a real, disposable Postgres instead of hand-running `psql` against a local install:

```bash
docker compose up -d postgres
```

This starts `postgres:16-alpine` (a current, Supabase-compatible baseline — nothing in
`migrations/0001_init.sql` uses a vendor-only extension) with a named volume for persistence and a
healthcheck. On first start (empty volume) it also auto-applies `migrations/0001_init.sql` via Postgres's
standard `/docker-entrypoint-initdb.d/` mechanism — no manual migration step needed. Its credentials and
port match [`.env.example`](.env.example)'s `DATABASE_URL` exactly, so an existing `.env` copied from it
just works. Run `pnpm dev` locally against it as usual.

The app itself is **not** containerized (no `Dockerfile`/`app` service) — this is a single-package
take-home, and `pnpm dev` against a compose-managed Postgres is simpler than wiring compose networking and
rebuild-on-change for one Fastify process. The rationale is also recorded in `docker-compose.yml`'s
comments.

To tear down (keeping data): `docker compose stop`. To also drop the volume and start clean next time:
`docker compose down -v`.

## Where the required deliverables live

The brief asks for four things plus documented assumptions and an AI-usage note. Each is one hop from
this README:

| Deliverable | Location |
| --- | --- |
| Database schema | [`docs/schema.md`](docs/schema.md) (ERD + rationale) and [`migrations/0001_init.sql`](migrations/0001_init.sql) |
| API design | [`docs/api.md`](docs/api.md) |
| TypeScript code | [`src/`](src/) — platform adapters, the comment service, Postgres repository, Fastify routes |
| Explanation of major design decisions | [`docs/design-decisions.md`](docs/design-decisions.md) (also contains the AI-usage note, and links the full ADR log in [`docs/decisions/`](docs/decisions/README.md)) |
| Documented assumptions | [`docs/assumptions.md`](docs/assumptions.md) |

## Beyond the four required operations

A few additions past the take-home's required deliverables, each documented where it lives rather than
duplicated here: an interactive **Swagger UI** at `/docs` (dev-only, generated from the route schemas — see
[`docs/api.md`](docs/api.md) and [ADR 0012](docs/decisions/0012-swagger-dev-only-exposure.md)); **structured
logging** via pino, with redaction and a request-id ([`docs/observability.md`](docs/observability.md)); a
real-HTTP **end-to-end tier** (`pnpm test:e2e`, Playwright against a spawned server + Compose Postgres — see
[`docs/e2e-testing.md`](docs/e2e-testing.md)); and a **CI pipeline** mirroring the local gate
([`docs/ci.md`](docs/ci.md)). A holistic review pass across all of the above (and everything before it) is
recorded in [`docs/review-notes.md`](docs/review-notes.md).

## Process note: reusing the `.claude/` kit

This repo started life as a portable Claude Code agent kit. We reused its useful conventions — the
`roadmap/tasks/*.md` task tracker (frontmatter = state), its markdown/code-style rules, and its ADR
structure for design decisions — while deliberately skipping the kit's multi-clone/turborepo/CI
orchestration machinery as overkill for a single-package, scoped take-home. The honest account of what was
kept and what was cut is in [`docs/reuse-from-claude-kit.md`](docs/reuse-from-claude-kit.md).
