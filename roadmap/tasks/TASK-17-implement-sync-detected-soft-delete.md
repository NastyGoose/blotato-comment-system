---
id: TASK-17
title: Implement sync-detected soft-delete (deleted_at on comments no longer seen upstream)
status: backlog
priority: medium
depends_on: [TASK-5]
parent: TASK-12
origin: followup
created: 2026-08-03
updated: 2026-08-03
---

## Goal

`docs/schema.md` ("Soft-delete stance") and ADR 0005 both describe a specific behavior: "on a re-sync, a
native id that no longer appears upstream gets `deleted_at = now()` rather than a `DELETE`." This is stated
as the schema's actual design, not a future extension — but no code implements it. `syncComments`
(`src/services/comment.service.ts`) only upserts whatever the adapter's `getComments` call returns; it never
compares that batch against the post's existing DB rows to detect a comment that has disappeared upstream.
A comment removed on the platform (deleted by its author, moderated away, etc.) therefore stays visible
through `GET /v2/posts/:postId/comments` forever, contradicting the documented design.

Found during TASK-12's global review pass — see `docs/review-notes.md` for the full writeup (severity: High).

## Acceptance criteria

- `syncComments` (or a new repository-level step it calls) diffs the fetched batch's `externalId`s against
  the post's existing, non-deleted `comments` rows and sets `deleted_at = now()` on any row whose
  `externalId` was present before this sync but is absent from the fetched batch.
- Scope the diff to `(post_id, origin = 'platform')` rows only — a `reply` we created (`origin = 'reply'`)
  must never be marked deleted just because it wasn't independently "seen" in the adapter's fetch (it may
  not even be visible to `getComments` depending on adapter/stub behavior — see the review notes' adapter
  freshness observation).
- If a previously soft-deleted comment reappears in a later sync, `upsertPlatformComment`'s existing
  `deleted_at = null` on conflict already un-deletes it — confirm this still holds once the new deletion step
  is added (no regression).
- While in this area, fix `findRecentReply` (`src/db/postgres-comment.repository.ts`) to add the
  `deleted_at is null` filter its own port doc (`comment.repository.ts`) already claims every read
  implements — currently the only read method missing it, harmless today only because nothing sets
  `deleted_at` on a reply row yet.
- New tests (schema/repository tier, `test/schema.test.ts` or `postgres-comment.repository.test.ts`, plus a
  service-level test against the fake adapter/repository): a comment present in a prior sync but absent from
  the current fetch gets `deleted_at` set; a soft-deleted comment excluded from `listCommentsForPost`; a
  `reply`-origin row is never touched by the diff; a comment that reappears after being soft-deleted is
  un-deleted again.
- Local gate stays green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.

## Notes / pointers

- ADR 0005 has a short addendum pointing here — read it first, don't re-litigate the soft-delete design
  itself (still correct), only close the implementation gap.
- Watch the two-pass parent-resolution logic in `syncComments` (ADR 0007) — the new diff step should not
  change fetch-order sensitivity or the existing `nativeParentId` resolution behavior.
