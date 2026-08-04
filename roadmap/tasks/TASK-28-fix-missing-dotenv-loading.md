---
id: TASK-28
title: Fix missing .env loading — the documented run path never actually worked
status: done
priority: high
depends_on: [TASK-27]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

Found while actually running the app locally to let the user check it works. `README.md` (and the launch
manual) document `cp .env.example .env` followed by `pnpm dev` as the standard run path, and
`docker-compose.yml`'s own header comment claims "an existing `.env` copied from it just works." **None of
that was true**: nothing in the codebase ever loaded a `.env` file — no `dotenv` dependency, no
`--env-file` flag on the `dev`/`build` scripts, nothing. `process.env` only ever reflected real
shell-exported variables. Running `pnpm dev` immediately after the documented `cp .env.example .env` step
failed instantly:

```
Error: Missing required environment variable: DATABASE_URL
    at loadEnv (src/config/env.ts:20:11)
```

This is the third gap in a row found by actually running the app the way the docs say to (after TASK-26 and
TASK-27) — every prior verification either exported env vars manually (bypassing `.env` entirely) or ran
through e2e's own `child_process.spawn` with an explicit `env` object (also bypassing `.env`), so nothing
ever exercised the literal documented path until now.

## Acceptance criteria

- Add `.env` loading so the documented `cp .env.example .env && pnpm dev` path actually works. `dotenv` as a
  dependency, loaded via `import 'dotenv/config'` as the first import in `src/index.ts`, is the standard,
  well-tested approach — confirm it doesn't fight e2e's explicit `env` object passed to the spawned process
  (`dotenv.config()`'s default behavior never overrides an already-set `process.env` key, only fills in
  missing ones — verify this holds, don't just assume it).
- Confirm `pnpm build` + running the compiled output the same way still works (dotenv isn't a dev-only
  concern).
- No test regression: env-related unit tests (`src/config/env.test.ts`) call `loadEnv()` with an explicit
  object and don't touch `process.env`/`.env` — confirm this stays true and green.
- Local gate stays green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`. `pnpm test:e2e` stays
  green too (proving the dotenv addition doesn't interfere with its explicit env-var spawning).
- Re-verify manually, end to end, following the literal documented steps from a clean checkout's
  perspective: `cp .env.example .env`, `docker compose up -d postgres` (or the fallback-port workaround),
  `pnpm dev`, then a real request — confirm it now works with zero manual env-var exporting.

## Notes / pointers

- Small, contained fix (one dependency, one import line) — the orchestrator may fix this directly, same as
  TASK-27, given the diagnosis above is already complete.
- Per the branch/PR convention (see the `wave-execution` skill), this lands as its own `fix/TASK-28-*`
  branch and PR.

## Result

Fixed directly by the orchestrator (small, contained, already fully diagnosed — no subagent dispatch
needed). Added `dotenv` as a dependency and `import 'dotenv/config';` as the second import in
`src/index.ts` (after `node:crypto`, before every other import — loads `.env` before anything else touches
`process.env`). `dotenv`'s documented default (never override an already-set key, only fill in missing
ones) was verified to hold: e2e's own `child_process.spawn` call passes an explicit `env` object, and
`pnpm test:e2e` stayed green after the change, confirming no interference.

Verified both run paths from a clean environment (`env -i`, zero manually-exported vars, relying solely on
a `cp .env.example .env`-equivalent `.env` file):
- `pnpm dev` (tsx, dev mode): boots, serves `200` on `/docs`.
- `pnpm build && node dist/index.js` (compiled output): boots, serves `200` on `/docs` — proving dotenv
  isn't a dev-only concern.

Local gate green: 111/111 unit tests, lint, typecheck, format all clean. `pnpm test:e2e` green (4/4).

The first `pnpm test:e2e` retry during this fix surfaced an unrelated, pre-existing problem: the disposable
Postgres named volume (`blotato_blotato_postgres_data`) had been corrupted (`PANIC: could not locate a
valid checkpoint record`) by earlier ungraceful container kills during this session's manual verification
work — not a TASK-28 regression. Removed the volume (it's explicitly documented as disposable dev/test
data) and let Compose recreate it; e2e passed cleanly afterward.
