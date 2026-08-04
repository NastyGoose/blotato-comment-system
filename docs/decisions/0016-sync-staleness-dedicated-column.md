# ADR 0016 — Sync staleness tracked via a dedicated `posts.last_synced_at` column

**Status:** accepted
**Date:** 2026-08-04
**Task:** TASK-19 (gate on-demand sync behind a staleness check)

## Context

ADR 0007 justified on-demand sync inside `getCommentsForPost` on cache-in-DB's usual grounds (latency, rate
limits) but never gated *when* that sync actually re-runs — every `GET` re-synced unconditionally, defeating
the rationale for anything past the first request (found by TASK-12's review, tracked as this task). Closing
that gap needs a way to know how recently a post's comments were actually refreshed from its platform.

## Decision

Add a dedicated `posts.last_synced_at timestamptz` column (`migrations/0002_posts_last_synced_at.sql`,
additive/idempotent), stamped via a new `markPostSynced(postId, timestamp)` repository method called
unconditionally after every completed adapter sync call — including one that returns zero comments.
`getCommentsForPost` skips the adapter call when `now() - last_synced_at < syncFreshnessMs` (default one
minute, injectable the same way `REPLY_DEDUPE_WINDOW_MS` already is); `null` (never synced) is always stale.

## Alternatives considered

- **Derive staleness from `max(comments.created_at)`/`updated_at` for the post**, avoiding a new column
  entirely. Rejected on two independent grounds: (1) `replyToComment` also writes `comments` rows for that
  post, so a derived "last write" timestamp would conflate "someone replied" with "we synced from the
  platform" — a burst of replies with no new platform comments would look falsely fresh. (2) A post whose
  live sync legitimately returns zero comments (nothing posted since last sync) would never move a derived
  max-timestamp at all, making it permanently stale by this measure and defeating the whole point of the gate.
  A dedicated column stamped on every completed sync attempt — success with zero results included — has
  neither failure mode.
- **A caller-tunable freshness window** (e.g. a query parameter). Rejected for the same reason
  `REPLY_DEDUPE_WINDOW_MS` isn't caller-tunable: this is a cache policy, not something a consumer should widen
  or shrink per request.

## Consequences

- A post's very first `GET` always syncs (no `last_synced_at` yet) — unchanged from ADR 0007's original
  cold-cache behavior.
- Every read path that returns a `PostRecord` (`findPostForTenant`) now carries `lastSyncedAt` — both the real
  and fake repository implement this identically, per the port interface contract.
- `docs/schema.md` was updated in the same change to describe the new column, avoiding the exact
  doc-vs-migration drift class TASK-12's review pass was built to catch.
- Verified in `src/services/comment.service.test.ts` (cold-cache always syncs; within-window skip; post-window
  re-sync; capability-gated skip stays adapter-untouched regardless of staleness) and
  `src/db/postgres-comment.repository.test.ts` (`markPostSynced`/`last_synced_at` round-trip against real
  Postgres via PGlite).
