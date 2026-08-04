# Assumptions & scope

The brief intentionally leaves details unspecified so the take-home tests judgment, not spec-following. This
doc states each gap and the position we took, so a reviewer can evaluate a decision instead of guessing at one.
Cross-referenced from the root `README.md` and expanded into concrete artifacts in `docs/schema.md` (TASK-3),
`docs/api.md` (TASK-6), and `docs/design-decisions.md` (TASK-7).

## Scope of "comment": threading depth

**Position:** two logical tiers — a top-level comment on a post, and replies to a comment — but the schema
models it with a single self-referencing `parentCommentId`, not a fixed `depth` column.

Platforms disagree on how deep native threading goes: X and Bluesky support long reply chains, YouTube and
Instagram effectively cap at one visible reply level, Threads and TikTok sit in between. Rather than picking one
platform's depth as canonical, `Comment.parentCommentId` (see `src/domain/types.ts`) points at whatever comment
it was actually posted in reply to — ours if we have it, otherwise `null` with the platform's native parent id
preserved in `metadata`. This lets deep native threads round-trip without us inventing structure a platform
doesn't have, and lets a shallower platform's flat replies work with the same column. The two operations the
brief requires — "retrieve comments for a post" and "reply to a comment" — don't require us to render an
arbitrary-depth tree; a consumer can reconstruct exactly as much nesting as it wants to display from the parent
pointers. We do not build UI-side thread-collapsing or a materialized depth/path column — out of scope until a
consumer needs it (see [design-decisions.md](design-decisions.md) for the cheaper alternatives we rejected).

## Sync model: live fetch vs. cache-in-DB

**Position:** cache-in-DB, with an explicit sync boundary. Comments are ingested from each platform's API into
our Postgres tables; `GET` reads always serve from our DB, never a live upstream call.

Reasons:

- **Latency and fan-out:** a post's comments living on a single platform is one round trip; retrieving "for a
  published post" implies the API owns that post, so a live-fetch design would mean an upstream call on every
  read, multiplied by however many platforms a workspace has connected. Caching makes reads O(our DB), not
  O(slowest platform).
- **Rate limits:** all 9 platforms rate-limit comment-listing endpoints; a cache absorbs read traffic instead of
  spending platform quota on every page load.
- **Reply idempotency needs a source of truth anyway** (see below) — once we're storing replies locally to dedupe
  them, storing inbound comments the same way is a small marginal cost, not a new mechanism.

Trade-off accepted: our data can lag the platform's true state between syncs. We treat that as acceptable for a
scheduling tool (comments aren't safety-critical, sub-minute staleness is fine) and explicitly out of scope is
building a polling scheduler or webhook listener to keep the cache warm — TASK-4/5 assume a `syncComments`
operation exists on the adapter/service boundary that can be called on-demand (e.g., when a user opens a post's
comment view) or on a cron; wiring the cron itself is a future extension, not part of this deliverable.

## Reply semantics: immediate vs. queued, and idempotency

**Position:** a reply is posted to the platform **synchronously** within the request — not queued like a
scheduled post — but the write path is idempotent so a client retry can never double-post.

Blotato's scheduled-post queue exists because *scheduling* is the product ("post this Tuesday at 9am"); a reply
to an existing comment is inherently reactive and time-sensitive — queuing it would defeat the point of
replying in a live conversation. So `POST` reply → adapter call → platform → response, in one request. If the
upstream call fails, we surface `UpstreamPlatformError` (see `src/domain/errors.ts`) and do not persist a local
row, so the caller's retry is safe to re-issue the same request.

Idempotency itself does not rely on the client remembering to retry safely — it's enforced with a natural key: a
reply row's uniqueness is derived from `(accountId, parentCommentId, text)` scoped to a short window, so an
identical retried request short-circuits to the already-created reply instead of posting twice. (`docs/schema.md`
specifies the exact constraint.) We do not implement a client-supplied `Idempotency-Key` header — a natural key
is sufficient for this scope and avoids asking API consumers to generate one; revisit if real usage shows
legitimate identical replies need to be distinguishable.

## Multi-platform normalization

**Position:** adapters normalize platform-native comment shapes into the canonical `Comment` type
(`src/domain/types.ts`) at the adapter boundary (`src/platforms/adapter.ts`); nothing platform-shaped escapes
into the service or routes layer.

- **Native id preserved:** `externalId` always holds the platform's own comment id, so replies and future syncs
  can address the platform API correctly; our own `id` is a surrogate (uuid) used everywhere internally.
- **Platform-specific extras preserved, not discarded:** fields with no canonical equivalent (e.g., a YouTube
  like count, an X reply-restriction flag) go into `metadata: Record<string, unknown>` rather than being dropped
  or forcing new canonical columns per platform quirk.
- **`Platform` is a closed TypeScript union today** (`instagram | tiktok | ... | youtube`), not a DB-driven
  lookup table. Adding platform #10 means adding a union member + an adapter implementation + a migration to
  widen the `platform` check constraint — a code change, not a config change. We chose compile-time safety
  (exhaustiveness checking over `Platform` in the service/adapter registry) over runtime-only extensibility,
  since the brief's "more platforms in future" reads as an architectural axis to prove out (the adapter
  interface), not a requirement that platforms be addable without a deploy.

## Auth / tenancy

**Position:** every endpoint reuses the existing `blotato-api-key` header; missing or invalid → `401`. We assume
the key already resolves to a tenant/workspace elsewhere in Blotato's real system (out of scope to redesign) —
here we only assume that resolution exists and gates ownership.

Ownership chain mirrors the real API's `accountId`-centric model: `comment → post → account (accountId) →
platform`, and the account belongs to the tenant identified by the api key. A request for a post/comment whose
account belongs to a different tenant is treated identically to one that doesn't exist — we return `404` rather
than `403` in both cases, to avoid confirming another tenant's resource exists (standard existence-leak
avoidance). This is a stance worth flagging explicitly since the brief doesn't specify it.

## Out of scope

Explicitly not built, and treated as future extensions rather than gaps in this submission:

- **Moderation** — hiding/reporting/spam-filtering comments.
- **Likes/reactions** on comments or replies.
- **Webhooks / real-time push** — ingestion is pull/sync-based (see sync model above), not event-driven.
- **Editing or deleting** a comment or a reply once posted.
- **Cursor-based pagination** — `GET` comments takes basic `limit`/`offset`; a stable cursor (e.g.
  keyset-by-`createdAt,id`) is the obvious upgrade once result sets get large, but offset is sufficient to prove
  out the read path here.
- **Cron/scheduler wiring for cache refresh** — the sync boundary exists at the service/adapter layer; an actual
  polling job is not stood up.
- **Retry/backoff policy for upstream platform errors** — `RateLimitedError`/`UpstreamPlatformError` are surfaced
  to the caller; automatic backoff-and-retry is a future extension.

## Extensibility as a first-class stance

9 platforms today, "more in future" per the brief — the axis this take-home is actually testing. The
`PlatformAdapter` interface (`src/platforms/adapter.ts`) is the seam: `getComments` and `replyToComment` are the
only two methods a new platform must implement, both returning/accepting the canonical `Comment` shape. Adding a
platform means: implement the adapter, register it, extend the `Platform` union and DB check constraint — the
service layer, routes, and schema are untouched. See `docs/design-decisions.md` for the alternatives considered
(e.g., a fully dynamic platform registry with no union type) and why we rejected them for this scope.
