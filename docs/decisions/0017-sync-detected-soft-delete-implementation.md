# ADR 0017 — Sync-detected soft-delete: a single set-based `UPDATE`, scoped and gated correctly

**Status:** accepted
**Date:** 2026-08-04
**Task:** TASK-17 (implement sync-detected soft-delete)

## Context

ADR 0005 documented sync-detected soft-delete as the schema's actual behavior, but no code implemented it
(found by TASK-12's review). Implementing it correctly required getting three things right at once: which
rows are eligible to be marked deleted, where the diff logic sits relative to TASK-19's staleness gate (ADR
0016, landed immediately before this task), and how the diff itself is computed.

## Decision

A single new repository method, `softDeleteMissingComments(postId, seenExternalIds)`, implemented as one
set-based SQL statement:

```sql
update comments
set deleted_at = now()
where post_id = $1 and origin = 'platform' and deleted_at is null
  and not (platform_comment_id = any($2::text[]))
```

Called from `syncComments`, after the existing two-pass upsert/parent-resolution loops (ADR 0007), which is
itself only reachable from `getCommentsForPost`'s `isSyncStale(...)` branch (ADR 0016) — so the diff runs
exactly once per completed adapter sync, never on a call where sync was skipped as fresh, and never
re-derives "missing" from anything other than that sync's own fetched batch.

## Alternatives considered

- **Fetch existing rows into application code, diff in TypeScript, then issue per-row updates.** Rejected: a
  single `UPDATE ... WHERE NOT (col = ANY(...))` expresses the same diff as one round trip and one statement,
  with no risk of a check-then-act race between the fetch and the update — Postgres's own set membership test
  does the comparison atomically.
- **Running the diff outside the staleness gate** (e.g., on every `GET` regardless of whether a sync
  actually ran). Rejected as an obvious correctness bug: with no fresh fetch to compare against, "absent from
  the batch" would be meaningless — worse, it would risk soft-deleting everything on a skipped-as-fresh read.
  Verified with a dedicated test ("should not soft-delete anything when the sync is skipped because the cache
  is still fresh").
- **Scoping the `WHERE` by an application-level origin check instead of `origin = 'platform'` in the SQL
  itself.** Rejected: keeping the exclusion in the query's own predicate means a `reply`-origin row can never
  be touched by this statement regardless of what `seenExternalIds` contains or any future caller mistake —
  the guarantee lives in the one place that can enforce it unconditionally.

## Consequences

- An adapter fetch that legitimately returns zero comments (nothing posted since last sync, or the post has
  no comments left) correctly soft-deletes every previously-synced platform comment for that post — `NOT (col
  = ANY('{}'))` is true for every row, which is the intended behavior, not an edge-case bug.
- `upsertPlatformComment`'s existing `deleted_at = null` on conflict already un-deletes a comment that
  reappears in a later sync — no change was needed there, confirmed with a dedicated regression test.
- `findRecentReply` (`postgres-comment.repository.ts`) was missing the `deleted_at is null` filter its own
  port doc already claimed every read implements — fixed in the same change, since this task was already
  working in the soft-delete area (small, in-scope addition, not scope creep).
- Verified in both `src/db/postgres-comment.repository.test.ts` (real Postgres via PGlite) and
  `src/services/comment.service.test.ts` (fake repository/adapter) — 8 new tests total across the two tiers.
