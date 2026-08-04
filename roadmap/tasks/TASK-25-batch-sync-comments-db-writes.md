---
id: TASK-25
title: Batch syncComments' per-comment DB writes instead of one round-trip per comment
status: backlog
priority: low
depends_on: [TASK-21]
parent: TASK-21
origin: followup
created: 2026-08-04
updated: 2026-08-04
---

## Goal

Found during TASK-21's DB-layer perf/correctness scan. `syncComments` (`src/services/comment.service.ts`,
around lines 105-145) runs two sequential loops over the adapter's fetched-comments batch, each awaiting one
DB round-trip per comment:

- The first loop calls `repository.upsertPlatformComment(...)` once per fetched comment (one `INSERT ... ON
  CONFLICT ... RETURNING` per comment, awaited in series).
- The second loop calls `repository.findByExternalId(...)` and conditionally `repository.setParentCommentId(...)`
  once per comment that carries a `nativeParentId`.

For a small fixture batch (the stub adapters return 2-3 comments) this is invisible. For a real platform
adapter returning a large sync batch — a viral post with several thousand comments — this becomes several
thousand sequential network round-trips to Postgres per `getCommentsForPost` call (on the sync-stale path),
which is slow and doesn't scale, and holds the request open for the duration.

Not fixed inline in TASK-21: making this set-based means changing the `CommentRepository` port itself (a
batch-upsert method taking `UpsertPlatformCommentInput[]` and doing a single multi-row `INSERT ... ON
CONFLICT` — e.g. via `unnest()` array parameters — plus batching the parent-id resolution), which touches the
port interface, both implementations (`postgres-comment.repository.ts` and `fake-comment.repository.ts`), and
`syncComments`'s call sites. That's real new surface, not a contained fix.

## Acceptance criteria

- `syncComments` performs the upsert pass as a single (or small, fixed-count) set-based DB operation instead
  of N sequential round-trips, for both the real Postgres repository and the fake in-memory repository (keep
  the two implementations' observable behavior identical, per the existing port contract).
- The parent-id resolution pass is similarly batched (e.g. resolve all `nativeParentId`s in one query, then
  apply `setParentCommentId` updates set-based) rather than one `findByExternalId` + conditional update per
  comment.
- No behavior change for existing callers/tests: same upsert-on-conflict semantics (author/text/metadata
  overwritten, `deleted_at` cleared), same two-pass ordering rationale (a batch can contain a reply before its
  parent — ADR 0007), same soft-delete-missing-comments call at the end.
- New tests proving the batched path against a fetched batch large enough to matter (e.g. hundreds of
  comments, including some referencing a `nativeParentId` from earlier/later in the same batch) — both tiers
  (fake-backed service test, PGlite-backed repository test).
- Local gate stays green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.

## Notes / pointers

- Read ADR 0007 (two-pass parent resolution) before changing this — the batching must preserve "upsert
  everything first, then resolve parents," not just make each pass faster.
- `docs/schema.md` and `docs/design-decisions.md` reference `syncComments`' two-pass shape; update them if the
  batched implementation changes what's observable (it shouldn't, but check).
