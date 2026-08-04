# ADR 0018 — `listCommentsForPost` excludes `pending` replies, not just `failed` ones

**Status:** accepted
**Date:** 2026-08-04
**Task:** TASK-18 (exclude pending replies from `GET .../comments`)

## Context

ADR 0003 and `docs/schema.md` both state that a client never observes a `pending` reply — the internal
`pending → posted | failed` state machine exists purely for crash-recovery/detectability. But the actual
`listCommentsForPost` filter (`reply_status is null or reply_status <> 'failed'`) only excluded `failed`,
not `pending`. `replyToComment` inserts a `pending` row, calls the platform adapter, then updates the row —
a real window exists between those steps. A `GET /v2/posts/:postId/comments` request landing in that window
returned the in-flight row with `authorName: ''` (the placeholder `insertPendingReply` writes),
`externalId: ''` (mapped from `null`), and `createdAt` at ingestion time rather than platform time — an
incomplete-looking row with nothing in the serialized response indicating it was still pending, since
`origin`/`reply_status` are never serialized. Found during TASK-12's global review pass (`docs/review-notes.md`).

## Decision

`listCommentsForPost` now excludes `reply_status = 'pending'` in addition to `'failed'`, in both the real
repository (`postgres-comment.repository.ts`) and the fake (`fake-comment.repository.ts`):

```sql
where post_id = $1 and deleted_at is null
  and (reply_status is null or reply_status = 'posted')
```

This makes the code match the ADR 0003 invisibility claim literally, rather than widening the API surface
to expose in-flight lifecycle state.

`findCommentForTenant` — used to resolve a reply's *target* comment, not a listing — deliberately keeps its
looser `reply_status <> 'failed'` filter (a pending row is still a valid target to resolve). This does not
let a caller reply to a still-pending comment in practice: `replyToComment` already rejects any target with
`externalId === null` (a `pending` row's `platform_comment_id` is always `null` until confirmed) with a
`ValidationError`, before ever reaching the adapter. `findRecentReply`'s existing `reply_status in ('pending',
'posted')` filter is untouched — it is the idempotency lookup, not a listing, and excluding `pending` there
would defeat its entire purpose (a retry landing inside the adapter-call window would no longer be caught).

## Alternatives considered

- **Keep `pending` rows visible, but make them well-formed** (a real placeholder `authorName` like
  `"(reply in progress)"`, or a `status` field the client can act on). Rejected: exposing in-flight internal
  lifecycle state is a bigger, deliberate API-surface decision (new response field, Swagger/schema changes,
  a rationale for why a caller benefits from seeing "still posting") — nothing in `docs/assumptions.md` or
  the original task brief asked for that, and ADR 0003 already committed to full invisibility. If a real
  future need for this surfaces, it should be its own decision, not a side effect of closing this gap.
- **Also exclude `pending` from `findCommentForTenant`.** Rejected: it is not a listing a client observes
  directly, and the `externalId` check in `replyToComment` already makes a pending target functionally
  unreplyable — tightening the filter there would add no additional protection while narrowing a lookup used
  in a different context (resolving a reply target, not rendering a thread).

## Consequences

- `GET /v2/posts/:postId/comments` can no longer return a row with blank `authorName`/`externalId` — every
  row in the response now reflects a `posted` reply or a synced platform comment.
- `docs/schema.md`'s "Reply lifecycle" section already stated pending invisibility correctly (no change
  needed); this ADR is the record that the implementation now actually matches it.
- ADR 0003's status line is updated to point here, closing the gap it flagged.
- Tested directly: `postgres-comment.repository.test.ts` (`listCommentsForPost` excludes a pending reply,
  PGlite) and `comment.service.test.ts` (`getCommentsForPost` excludes a pending reply via the fake
  repository).
