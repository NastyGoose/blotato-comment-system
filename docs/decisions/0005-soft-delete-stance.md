# ADR 0005 — Soft-delete via `deleted_at` on all three tables; nothing hard-deleted by the application

**Status:** accepted — implementation gap noted 2026-08-03 (TASK-12 review), closed 2026-08-04 (TASK-17): the
sync-driven deletion behavior this ADR describes was not implemented at the time of the review. Closed by
[ADR 0017](0017-sync-detected-soft-delete-implementation.md) — `syncComments` now soft-deletes any
platform-origin comment absent from a completed sync's fetched batch. The decision itself (soft-delete over
hard-delete) was never in question.

**Date:** 2026-08-03
**Task:** TASK-3 (database schema)

## Context

TASK-3's acceptance criteria require an explicit soft-delete stance. The cache-in-DB sync model
(`docs/assumptions.md`) means our tables are a point-in-time mirror of platform state, not a live view — a
sync can discover that a comment (or its parent post/account) no longer exists upstream, and the schema
needs a defined behavior for that case. Separately, `parent_comment_id` self-references (ADR 0004) mean a
hard delete of a comment has to make an immediate, irreversible choice about what happens to its replies.

## Decision

`social_accounts`, `posts`, and `comments` each carry a nullable `deleted_at`; the application never issues a
`DELETE` against these tables. On a re-sync, a native id that no longer appears upstream gets
`deleted_at = now()` instead of being removed. Reads (TASK-5/6) are expected to filter `where deleted_at is
null` — this schema does not auto-hide soft-deleted rows itself, since that is a query-layer concern, not a
storage-layer one.

## Alternatives considered

- **Hard delete on sync-detected removal.** Rejected: it would force choosing, at the moment of every
  sync-driven delete, between cascading onto replies (destroying content their authors never touched or
  asked to have removed) or nulling `parent_comment_id` on every such delete — soft-delete gets the same
  practical effect (replies keep displaying) while also preserving the row for audit/debugging and letting a
  later reader distinguish "this never existed" from "this existed as of a sync, then disappeared."
- **No delete semantics of any kind for this scope** (rely solely on the "out of scope: editing/deleting"
  stance in `docs/assumptions.md`). Rejected: that stance is about not exposing an edit/delete **API**; it
  says nothing about the schema's own behavior when a sync detects platform-side removal, which the
  acceptance criteria explicitly ask this task to state a position on.

## Consequences

- This is a stance for platform-driven, sync-detected removal — not a delete API. This project still does
  not expose any endpoint to delete or edit a comment or reply.
- Every future read path (TASK-5 repository queries, TASK-6 routes) must remember to add
  `where deleted_at is null`; nothing prevents a future query from forgetting this and surfacing
  soft-deleted rows — worth a repository-layer helper or a lint once TASK-5 lands, rather than repeating the
  filter ad hoc at every call site.
