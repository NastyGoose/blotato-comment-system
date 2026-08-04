# ADR 0019 — Kysely as the query builder, not raw SQL strings or a full ORM

**Status:** accepted
**Date:** 2026-08-04
**Task:** TASK-23 (functional query builder)

## Context

`src/db/postgres-comment.repository.ts` hand-wrote every query as a template-string SQL literal against
`pg` directly — matching `$1`/`$2`/... positional placeholders to array order by hand, with no
compile-time check that a query's column names or bind-parameter count were actually correct. TASK-1's
original scaffolding notes had already left this door open ("`pg` or a light query builder; no ORM
lock-in required") — human-requested to walk through it now: move to a functional-style, type-safe query
builder.

## Decision

Adopt **Kysely**. Every query in `postgres-comment.repository.ts` is rewritten through its builder API,
against a `Database` interface (`src/db/database.ts`) describing `social_accounts`/`posts`/`comments`
directly from the migrations. That interface reuses TASK-22's consolidated `Platform`/`CommentOrigin`/
`ReplyStatus` types rather than re-declaring parallel string-literal unions — one source, not a third
copy. `src/db/pool.ts`'s `createPool` is unchanged (still returns a raw `pg.Pool`); Kysely's
`PostgresDialect` wraps that pool directly, so the connection-pooling layer itself didn't need to move.

## Alternatives considered

- **Keep raw SQL strings.** Rejected as the status quo this task exists to replace: no compile-time check
  that a query references a real column, no protection against a bind-parameter/placeholder mismatch —
  exactly the class of easy-to-miss error a type-safe builder catches at build time instead of via a test
  (or, worse, a production `500`, per TASK-21's own found bug).
- **A full ORM** (e.g. Prisma, TypeORM). Rejected: an ORM's active-record models, implicit lazy loading,
  and query-generation abstraction are real behavior the schema/service layers would then depend on
  opaquely — exactly the "vendor lock-in and hidden behavior" TASK-1's original notes ruled out in favor
  of portable SQL. Kysely still emits plain, inspectable Postgres SQL for every call; an ORM does not make
  that guarantee.
- **Drizzle** (a comparable type-safe query builder). Not chosen without a concrete reason to prefer it —
  Kysely was the task's stated default and nothing in this codebase's needs (no schema-migration
  generation wanted, no ORM-adjacent features needed) pushed toward Drizzle's differently-shaped tradeoffs.

## Consequences

- `CommentRow`, the hand-maintained row-shape interface, and the `COMMENT_COLUMNS`/
  `QUALIFIED_COMMENT_COLUMNS` string constants (the latter added by TASK-16 to fix the ambiguous-join bug)
  are gone entirely — `CommentRow` is now `Selectable<Database['comments']>`, derived from the `Database`
  interface, not hand-typed. The join-ambiguity problem those constants existed to work around is now
  solved structurally: `.selectAll('c')` is table-scoped, so Kysely qualifies the generated SQL correctly
  without a hand-maintained qualified-column-list constant.
- The `CommentRepository` **port interface** (`src/db/comment.repository.ts`) did not change — same method
  signatures, same return types. Only the Postgres implementation changed; `fake-comment.repository.ts`
  (no SQL) was untouched, and every consumer of the port is unaffected.
- One query (`softDeleteMissingComments`'s `NOT (platform_comment_id = ANY($1::text[]))`) stays a raw
  `sql` fragment inside the builder chain — Kysely has no first-class "array contains" operator shaped
  like Postgres's `= ANY(...)`, and dropping to a tagged raw-SQL fragment for that one predicate is the
  pragmatic middle ground over avoiding the builder or fighting it.
- Verified against both the PGlite-backed repository tests (via Kysely's own built-in `PGliteDialect`,
  which ships in the `kysely` package itself — no extra dependency needed) and the real-Postgres e2e tier
  (`pnpm test:e2e`, Docker Compose) — the tier most likely to catch the builder silently generating
  different SQL than the hand-written original. Both green with zero test-assertion changes.
