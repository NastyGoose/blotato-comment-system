# ADR 0003 — Reply lifecycle: reconciling `pending → posted | failed` with a synchronous reply

**Status:** accepted — visibility gap noted 2026-08-03 (TASK-12 review), closed 2026-08-04 (TASK-18): "no
client-facing API surface exposes `pending` as a status" was true for the `reply_status` field itself (never
serialized), but `listCommentsForPost`'s filter (`reply_status <> 'failed'`) did not exclude `pending` rows
from the listing — a `GET` landing between `insertPendingReply` and `markReplyPosted`/`markReplyFailed` could
return the in-flight row with placeholder/blank fields. Closed by
[ADR 0018](0018-exclude-pending-replies-from-listing.md) — `listCommentsForPost` now excludes `pending` too.
The lifecycle/idempotency design itself was never in question. Addendum 2026-08-04 (TASK-26) below.

**Date:** 2026-08-03
**Task:** TASK-3 (database schema)

## Context

Two prior decisions look, read literally, like they conflict. `docs/assumptions.md` ("Reply semantics")
decided a reply is posted to the platform **synchronously** within the request — not queued — and that "if
the upstream call fails, we surface `UpstreamPlatformError` and do not persist a local row." TASK-3's
acceptance criteria separately require modeling "the reply not yet confirmed by the platform" as an explicit
`pending`/`failed`/`posted` state machine. If a row is never written until the outcome is already known,
there is seemingly no window in which a `pending` state could ever be observed.

## Decision

The request stays synchronous end-to-end from the **caller's** point of view (no polling endpoint, a failed
call surfaces as an in-request error with no reply visible through the API) — but internally, the write path
is:

1. Insert a `comments` row with `origin = 'reply'`, `reply_status = 'pending'`, `platform_comment_id = null`,
   before calling the adapter.
2. Call `PlatformAdapter.replyToComment`.
3. On success: update the row to `reply_status = 'posted'` with the platform's native id + timestamp.
4. On failure: update the row to `reply_status = 'failed'`, then surface `UpstreamPlatformError`.

`failed` rows are kept (not deleted) for audit, but are inert for every reader — `GET` comments and the
reply-idempotency lookup both only consider `pending`/`posted` rows — so a failed attempt is functionally
invisible to the rest of the system, matching "do not persist a local row" at the level of *observable
effect* rather than literal DB writes. Enforced with `CHECK ((origin = 'reply') = (reply_status IS NOT
NULL))`: a platform-sourced comment can never carry a reply status, and a reply must always carry one.

The reply-idempotency natural key `(accountId, parentCommentId, text)` (scoped to a short window, per
`docs/assumptions.md`) is a plain **partial index**, not a `unique` constraint — a hard constraint would
forever forbid two genuinely identical replies (same account, parent, and text) posted months apart, which
is a real, legitimate case, not just a retry. The window-scoping is time-bounded and a static constraint
can't express that; the actual dedupe decision is made in the service layer (TASK-5), the index just makes
its lookup an index scan instead of a sequential scan.

## Alternatives considered

- **No `pending` state — write the row only after the platform call returns**, exactly matching the literal
  wording of the assumptions doc. Rejected: this leaves a crash between "the platform accepted the reply"
  and "we wrote the row recording that" with **no record at all** that the reply might already exist
  upstream — a client retry (or our own later sync) could double-post with nothing to detect it against.
- **A hard `unique` constraint on the natural key** instead of a partial index. Rejected: it would silently
  and permanently block a legitimate later reply that happens to repeat the same text to the same parent,
  which the "short window" framing in the assumptions doc explicitly does not intend.

## Consequences

- The internal state machine (`pending → posted | failed`) exists purely for crash-recovery/detectability;
  no client-facing API surface exposes `pending` as a status a caller can observe.
- The idempotency window itself (how "short" is enforced) is a service-layer responsibility (TASK-5), not a
  schema-enforced invariant — the index only makes that lookup efficient, it doesn't implement the policy.
- Tested directly in `test/schema.test.ts` ("reply lifecycle — origin / reply_status invariant").

## Addendum 2026-08-04 (TASK-26) — `failed` now covers two distinct failure modes

TASK-26 found and fixed two bugs: the stub adapters' generated native reply id was drawn from a
per-adapter-instance counter that restarts at `0` on every `getPlatformAdapter` call (adapters are
constructed fresh per call, per the existing note above), so a second real reply on a persistent DB
collided with the first on `comments`' `(platform, platform_comment_id)` unique constraint; and
`replyToComment`'s `try/catch` only wrapped the adapter call, not the subsequent `markReplyPosted` write —
so that collision (or any other write failure at that step) threw unguarded, left the `pending` row stuck
forever, and let a same-text client retry land on `findRecentReply`'s dedupe path and return the stuck row
as a fake `201` with blank `authorName`/`externalId`.

The id-generation fix (both stub adapters now mint `randomUUID()`-based native ids, collision-resistant
regardless of adapter-instance lifetime) removes that specific trigger. The write-path fix is the more
durable one: `replyToComment` now also wraps the `markReplyPosted` call in `try/catch`, and on failure there
calls the same `repository.markReplyFailed(pending.id)` used for an adapter-call failure, then rethrows.

This means `reply_status = 'failed'` no longer has one meaning — it now covers two states this ADR's
original decision did not distinguish:

- **Adapter-call failure** (the original case): the platform never accepted the reply. `failed` means "the
  platform rejected it" — no orphaned data anywhere.
- **Post-adapter-call write failure** (new, TASK-26): the platform *did* accept the reply — `adapter
  .replyToComment` returned successfully — but the local write recording that outcome then failed. `failed`
  here means "we couldn't confirm/record it locally," not "the platform rejected it." The reply may exist
  upstream with no local record beyond this `failed` row (which carries no `platform_comment_id`, since the
  write that would have set it is exactly what failed).

Both cases stay functionally invisible to readers (`failed` rows are excluded from `listCommentsForPost` and
`findRecentReply`, per the original decision) — a caller sees a real error either way, never a fake success.
The distinction matters for **operators**, not callers: the second case is a worse failure mode (accepted
upstream, orphaned locally) than the first (cleanly rejected, nothing to reconcile), so
`comment.service.ts`'s `replyToComment` logs it at `error` with the adapter-returned `externalId` attached —
the one thread that could tie the orphan back to the upstream side if a human ever needs to reconcile it
manually. No schema change and no new `reply_status` value: a third enum value would only matter if
something downstream needed to treat the two cases differently, and nothing today does.
