---
id: TASK-16
title: Fix ambiguous "id" column reference in findCommentForTenant against real Postgres
status: done
priority: high
depends_on: [TASK-11]
parent: TASK-11
origin: followup
created: 2026-08-03
updated: 2026-08-03
---

## Goal

`src/db/postgres-comment.repository.ts`'s `findCommentForTenant` — the query `POST
/v2/comments/:commentId/replies` calls on every request via `comment.service.ts`'s `replyToComment` — fails
against real Postgres with `error: column reference "id" is ambiguous`. The reply endpoint is completely
broken today against a real database; this task fixes the query and adds the regression coverage that would
have caught it.

## How this surfaced

Discovered live while building TASK-11's Playwright e2e tier (its whole point: real HTTP over real SQL,
which `app.inject()`-based route tests and PGlite-based repository tests do not exercise the same way). Root
cause: `findCommentForTenant` (`src/db/postgres-comment.repository.ts:101-113`) interpolates the shared
`COMMENT_COLUMNS` constant (`id, post_id, account_id, platform, ...` — all unqualified) into a query that
joins `comments c` with `social_accounts a`:

```sql
select id, post_id, account_id, platform, ...
from comments c
join social_accounts a on a.id = c.account_id
where c.id = $1 and a.tenant_id = $2 ...
```

Both `comments` and `social_accounts` have an `id` column, so the unqualified `id` in the `select` list is
ambiguous the moment a join is involved — Postgres rejects the query outright (`42702`). Every other method
in the file either selects from `comments` alone (no join, `COMMENT_COLUMNS` is unambiguous there) or is
`findPostForTenant` (a different table/columns entirely) — `findCommentForTenant` is the one query that both
joins and reuses the shared unqualified column list, which is why this one method breaks and the others
don't.

**Important, verified independently — the orchestrator checked this before dispatching the fix:** `id` is
not the *only* column name `comments` and `social_accounts` share. Per `migrations/0001_init.sql`,
`social_accounts` has `id, tenant_id, platform, external_account_id, deleted_at, created_at, updated_at` —
which means **`platform`, `created_at`, and `deleted_at` are also ambiguous** in this same joined query,
since `COMMENT_COLUMNS` includes all three unqualified. Postgres reports only the first ambiguous column it
hits, so a naive fix that qualifies just `id` (matching the literal error message) will pass, then fail again
on `platform`, then `created_at`, then `deleted_at`, one at a time. **Qualify every column in
`COMMENT_COLUMNS` with the `c.` alias for this query (or build a genuinely `c.`-qualified variant of the
constant), not just `id`** — fix all four in one pass, don't iterate on the error message.

**Why nothing already caught it:** `src/db/postgres-comment.repository.test.ts` (the PGlite-backed
repository test suite from TASK-3/TASK-5) never calls `findCommentForTenant` at all. `src/routes/comments.
route.test.ts` (TASK-6) exercises the reply route only through `FakeCommentRepository`
(`src/db/fake-comment.repository.ts`), which has its own in-memory implementation of the method with no SQL
to be ambiguous in. `src/services/comment.service.test.ts` is unit-level against the same fake. No test in the
suite runs this specific method against a real Postgres — exactly the gap TASK-11 exists to close, and it
found a real bug the first time it tried.

## Acceptance criteria

- Fix `findCommentForTenant`'s query so the `select` list is unambiguous under the `comments c join
  social_accounts a` join — e.g. qualify `COMMENT_COLUMNS` with the `c.` alias (may need a
  qualified-vs-unqualified variant of the constant, since the other unjoined queries in this file select
  bare column names from a single unaliased `comments` table today).
- Add a real-Postgres (PGlite) regression test for `findCommentForTenant` in
  `src/db/postgres-comment.repository.test.ts` — the exact gap that let this ship. Cover: found (right
  tenant), not found (wrong tenant), not found (comment soft-deleted or `reply_status = 'failed'`).
- Once fixed, TASK-11's e2e reply/dedupe scenarios (currently written with Playwright's `test.fail()` and an
  inline pointer to this task — see `e2e/comments.e2e-spec.ts`) should start passing; flip `test.fail()` off
  there as part of this task's diff and confirm `pnpm test:e2e` goes fully green.
- Default gate (`pnpm format && pnpm lint && pnpm typecheck && pnpm test`) stays green throughout.

## Notes / pointers

- Small, contained fix — likely touches only `src/db/postgres-comment.repository.ts` and its test file, plus
  the two `test.fail()` annotations in `e2e/comments.e2e-spec.ts`.
- `priority: high` despite being a followup: this is a production-breaking bug on one of the two required
  operations (reply-to-comment), not a nice-to-have — it should be picked ahead of most other open backlog
  items once TASK-11 (its parent) is no longer `in-dev`/`in-review`.

## Result

Fixed by deriving `QUALIFIED_COMMENT_COLUMNS` programmatically from the existing `COMMENT_COLUMNS` constant
(split/trim/prefix with `c.`) rather than hand-duplicating the column list — avoids future drift between the
two variants. Only `findCommentForTenant`'s query was changed; every other method's use of the unqualified
constant (all single-table, no join) is untouched. Added 4 regression tests in
`postgres-comment.repository.test.ts` (found; wrong tenant; soft-deleted; `reply_status = 'failed'`) —
verified rigorously via `git stash` (reverted only the fix, confirmed all 4 new tests fail with the exact
production error against PGlite's real Postgres parser, then restored the fix and confirmed all pass).
Removed both `test.fail()` wrappers in `e2e/comments.e2e-spec.ts`; all 4 e2e scenarios now genuinely pass
(`pnpm test:e2e`, 4 passed). Default gate green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (86
tests passing across 10 files). No new ADR — a scoped correctness fix, not a structural decision.
