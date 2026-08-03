# ADR 0006 — Platform adapter boundary: `AdapterComment` return type, two-tier capability signal, static registry

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-4 (platform adapter abstraction)

## Context

TASK-1 had already scaffolded a `PlatformAdapter` interface whose methods returned the canonical `Comment`
type directly. Implementing real adapters against that signature exposed that it was quietly wrong: an
adapter cannot honestly produce a `Comment.id` (our surrogate PK, assigned on persistence) or `Comment.postId`
(the caller already knows it — it's how the adapter was told which post's native id to fetch in the first
place, so having the adapter hand it back would be a fake round-trip, not real information the adapter
derived). The same is true of `parentCommentId`: an adapter sees only the platform's native parent id, and
resolving that to *our* surrogate comment id requires a `platform_comment_id` lookup only the comment service
(TASK-5) can do. Separately, the task's acceptance criteria require expressing "this platform doesn't support
this operation" cleanly rather than a generic throw, at two different grains: whether an operation exists on
a platform at all, versus whether one specific call is structurally impossible (e.g. YouTube only accepts
replies to top-level comments, not to another reply).

## Decision

1. **The adapter interface returns `AdapterComment = Omit<Comment, 'id' | 'postId'>`**, not `Comment`.
   `parentCommentId` is always `null` on the value an adapter returns; a native parent id, when one exists,
   travels in `metadata.nativeParentId` instead (already the documented fallback in `docs/assumptions.md`).
   The comment service (TASK-5) is responsible for attaching `id`/`postId` and resolving `parentCommentId`
   before persisting.
2. **"Unsupported" is expressed at two grains, both through the existing `UnsupportedOperationError`
   taxonomy — no second error type invented:**
   - A coarse, statically-readable `capabilities: Readonly<Record<AdapterOperation, boolean>>` field on every
     adapter, so a caller can branch on "does this platform's API expose this operation at all" without an
     invoke-and-catch.
   - A finer, data-dependent case still throws `UnsupportedOperationError` for a specific call that is
     structurally impossible even though the capability flag is `true` (the YouTube reply-to-a-reply case).
3. **The registry (`src/platforms/registry.ts`) is a plain code-level `Partial<Record<Platform,
   AdapterFactory>>` map**, not a dynamic/pluggable runtime registration mechanism — the code-side mirror of
   the closed-`Platform`-union, `CHECK`-constraint stance already recorded in ADR 0001. Only `x` and `youtube`
   have real adapters (per TASK-4's "1–2 concrete adapters" scope); the other 7 platforms resolve to the same
   `UnsupportedOperationError` an unregistered platform would.

## Alternatives considered

- **Leave the return type as `Comment` and have adapters fill `id`/`postId` with placeholder values** (e.g.
  empty string, or the input echoed back). Rejected as a silently weakened invariant — a caller reading the
  type signature would reasonably believe an adapter-returned `Comment.id` is real and usable, when it isn't.
- **A single boolean "supported" flag with no finer per-call signal.** Rejected: it can't express the YouTube
  reply-to-a-reply case, which is `true` at the operation level but fails for a specific call — collapsing
  both into one flag would either falsely report YouTube replies as fully unsupported, or silently let a
  structurally-invalid call through.
- **A dynamic/pluggable adapter registry** (config-driven registration, loaded at runtime). Rejected — this
  is exactly the "DB-driven lookup table" / runtime-extensibility model `docs/assumptions.md` already ruled
  out in favor of compile-time exhaustiveness checking over the closed `Platform` union.

## Deliberately not generalized

- No "like a comment," edit, delete, or moderation operation on the interface — out of scope per
  `docs/assumptions.md`.
- No arbitrary custom-fields mechanism beyond `metadata: Record<string, unknown>` — one escape hatch, not a
  per-platform schema extension point.
- No capability finer than "supported at all" as a static field (e.g. no `maxThreadDepth`) — threading-depth
  differences are handled entirely through `parentCommentId`/`metadata.nativeParentId`, not a new capability
  axis.

## Consequences

- Adding platform #10 touches exactly four places: a new adapter file, one new registry entry, widening the
  `Platform` union, and widening the DB `CHECK` constraint (ADR 0001) in a migration — never fewer, and the
  registry itself makes forgetting the entry a runtime `UnsupportedOperationError`, not a silent no-op.
- TASK-5's comment service owns attaching `id`/`postId`/resolved `parentCommentId` to whatever an adapter
  returns before persisting — this is now a hard dependency TASK-5 must implement, not an optional nicety.
- Verified in `src/platforms/registry.test.ts` and `src/platforms/adapters/{x,youtube,fake}.adapter.test.ts`
  (43 tests total for this wave).
