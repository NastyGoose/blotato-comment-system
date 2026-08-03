---
id: TASK-1
title: Scaffold the workspace and toolchain (pnpm, Fastify, TS, Biome, vitest)
status: done
priority: high
depends_on: []
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Stand up a minimal single-package TypeScript project that mirrors Blotato's real stack (Fastify +
TypeScript + Postgres) so the take-home reads like it could drop into their codebase. Keep it lean — a
scoped deliverable, not the full `.claude/` multi-clone/CI machinery (see `docs/reuse-from-claude-kit.md`).

## Acceptance criteria

- `package.json` with scripts: `dev`, `build`, `typecheck`, `lint`, `format`, `test`.
- TypeScript strict mode; Fastify as the HTTP layer; vitest for tests; Biome for format/lint.
- A `src/` layout separating domain (services), platform adapters, HTTP routes, and db.
- `pnpm install && pnpm typecheck && pnpm test` runs clean on an empty test.
- Postgres access via a thin query layer (pg or a light query builder); no ORM lock-in required.

## Notes / pointers

- Reuse the kit's stack assumptions and TS code-style rules (`.claude/rules/shared/code-style.md`,
  `comments.md`). Verb-led names, JSDoc on public API only.
- Blotato runs Supabase (managed Postgres) — write plain SQL / portable migrations, not Supabase-specific
  APIs, so the schema stands alone.
- Optional but nice: `git init` so the kit's roadmap tooling becomes usable and the repo is submission-ready.

## Result

Scaffolded with pnpm + TypeScript (strict) + Fastify 5 + vitest + Biome. Layout: `src/{routes,services,
platforms,db,domain,config}` per the `development` skill. `db/pool.ts` wraps `pg` directly (no ORM).
`domain/errors.ts` holds the error taxonomy referenced by later tasks; `platforms/adapter.ts` defines the
`PlatformAdapter` interface for TASK-4. Routes/service files are stubs with `TODO(TASK-N)` markers.
`pnpm format && pnpm lint && pnpm typecheck && pnpm test && pnpm build` all pass clean.
