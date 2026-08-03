---
name: development
description: Use when implementing TypeScript for the comment system — Fastify routes, the domain service, platform adapters, the Postgres repository. Enforces the layering and the kit's code-style rules.
---

# Development — implementing the comment system in TypeScript

How to build the code once a slice is designed. Stack and layering come from root `CLAUDE.md`; the
low-level TS rules (`.claude/rules/shared/code-style.md`, `comments.md`) **auto-load** on `*.ts` files —
this skill is the project-specific layer on top. For running/booting the local stack, reuse the kit's
**`dev-stack`** skill rather than re-deriving it.

## Layout (single package, mirrors the layers)

```
src/
  routes/        Fastify plugins — one file per resource; parse · validate · auth · serialize
  services/      domain logic (comment.service.ts) — framework-agnostic, no Fastify/SQL imports
  platforms/     PlatformAdapter interface · registry · one file per adapter · in-memory fake
  db/            repository + query layer + migration runner
  domain/        canonical types (Comment, Reply, Platform) + error taxonomy
  config/        env loading (blotato-api-key, DB url) — never hard-code secrets
```

## Rules that carry senior signal

- **Respect the layering** (root `CLAUDE.md`): dependencies point inward. A Fastify import in
  `services/`, or SQL in `routes/`, is a defect — the service must stay reusable from MCP/n8n.
- **Verb-led names, JSDoc on public API only** (`code-style.md`): `getCommentsForPost`, `replyToComment`,
  `isSupported`. No narrating comments — comment only a non-obvious constraint/invariant (`comments.md`).
- **Normalize at the adapter edge.** Platform-native shapes are converted to `domain/` types *inside* the
  adapter; nothing platform-shaped escapes into the service or routes. Keep native ids + `metadata`.
- **Errors are a taxonomy, not strings.** `NotFound`, `Unauthorized`, `Validation`, `RateLimited`,
  `UpstreamPlatformError`, `UnsupportedOperation` — routes map these to HTTP status; the service throws
  them; adapters translate platform errors into them.
- **Idempotency is code, not a comment.** The reply path dedupes (idempotency key / natural key) so a
  retry can't double-post — this is a TDD zone, so the test exists first (see the `testing` skill).
- **TODOs link a task**: `TODO(TASK-<N>): …` (`code-style.md`) — never a bare TODO.

## Method (thin slice, test-first in the hot zones)

1. Read the roadmap task + its design (ADR / `docs/design-decisions.md`) before typing.
2. In a TDD zone (comment service, schema contracts — root `CLAUDE.md`): write the vitest spec first (the
   `testing` skill). Elsewhere: minimal diff, test-after.
3. Implement one layer at a time inward-out against the fake adapter, so nothing waits on real OAuth.
4. Keep controllers thin: validate → call service → serialize.
5. Run the local gate before claiming done: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.
   Never say it works without running its proving command.
