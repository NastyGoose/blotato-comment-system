---
id: TASK-5
title: Implement the comment domain service (retrieve + reply)
status: done
priority: high
depends_on: [TASK-3, TASK-4]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Implement the core domain logic — the two required operations — sitting between the REST layer and the
platform adapters + database. **Mandatory-TDD zone:** this is a shared contract that both the API and the
DB trust, and comment ordering/threading decides what a human sees. Write tests first (vitest), using the
fake adapter from TASK-4.

## Acceptance criteria

- `getCommentsForPost(postId, opts)` — resolves the post → account → platform, reads comments (from DB
  cache and/or via the adapter per the TASK-2 sync decision), returns normalized, ordered, paginated
  `Comment[]` with thread structure.
- `replyToComment(commentId, text, opts)` — validates the target, calls the adapter's `replyToComment`,
  persists the reply with its pending→posted lifecycle, returns the created reply.
- Idempotency: a retried reply doesn't double-post (dedupe key or client-supplied idempotency token).
- Unit tests cover: happy path both ops, unknown post/comment, unsupported-platform-operation,
  adapter error propagation, pagination/ordering, idempotent retry.
- Pure domain types — no Fastify/HTTP imports leak into the service.

## Notes / pointers

- Tests placed per `.claude/skills/test-authoring/SKILL.md` + `rules/shared/unit-test-implementation.md`.
- Keep the service framework-agnostic so it's trivially unit-testable and re-usable from MCP/n8n later.

## Result

Delivered `src/db/comment.repository.ts` (port interface: `findPostForTenant`/`findCommentForTenant` do the
404-not-403 tenant join themselves; `upsertPlatformComment`/`findByExternalId`/`setParentCommentId` back the
sync path; `insertPendingReply`/`markReplyPosted`/`markReplyFailed` are ADR-0003's lifecycle as three explicit
calls) with a real Postgres implementation (`postgres-comment.repository.ts`, tested against PGlite) and an
in-memory fake for the service's own tests. `src/services/comment.service.ts` implements both required
operations, framework-agnostic (no Fastify import). Two structural calls recorded as new ADRs: on-demand sync
as an internal step of `getCommentsForPost` reconciling the "DB-only read" vs. "on-demand syncComments"
tension in `docs/assumptions.md`, including two-pass native-parent-id resolution (ADR 0007); and the reply
idempotency window (fixed 5-minute, injectable clock, explicitly **not** concurrency-safe against truly
simultaneous identical requests — flagged as a "what's next" item, ADR 0008). 22 new tests (17 service unit
tests against fakes, 5 repository integration tests against PGlite) on top of the 43 pre-existing. Gate green:
`pnpm format && pnpm lint && pnpm typecheck && pnpm test` (65 tests passing across 8 files).
