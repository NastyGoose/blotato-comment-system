---
id: TASK-18
title: Exclude pending replies from GET .../comments (or explicitly document their visibility)
status: done
priority: high
depends_on: [TASK-5, TASK-6]
parent: TASK-12
origin: followup
created: 2026-08-03
updated: 2026-08-04
---

## Goal

ADR 0003 and `docs/schema.md` ("Reply lifecycle") both describe the reply flow as fully invisible to readers
until it resolves: "a client never observes a `pending` reply," and only `pending`/`posted` rows are
considered "for the purposes of the dedupe lookup" — but the actual `GET` read path does not exclude
`pending` rows from the comment listing itself.

`listCommentsForPost` (`src/db/postgres-comment.repository.ts`) filters `where ... and (reply_status is
null or reply_status <> 'failed')` — this excludes `failed` but *includes* `pending`. `FakeCommentRepository`'s
`isVisibleReply` has the same behavior. Concretely: `replyToComment` inserts a `pending` row, then calls the
platform adapter, then updates the row to `posted`/`failed` — there is a real window between those two steps.
A `GET /v2/posts/:postId/comments` request that lands in that window returns the in-flight reply with
`authorName: ''` (the placeholder `insertPendingReply` writes), `externalId: ''` (mapped from `null`), and
`createdAt` equal to ingestion time rather than platform time (since `platformCreatedAt` is still `null`) —
an incomplete-looking row with no field indicating it is still pending, since `origin`/`reply_status` are
never serialized in the API response.

Found during TASK-12's global review pass — see `docs/review-notes.md` for the full writeup (severity: High).
No existing test asserts pending-row invisibility either way (`postgres-comment.repository.test.ts` only
tests that a `failed` reply is excluded from `listCommentsForPost`, never that a `pending` one is), so this
gap shipped silently.

## Acceptance criteria

- Decide and implement one of: (a) exclude `reply_status = 'pending'` from `listCommentsForPost` (both the
  real and fake repository), matching the ADR 0003 invisibility claim literally, or (b) if a deliberate
  decision is made to keep pending rows visible (e.g. because a caller benefits from seeing "a reply is in
  flight"), update ADR 0003/`docs/schema.md` to say so accurately instead, and make the row well-formed
  (e.g. a real placeholder `authorName`, or a `status` field the client can act on) rather than leaking
  internal-implementation blanks.
- Whichever direction is chosen, add a repository-tier test that pins the decided behavior (a still-pending
  reply is/is not present in `listCommentsForPost`'s result, exactly), so a future change can't silently
  reverse it again.
- Local gate stays green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.

## Notes / pointers

- ADR 0003 has a short addendum pointing here — read it first.
- This is unrelated to ADR 0008's already-accepted reply-dedupe concurrency gap (two concurrent identical
  *replies* both posting) — this is about a concurrent *read* observing an in-flight reply's incomplete row,
  a different failure mode.
- `priority: high` (unlike most followups) because it's a real, currently-shipping data-quality/correctness
  issue on one of the two required operations, not a hypothetical.

## Result

Chose (a): excludes `reply_status = 'pending'` from `listCommentsForPost` in both repositories (`reply_status
is null or reply_status = 'posted'`), matching ADR 0003's existing invisibility claim literally rather than
widening the API surface to expose in-flight state. `findCommentForTenant` (target resolution, not a listing)
and `findRecentReply` (the idempotency lookup, which needs to see `pending` rows to work at all) were
deliberately left untouched — both reasoned through explicitly, not just left alone. Two new pinning tests
(PGlite repository tier + fake-backed service tier). Recorded as ADR 0018; ADR 0003's addendum updated to
point at it as closed. Gate green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (101 tests
passing across 10 files).
