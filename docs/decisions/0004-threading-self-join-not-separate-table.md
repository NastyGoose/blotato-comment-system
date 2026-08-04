# ADR 0004 — Threading: a self-referencing `parent_comment_id`, not a separate `comment_replies` table

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-3 (database schema)

## Context

`docs/assumptions.md` ("Scope of comment: threading depth") already decided threading is modeled with a
single self-referencing `parentCommentId` rather than a fixed `depth` column, to let each platform's native
threading (deep on X/Bluesky, effectively one level on YouTube/Instagram) round-trip without inventing
structure a platform doesn't have. TASK-3's acceptance criteria phrase the same requirement as "a
`comment_replies` path (self-referential `parent_comment_id`)" — wording that could be read as asking for a
second table.

## Decision

Realize threading as a single self-join on `comments.parent_comment_id` (nullable, `on delete set null`) —
no separate `comment_replies` table.

## Alternatives considered

- **A dedicated `comment_replies` table**, keyed by its own id and pointing at the parent comment. Rejected:
  a reply *is* a comment — same author/text/timestamp/platform shape, same normalized-vs-metadata split, same
  hot-read pattern (ordered list for a given parent). A separate table would either duplicate every column
  `comments` already has, or become a thin wrapper that just re-points at `comments` — neither adds anything
  the self-reference doesn't already provide, and it would double the write path (two inserts) for every
  reply instead of one.
- **`on delete cascade`** instead of `on delete set null` when a parent comment is removed. Rejected: cascading
  would silently delete a user's actual reply text the moment its parent is hard-deleted (e.g. detected
  removed on a later sync). Losing one level of thread shape (a reply becoming a now-top-level, parentless
  row) is preferable to silently destroying content a user actually wrote.

## Consequences

- Rendering an arbitrary-depth thread is a consumer-side reconstruction from parent pointers, not something
  this schema materializes (no `depth`/materialized-path column) — acceptable because the two required
  operations (list comments for a post, reply to a comment) never require rendering a full nested tree
  server-side.
- Tested directly in `test/schema.test.ts` ("replies-by-parent — hot read ordering", including the
  `set null`-on-parent-delete behavior).
