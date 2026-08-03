# ADR 0007 — On-demand sync as an internal step inside `getCommentsForPost`

**Status:** accepted — gap noted 2026-08-03 (TASK-12 review): this ADR's "Consequences" section implies only
a *cold-cache* `GET` pays the adapter's latency, but the actual code has no staleness/TTL gate — sync runs on
every `GET`, not only the first, which weakens the latency/rate-limit rationale in `docs/assumptions.md`
"Sync model" for anything past the first request. Tracked as
`roadmap/tasks/TASK-19-gate-on-demand-sync-behind-staleness-check.md`. The on-demand-sync-inside-`GET`
decision itself still stands.

**Date:** 2026-08-03
**Task:** TASK-5 (comment domain service)

## Context

`docs/assumptions.md` ("Sync model") states two things that look like they conflict once an actual `GET`
handler has to be written: `GET` reads "always serve from our DB, never a live upstream call," and separately
"TASK-4/5 assume a `syncComments` operation exists on the adapter/service boundary that can be called
**on-demand (e.g., when a user opens a post's comment view)**." TASK-6's routes expose only `GET
.../comments` and `POST .../replies` — there is no separate sync endpoint for a client to call, and no cron
exists (explicitly out of scope). If sync is never triggered by anything, the DB cache never gets populated
past its initial ingestion, which defeats the point of having a cache-in-DB model at all for a fresh post.

## Decision

`getCommentsForPost` triggers sync as an **internal, non-observable step** of the same request that serves
the read:

1. Resolve the post → account → platform.
2. If `adapter.capabilities.getComments` is `true`: call `adapter.getComments(...)`, then upsert each
   result into `comments` (keyed on `(platform, platform_comment_id)`) and resolve any `metadata.nativeParentId`
   to a surrogate `parentCommentId` in a second pass (see "two-pass parent resolution" below).
3. Always serve the response from `repository.listCommentsForPost` — a DB read, unconditionally, whether or
   not step 2 ran.

If the platform can't sync at all (`capabilities.getComments === false`), step 2 is skipped silently and the
existing DB cache is served as-is — a `GET` never fails just because a platform lacks live-fetch support. Any
*other* adapter error during the sync step (`UpstreamPlatformError`, `RateLimitedError`) is **not** swallowed
and propagates to the caller — a live sync failure is a real problem, not something to paper over with a
stale or empty result.

**Two-pass parent resolution:** because a fetched batch can contain a reply before its parent in fetch order,
pass 1 upserts every comment with `parentCommentId` left untouched; pass 2 walks the upserted rows and, for
any carrying `metadata.nativeParentId`, looks it up via `findByExternalId` and sets the surrogate pointer.
This makes resolution independent of both in-batch fetch order and prior syncs (a reply's parent from an
earlier sync is still found).

## Alternatives considered

- **A separate, dedicated sync endpoint/operation** the client (or a future cron) calls explicitly, with
  `GET` purely reading whatever is already cached. Rejected for this scope: it would require TASK-6 to expose
  an endpoint the brief never asked for, and — with no cron wired (explicitly out of scope) — would leave the
  cache permanently stale for any post no one has proactively synced. The chosen design gets "on-demand, e.g.
  when a user opens a post's comment view" for free from the read path that already exists.
- **`GET` calls the adapter live and returns its result directly**, bypassing the DB read. Rejected: this is
  exactly the live-passthrough model `docs/assumptions.md` already rejected (couples every read's latency/
  quota to the platform, no offline queryability) — the whole point of this decision is that the *caller*
  never observes anything but a DB-backed read.
- **Swallow sync errors and always return whatever's in the DB**, even on an adapter failure. Rejected: this
  would silently hide a genuine upstream problem (e.g. the account's token was revoked) behind a
  quietly-successful-looking response — a caller has no way to distinguish "up to date" from "sync is
  currently broken."

## Consequences

- The first `GET` against a post with an empty cache pays the adapter's latency inline (no separate priming
  step) — acceptable for this scope; a future backfill/cron job (already noted as a future extension in
  `docs/assumptions.md`) would remove this cold-start cost.
- A platform whose adapter doesn't support `getComments` (a future adapter with `capabilities.getComments:
  false`) can still serve `GET` from whatever was ingested by other means — the read path degrades
  gracefully rather than failing.
- Verified in `src/services/comment.service.test.ts` (sync-then-serve, capability-gated skip, error
  propagation) and `src/db/postgres-comment.repository.test.ts` (the upsert + parent-resolution behavior
  against real Postgres via PGlite).
