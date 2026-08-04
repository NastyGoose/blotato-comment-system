---
id: TASK-23
title: Replace raw SQL strings in the repository layer with a functional/type-safe query builder
status: done
priority: medium
depends_on: [TASK-21, TASK-22]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

`src/db/postgres-comment.repository.ts` currently hand-writes every query as a template-string SQL literal
against `pg` directly. Human-requested: move to a functional-style, type-safe query builder instead of raw
SQL strings — composable query construction, compile-time column/type checking, no more matching
`$1`/`$2`/... positions to array order by hand.

**This is not a reversal of an earlier decision** — TASK-1's original scaffolding notes explicitly left
this door open ("Postgres access via a thin query layer (`pg` or a light query builder); no ORM lock-in
required"). This task exercises the query-builder branch of that original either/or, not a walk-back.

## Acceptance criteria

- Introduce a lightweight, functional query builder — **Kysely** is the natural fit (type-safe,
  compositional, generates plain SQL with no runtime magic, no code-gen step required for this project's
  size) — but make the choice deliberately and state why if you pick something else. Explicitly **not** a
  full ORM (no active-record models, no implicit lazy loading, no hidden N+1 risk) — the point is
  type-safe, composable query *construction*, not an object-relational mapping layer. This preserves the
  portable-SQL stance from `docs/schema.md`/ADR: a query builder still emits plain Postgres SQL, unlike an
  ORM that can hide vendor-specific behavior.
- Rewrite every query in `postgres-comment.repository.ts` through the builder: `findPostForTenant`,
  `findCommentForTenant`, `findByExternalId`, `listCommentsForPost`, `upsertPlatformComment`,
  `setParentCommentId`, `findRecentReply`, `insertPendingReply`, `markReplyPosted`, `markReplyFailed`,
  `softDeleteMissingComments`, `markPostSynced`. Same behavior, same SQL semantics (including the
  composite-FK/denormalization checks, the `deleted_at is null` filters, the `origin`/`reply_status`
  invariants) — this is a mechanical translation, not a chance to redesign the queries themselves (TASK-21
  already closed the one real bug; don't reopen query logic here beyond what the builder requires).
- Derive the builder's `Database` type shape from (or keep it consistent with) the domain
  types/`CommentRecord`/`PostRecord` from TASK-22's consolidated definitions — don't hand-maintain two
  parallel column-type descriptions that can drift.
- `test/schema.test.ts` and `src/db/postgres-comment.repository.test.ts` continue to pass unmodified in
  behavior (test *assertions* shouldn't need to change — you're changing how queries are built, not what
  they return). If a test genuinely needs to change because the builder surfaces a type/shape difference,
  call that out explicitly in your report, don't silently adjust an assertion to match new behavior.
- `pnpm test:e2e` (Playwright, real Postgres) still passes — the one tier that would catch a builder
  producing subtly different SQL than the hand-written original.
- Local gate green throughout: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.

## Notes / pointers

- Depends on TASK-21 (corrected queries) and TASK-22 (consolidated literal-union types) landing first, so
  this rewrite is against final shapes, not ones that get redone twice.
- `src/db/fake-comment.repository.ts` and the `CommentRepository` port interface
  (`src/db/comment.repository.ts`) do **not** need a query builder — they have no SQL. Leave them as-is
  unless TASK-22's consolidation already touched their types.
- `src/db/pool.ts`'s thin `pg` wrapper may become unused once the builder owns query execution — decide
  whether to keep it (e.g. the builder may still want a raw `pg.Pool` underneath) or remove it, and state
  which.
- Per the new branch/PR convention, lands as its own `feature/TASK-23-*` branch and PR.

## Result

Every query in `postgres-comment.repository.ts` rewritten through Kysely, against a new `Database` interface
(`src/db/database.ts`) that reuses TASK-22's consolidated `Platform`/`CommentOrigin`/`ReplyStatus` types
rather than a third parallel definition. The hand-maintained `CommentRow` interface and the
`COMMENT_COLUMNS`/`QUALIFIED_COMMENT_COLUMNS` string constants (TASK-16's join-ambiguity fix) are gone —
`CommentRow` is now `Selectable<Database['comments']>`, and `.selectAll('c')`'s table-scoping solves the
original join-ambiguity problem structurally instead of via a hand-maintained qualified-column list. The
`CommentRepository` port interface is unchanged; `fake-comment.repository.ts` untouched (no SQL). One query
(`softDeleteMissingComments`'s `= ANY(...)`) stays a raw `sql` fragment inside the builder chain — Kysely has
no first-class equivalent, and dropping to raw SQL for that one predicate is the pragmatic choice over
fighting the builder. Recorded as ADR 0019.

**Orchestrator independently verified both gates** (not just the subagent's self-report): local gate green
(102 tests, zero assertion changes) and `pnpm test:e2e` green (4/4, real dockerized Postgres) — spot-checked
`upsertPlatformComment` and `findRecentReply` directly against the original hand-written SQL and confirmed
faithful translation (ON CONFLICT semantics, the TASK-21 index fix, the TASK-17 soft-delete scoping all
preserved exactly). The subagent's e2e run separately caught and correctly diagnosed a stale pre-existing
Docker volume (only initialized against migration 0001, missing 0002/0003's columns) as an environmental
issue unrelated to the rewrite — traced it down rather than assuming a code bug, removed the stale volume,
re-verified clean.
