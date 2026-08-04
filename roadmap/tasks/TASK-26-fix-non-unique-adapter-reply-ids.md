---
id: TASK-26
title: Fix non-unique stub-adapter reply ids and the unguarded markReplyPosted write
status: done
priority: high
depends_on: [TASK-24]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

Found by manual end-to-end verification (real `pnpm dev`, real Docker Compose Postgres, real HTTP) — not by
any automated test. **Replying to a second, distinct X or YouTube comment ever, in a persistent database,
fails with a `500`.** Root cause, confirmed by reading the code and reproducing live:

1. `src/platforms/registry.ts`'s `getPlatformAdapter(platform)` calls `createXAdapter()` /
   `createYoutubeAdapter()` **fresh on every single call** (already self-flagged as low-risk in TASK-12's
   review — "no current functional impact... worth knowing before a real adapter is built"). Each fresh
   instance's `replySeq` closure variable starts at `0`.
2. Both stub adapters generate their reply's native id from that counter:
   `tweet-reply-generated-${replySeq}` / `yt-reply-generated-${replySeq}`. Because the counter always
   restarts at `0` for a fresh instance, **every real (non-deduped) reply call generates the exact same
   first id** (`tweet-reply-generated-1`, `yt-reply-generated-1`), regardless of how many replies
   succeeded before it.
3. `comments` has `unique (platform, platform_comment_id)` (correctly, by design — this is the sync
   idempotency constraint, doing exactly its job). The second distinct reply's `markReplyPosted` write
   collides with the first reply's already-committed row and throws a Postgres unique-violation.
4. `replyToComment` in `src/services/comment.service.ts` only wraps the **adapter call** in
   `try/catch` — the subsequent `repository.markReplyPosted(...)` call is unguarded. When step 3's
   collision throws there, it propagates as a raw, unmapped exception → generic `500 internal_error`
   (`error-response.ts`'s `mapDomainError` has no case for it) — and the `pending` row inserted at the
   start of the request **is never transitioned to `failed`**, so it's stuck `pending` forever.
5. Consequence, also reproduced live: a client retry with the *same* text within the dedupe window then
   hits `findRecentReply`, which matches `reply_status in ('pending', 'posted')` — finds the stuck
   `pending` row — and returns it as a "successful" `201`, with the blank `authorName: ''`/`externalId: ''`
   placeholder fields a pending row always has. The client sees a fake success for a reply that was never
   actually confirmed.

Live reproduction transcript (via `curl` against a real running server + real Postgres):

```
POST /v2/comments/.../replies {"text":"Manual verification reply — thanks!"}
→ 500 {"error":{"code":"internal_error","message":"internal server error"}}
  (server log: duplicate key value violates unique constraint "comments_platform_platform_comment_id_key",
   Key (platform, platform_comment_id)=(x, tweet-reply-generated-1) already exists,
   thrown from markReplyPosted, uncaught)

POST /v2/comments/.../replies {"text":"Manual verification reply — thanks!"}  (identical retry)
→ 201 {"reply":{...,"authorName":"","externalId":"",...}}   (the stuck pending row, not a real success)
```

## Acceptance criteria

- **Fix the root cause**: change both stub adapters' generated native reply id from a per-instance
  incrementing counter to something collision-resistant regardless of adapter-instance lifetime — e.g.
  `randomUUID()`-based (`tweet-reply-${randomUUID()}`, `yt-reply-${randomUUID()}`). This also better reflects
  reality: a real platform API would never hand back a colliding id across independent calls: the
  incrementing-counter scheme was a stub-fidelity smell, not something a real adapter would ever do.
- **Fix the unguarded write**: extend `replyToComment`'s error handling so a failure in
  `repository.markReplyPosted(...)` (not just the adapter call itself) also transitions the pending row to
  `failed` rather than leaving it stuck `pending` forever, and still surfaces as a real error to the caller
  (not a misleading later `201`). Document the reconciliation explicitly: the platform *did* accept the
  reply in this scenario (unlike the adapter-call-failed case), so `failed` here means "we couldn't confirm
  it locally," not "the platform rejected it" — state this distinction in the code/ADR, don't leave it
  ambiguous.
- New tests pinning both fixes:
  - A repository/service-tier test proving two distinct (non-deduped) replies to the same platform, from a
    fresh adapter instance each time, do not collide on the generated native id.
  - A test proving that when the post-adapter-call DB write fails, the pending row ends up `failed`, not
    stuck `pending`, and the error surfaces as a real error to the caller — not a fake success on retry.
- Local gate stays green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`. Re-verify manually
  against a real Postgres (Docker Compose) that two distinct real replies to the same platform both succeed.

## Notes / pointers

- This is exactly the class of bug automated tests structurally couldn't catch: unit/fake-repository tests
  have no real uniqueness constraint to violate, and the e2e tier wipes its own previously-inserted rows
  before each run, so it never exercises "reply twice with different content" against a database that
  remembers the first reply.
- `TASK-12`'s review already named the "fresh adapter instance per call" pattern (L1) as low-risk/accepted —
  this task doesn't need to revisit that call *unless* fixing the id-generation scheme naturally removes the
  concern; state whether it does.
- Per the branch/PR convention (see the `wave-execution` skill), this lands as its own `fix/TASK-26-*`
  branch and PR.

## Result

Both fixes landed. **Fix 1**: both stub adapters mint `randomUUID()`-based native reply ids
(`tweet-reply-${randomUUID()}` / `yt-reply-${randomUUID()}`) instead of a per-instance counter; `replySeq`
removed entirely from both files (nothing else used it). **Fix 2**: `replyToComment` now wraps
`markReplyPosted` in its own `try/catch`, marking the pending row `failed` and rethrowing on failure instead
of leaving it stuck `pending` forever. ADR 0003 got an addendum documenting that `failed` now covers two
distinct cases (adapter-rejected vs. accepted-upstream-but-not-reconciled-locally — the worse, orphaned-write
case, logged at `error` with the adapter's `externalId` as the one thread back to the orphan).

Two new tests in `comment.service.test.ts`, each verified via git-stash-revert-then-rerun to confirm they
actually catch their respective bug (not just pass coincidentally): real-adapter-instance reply-id
uniqueness, and pending-row-becomes-failed-not-stuck on a post-adapter-call write failure (via a new
`FakeCommentRepository.failNextMarkReplyPosted` following the existing configurable-error precedent).

**Orchestrator independently re-verified end-to-end, not just the subagent's report**: local gate green (104
tests) and `pnpm test:e2e` green (4/4) confirmed fresh; then a from-scratch manual regression check — a new
disposable Compose Postgres, the real app booted via `pnpm dev`, three real distinct replies via `curl` to
the same target — all three real `201`s with distinct UUID-based `externalId`s and non-blank `authorName`,
the exact scenario that 500'd on the second call before this fix. This bug was originally found the same
way: manual end-to-end testing the user asked for, which the 104 automated tests + 4 e2e tests had all
missed (fakes have no real uniqueness constraint to violate; e2e wipes its own state before each run, never
exercising two distinct real replies against data that remembers the first one).
