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

## Process note: reusing the `.claude/` kit

This repo started life as a portable Claude Code agent kit. We reused its useful conventions — the
`roadmap/tasks/*.md` task tracker (frontmatter = state), its markdown/code-style rules, and its ADR
structure for design decisions — while deliberately skipping the kit's multi-clone/turborepo/CI
orchestration machinery as overkill for a single-package, scoped take-home. The honest account of what was
kept and what was cut is in [`docs/reuse-from-claude-kit.md`](docs/reuse-from-claude-kit.md).
