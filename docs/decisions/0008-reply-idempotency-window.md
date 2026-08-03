# ADR 0008 — Reply idempotency: a fixed server-side dedupe window, not concurrency-safe by design

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-5 (comment domain service)

## Context

ADR 0003 already decided the reply-lifecycle state machine (`pending → posted | failed`) and that the natural
key `(accountId, parentCommentId, text)` is a non-unique, time-bounded dedupe lookup rather than a hard DB
constraint — because a static constraint can't express "genuinely identical replies are fine months apart."
TASK-5 had to pick the actual window length and decide where it lives.

## Decision

The window is a **fixed 5-minute constant** (`REPLY_DEDUPE_WINDOW_MS`), internal to the service — not
caller-configurable per request, and not a client-supplied `Idempotency-Key` (already ruled out in
`docs/assumptions.md`). Before posting, `replyToComment` looks up `findRecentReply({ accountId,
parentCommentId, text, since: now - windowMs })`; a match short-circuits to the existing row instead of
calling the adapter again. The lookup only matches `reply_status in ('pending', 'posted')` — a `failed`
attempt never blocks a genuine retry, matching ADR 0003's "a failed row is inert to every reader." The clock
(`now()`) is injectable in `CommentServiceDeps` specifically so the window's expiry behavior is deterministically
testable rather than depending on real wall-clock delay in a test.

**Known, accepted gap — not concurrency-safe:** the dedupe check-then-insert is two separate operations, not
one atomic one. Two truly concurrent identical requests can both pass `findRecentReply` (neither sees the
other's not-yet-committed `pending` row) and both proceed to call the adapter, producing two upstream replies
instead of one. This is accepted for this scope: ADR 0003 deliberately rejected a hard unique DB constraint on
the natural key (it would forever block legitimate repeats), and true concurrent-request de-duplication would
need either a short-lived advisory lock or a unique constraint scoped to the dedupe window itself (e.g. a
generated "window bucket" column) — both are real fixes, but overkill for a take-home whose reply path is a
single synchronous request, not a high-concurrency production endpoint.

## Alternatives considered

- **A client-supplied `Idempotency-Key` header.** Already rejected in `docs/assumptions.md`: a natural key is
  sufficient for this scope and avoids asking API consumers to generate one.
- **A caller-configurable window** (e.g. a query parameter). Rejected: the window is an implementation detail
  of the dedupe mechanism itself, not a policy a consumer should be able to widen or shrink per call — doing
  so would let a client accidentally (or deliberately) defeat the protection.
- **Fixing the concurrency gap now** with an advisory lock or a bucketed unique constraint. Rejected for this
  pass: no test in the required matrix exercises true concurrent requests, and the fix adds real complexity
  (lock scope, bucket-boundary edge cases) for a scope where a single synchronous request per reply is the
  norm. Flagged explicitly here rather than silently shipped, per the "don't encode a weakened invariant
  quietly" rule.

## Consequences

- A retried reply within 5 minutes of an identical one (same account, same parent, same text) never
  double-posts — the required behavior — but only under sequential/near-sequential retries, not true
  concurrency.
- This is an explicit candidate for `docs/design-decisions.md`'s "what we'd do next" section (TASK-7): an
  advisory lock (`pg_advisory_xact_lock` on a hash of the natural key) is the natural next step if concurrent
  identical requests become a real scenario.
- Verified in `src/services/comment.service.test.ts` (idempotent retry within the window; posts again once the
  window has passed; a `failed` prior attempt doesn't block a retry).
