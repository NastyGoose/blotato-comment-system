---
id: TASK-19
title: Gate on-demand sync behind a staleness check instead of running on every GET
status: done
priority: high
depends_on: [TASK-5]
parent: TASK-12
origin: followup
created: 2026-08-03
updated: 2026-08-04
---

## Goal

`docs/assumptions.md` ("Sync model") and `docs/design-decisions.md` (§1) both justify cache-in-DB over
live-passthrough on three grounds: read latency, platform rate limits, and offline queryability — the shared
premise being that a `GET` normally answers from the DB, with a live platform call only paying off on a cold
cache. ADR 0007's own "Consequences" section states this explicitly: "the first `GET` against a post with an
empty cache pays the adapter's latency inline ... acceptable for this scope."

The actual implementation does not match this: `getCommentsForPost` (`src/services/comment.service.ts`) calls
`adapter.getComments(...)` unconditionally on *every* call whose platform has `capabilities.getComments ===
true` — there is no staleness/TTL check gating whether a sync is actually needed. Every single `GET` against
a post — including repeat requests and every page of the same post's pagination — re-fetches from the live
platform API and re-upserts. This defeats the latency/rate-limit rationale for anything past the very first
request: a client polling a popular post's comments every few seconds would cause every poll to hit the live
platform API, which is exactly the outcome the cache-in-DB design was chosen to prevent.

Found during TASK-12's global review pass — see `docs/review-notes.md` for the full writeup (severity: High).
No existing test asserts "a second call does not re-invoke the adapter" (or the inverse) either way, so this
gap shipped silently.

## Acceptance criteria

- Add a staleness gate to `getCommentsForPost`'s sync step — e.g. track a `last_synced_at` per post (a new
  `posts` column, or derived from the max `comments.created_at`/`updated_at` for that post) and skip the
  adapter call when the post was synced within a configurable freshness window; only call the adapter when
  the cache is missing or stale.
- The freshness window should be injectable the same way `REPLY_DEDUPE_WINDOW_MS`/`now` already are in
  `CommentServiceDeps`, for deterministic tests.
- Preserve every existing documented behavior: capability-gated skip when `getComments` is unsupported: still
  a plain DB read; a live sync error still propagates (ADR 0007's fail-loud choice, unaffected by this
  change) — this task only changes *when* sync runs, not what happens once it does.
- New tests: a second `getCommentsForPost` call within the freshness window does not invoke the adapter again
  (assert call count on a spy/fake adapter); a call after the window elapses does; the very first call against
  a cold cache always syncs regardless of the window.
- Local gate stays green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.

## Notes / pointers

- ADR 0007 has a short addendum pointing here — read it first, don't re-litigate the on-demand-sync-inside-GET
  decision itself (still correct), only close the "every read, not just a cold one" gap.
- Out of scope for this task: a proactive backfill/cron (already named as a separate "what we'd do next" item
  in `docs/design-decisions.md` §7) — this task is about not re-syncing an already-warm cache, not about
  keeping a never-read post warm.

## Result

Added `posts.last_synced_at` (`migrations/0002_posts_last_synced_at.sql`, additive) — a dedicated column
rather than deriving from `comments` timestamps, since a derived value would conflate reply-posting time with
sync time and could never move for a post whose sync legitimately returns zero comments. Stamped via a new
`markPostSynced` repository method after every completed sync (implemented identically in both real and fake
repositories). `getCommentsForPost` skips the adapter call when synced within `SYNC_FRESHNESS_MS` (1 minute
default, injectable like `REPLY_DEDUPE_WINDOW_MS`); `null` (never synced) is always stale. Recorded as ADR
0016; ADR 0007's addendum updated to point at it as closed rather than left open. `docs/schema.md` updated
for the new column in the same change, avoiding the exact doc-drift class this whole followup chain exists to
catch. 5 new tests (4 service-tier staleness scenarios, 1 repository-tier `markPostSynced` round-trip). Gate
green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (91 tests passing across 10 files).
