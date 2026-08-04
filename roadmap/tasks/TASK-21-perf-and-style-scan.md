---
id: TASK-21
title: Scan for performance/correctness issues in the DB layer and fix what's found
status: done
priority: high
depends_on: [TASK-20]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

A live investigation during this roadmap's Q&A surfaced a real, reproducible bug: the reply-idempotency
index (`idx_comments_reply_dedupe`) includes the full `text` column as an indexed key. Postgres B-tree
indexes cap a single index entry at roughly 2704 bytes (⅓ of the default 8KB page) — any reply longer than
~2600–2700 characters of real prose makes `INSERT` fail outright with `index row size ... exceeds btree
version 4 maximum 2704`, surfacing to the caller as an unmapped `500`. Confirmed by direct reproduction
against real Postgres semantics (PGlite), not just reasoning:

```
500 bytes:  OK
1000 bytes: OK
2000 bytes: OK
3000 bytes: FAILED — index row size 3056 exceeds btree version 4 maximum 2704
5000 bytes: FAILED — index row size 5056 exceeds btree version 4 maximum 2704
```

No existing test caught it: the fake repository does a plain JS string comparison (no size limit at all),
and every PGlite-backed repository test uses short strings. This task fixes that specific bug **and** does
a broader pass for the same class of issue elsewhere — an index or query that works today only because
nothing has exercised it with realistic data volume/size yet.

## Acceptance criteria

- **Fix the reproduced bug**: drop `text` from `idx_comments_reply_dedupe`'s index key (new migration,
  `migrations/0003_*.sql`) — keep `text = $3` in `findRecentReply`'s `WHERE` clause exactly as-is; the
  other three columns (`account_id`, `parent_comment_id`, `created_at`) already narrow the candidate set to
  a handful of rows for one specific reply target within the 5-minute window, so filtering by `text` as a
  non-indexed residual predicate on that tiny row set stays cheap. Add a regression test that inserts a
  reply with several KB of random (incompressible) text and confirms it succeeds, and that the dedupe
  lookup still works correctly against it.
- **Scan for the same class of issue elsewhere** — concretely check:
  - Every other index in `migrations/*.sql` for an unbounded/large-value column in the key (not just
    `text`; `metadata jsonb` or `author_name` could theoretically grow large too — audit, don't assume).
  - Every repository query for an unbounded `IN`/`= ANY(...)` list that could grow large with real data
    (e.g. `softDeleteMissingComments`'s `seen_external_ids` array — what happens with a post that has
    thousands of comments in one sync batch?).
  - Any place a full result set is loaded into memory rather than paginated/streamed (check
    `listCommentsForPost` and any place that iterates all rows for a post/account).
  - Style/consistency issues worth fixing while in this territory: inconsistent error handling, dead code,
    anything the `code-reviewer` skill's checklist flags on the DB/service layer specifically.
- Every finding gets a disposition: fixed here if small and contained (matching the reply-text fix above),
  or recorded as its own followup task (`origin: followup`, `parent: TASK-21`) if it's a larger change —
  same discipline as TASK-12's review pass. No finding left dangling.
- Local gate stays green throughout: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.

## Notes / pointers

- This is a real, already-diagnosed bug, not a hypothetical — treat the reply-text fix as the concrete
  floor of this task, the broader scan as the ceiling.
- Sequenced first among the four new refactor tasks (TASK-21→22→23→24): fixing correctness issues before
  TASK-23 rewrites the query layer means the rewrite reflects corrected queries, not the bug.
- Per the new branch/PR convention (see the `wave-execution` skill), this lands as its own
  `fix/TASK-21-*` branch and PR, not a direct commit.

## Result

Fixed the diagnosed bug: `migrations/0003_reply_dedupe_index_drop_text.sql` drops `text` from
`idx_comments_reply_dedupe`'s key (now `(account_id, parent_comment_id, created_at desc) where origin =
'reply'`); `findRecentReply`'s `text = $3` filter is unchanged. Regression test inserts 5KB of random
incompressible text and confirms both the insert and the dedupe match/non-match still work — verified
rigorously: reproduced the original failure independently against real Postgres semantics, then confirmed
the new test itself fails against a temporarily-reverted (no-op) migration before restoring the real fix.
No new ADR — same as TASK-16, a scoped correctness fix to an already-decided design (ADR 0008 never
specified the index's exact column list), not a new structural fork.

Broader scan: 10 findings total. Two more fixed inline (a dead `query()` export in `db/pool.ts`; stale
index description in `docs/schema.md`). One recorded as a followup — `TASK-25` (`syncComments`'s N
sequential per-comment DB round-trips, invisible at fixture scale, real at a large real-world sync batch;
priority low, batching the port interface is real new surface, not contained). Six explicitly checked and
accepted as non-issues, each with a stated reason (the `= ANY(text[])` array param isn't subject to the
per-element bind-parameter limit; the `idx_comments_parent_order` index is intentional forward-provisioning
for the deferred replies-thread endpoint, not dead weight; native platform ids in two other unique indexes
are opaque/bounded by construction, unlike user-authored comment text; etc. — full list in the subagent's
report, not duplicated here). Gate green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (102
tests passing).
