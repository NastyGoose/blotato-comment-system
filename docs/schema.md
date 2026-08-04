# Database schema

Backs the comment system: retrieving comments for a published post and replying to a comment, across the 9
supported platforms. DDL lives in [`migrations/0001_init.sql`](../migrations/0001_init.sql) plus
[`migrations/0002_posts_last_synced_at.sql`](../migrations/0002_posts_last_synced_at.sql) (TASK-19's staleness
gate); this doc explains the shape and the reasoning. Builds directly on the positions already taken in
[`docs/assumptions.md`](assumptions.md) (cache-in-DB sync, synchronous-but-idempotent reply, single
self-referencing thread pointer, closed `Platform` union, 404-not-403 tenancy) — this document does not
re-litigate those, only implements them.

## ERD

```mermaid
erDiagram
  social_accounts ||--o{ posts : "has"
  posts ||--o{ comments : "has"
  comments ||--o{ comments : "parent_comment_id (replies)"

  social_accounts {
    uuid id PK
    uuid tenant_id
    text platform
    text external_account_id
    timestamptz deleted_at
    timestamptz created_at
    timestamptz updated_at
  }

  posts {
    uuid id PK
    uuid account_id FK
    text platform
    text platform_post_id
    timestamptz last_synced_at
    timestamptz deleted_at
    timestamptz created_at
    timestamptz updated_at
  }

  comments {
    uuid id PK
    uuid post_id FK
    uuid account_id FK
    text platform
    uuid parent_comment_id FK
    text author_name
    text text
    jsonb metadata
    text platform_comment_id
    text origin
    text reply_status
    timestamptz platform_created_at
    timestamptz deleted_at
    timestamptz created_at
    timestamptz updated_at
  }
```

## `externalId` (TypeScript) ↔ DB column mapping

The `Comment` domain type (`src/domain/types.ts`) calls the platform's native comment id `externalId`. The task
brief's wording predates that code and calls the same concept `platform_comment_id`. They are **the same value**
— `comments.platform_comment_id` is the column that `Comment.externalId` round-trips through. Likewise, a
platform's native post id is `posts.platform_post_id`; the domain layer doesn't yet model posts as their own
type (only `Comment.postId`, a surrogate uuid pointing at `posts.id`), so there is no second `externalId` mapping
to reconcile there yet — noted here so a future `Post` domain type knows which column it maps to.

## Why not a JSON blob per platform

An alternative design stores each platform's raw comment payload as a single `jsonb` column per row and skips
the canonical columns entirely. Rejected: the two required operations — list comments for a post, ordered, and
find replies for a comment — both filter and sort on fields (`post_id`, `parent_comment_id`,
`platform_created_at`) that a database can only index and sort efficiently as real columns. A `jsonb`-only
design pushes that sort/filter cost onto every read (extracting and casting a JSON field per row) and forces the
service layer to know every platform's raw shape just to paginate. Instead: normalize the fields every platform
comment shares (`author_name`, `text`, `platform_created_at`, the id chain) into real columns, and keep only the
platform-specific extras that don't have a canonical equivalent (e.g. a YouTube like count, an X
reply-restriction flag) in `comments.metadata jsonb`. This is the same split the adapter boundary already makes
in code (`docs/assumptions.md` "Multi-platform normalization") — the schema is its DB-side mirror, not a second
decision.

## Table rationale

### `social_accounts`

The `accountId`-centric root of the ownership chain (`comment → post → account → platform`, per
`docs/assumptions.md` "Auth / tenancy"). `tenant_id` is carried directly so the 404-not-403 ownership check
(`comment/post → account.tenant_id == caller's tenant`) is a single join away; the tenant/user system itself is
assumed to exist elsewhere in Blotato's real stack and is out of scope here — this column is the minimal seam
needed to implement the check, not a reimplementation of tenancy. `unique (platform, external_account_id)`
prevents connecting the same platform account twice. `unique (id, platform)` exists only so `posts` can hold a
composite foreign key back to this table (see below) — it doesn't add a new invariant on its own since `id` is
already unique as the primary key.

### `posts`

A published post, identified by our surrogate `id` plus the platform's native `platform_post_id` (dedupe target:
`unique (platform, platform_post_id)`). `platform` is denormalized from `social_accounts.platform` — see the
next paragraph for why that's safe here rather than a drift risk.

`last_synced_at` (added by `migrations/0002_posts_last_synced_at.sql`, TASK-19) is stamped by
`getCommentsForPost`'s on-demand sync step every time it completes a live adapter call — including a
zero-comment result — and is what the staleness gate checks before deciding whether the next `GET` needs to hit
the adapter again. A dedicated column rather than deriving it from `comments` timestamps: replies posted through
this API touch `comments` rows too, which would conflate "someone replied" with "we synced from the platform,"
and a post whose live sync legitimately returns zero comments would never move a derived timestamp at all.

### `comments`

Holds both platform-sourced comments and replies we created (see "Reply lifecycle" below) in a single table,
distinguished by `origin`. `account_id` and `platform` are both denormalized from `posts` for two independent,
non-optional reasons, not just as a read-path shortcut: (1) the `Comment` domain type carries `accountId` and
`platform` as direct fields (`src/domain/types.ts`), so the row has to carry them directly to round-trip that
shape without a join, and (2) the acceptance-criteria dedupe constraint is stated as `(platform,
platform_comment_id)` directly on the comment, not `(account.platform, ...)`.

## Denormalize-but-pin: composite foreign keys instead of trusting application code

Denormalizing `platform` (and `account_id`) onto child tables creates an obvious risk: nothing stops a bug from
writing a `comments` row whose `platform` doesn't match its `posts.platform`, or whose `account_id` doesn't
belong to its `post_id`. Rather than accept that as an application-level invariant enforced only by discipline,
the migration adds a `unique (id, platform)` / `unique (id, account_id)` on the parent table and a **composite
foreign key** from the child (`foreign key (post_id, platform) references posts (id, platform)`, similarly for
`account_id`, and `posts (account_id, platform) references social_accounts (id, platform)`). This makes the
denormalized copy provably consistent with its source at the database level — a bad insert is rejected by a
constraint, not caught later by a data-quality job. The schema-contract tests
(`test/schema.test.ts`, "denormalized account_id / platform integrity") assert both directions are rejected.

## `platform`: CHECK constraint, not ENUM, not a lookup table

`docs/assumptions.md` already decided `Platform` is a closed TypeScript union, extended by a code change plus a
migration, explicitly **not** a DB-driven lookup table. This schema implements that with a `CHECK (platform IN
(...))` constraint, repeated identically on every table with a `platform` column, rather than:

- **A native Postgres `ENUM` type** — rejected because widening it (`ALTER TYPE ... ADD VALUE`) has historically
  had transactional restrictions (can't run in the same transaction as using the new value on older Postgres
  versions) and Supabase's managed Postgres shouldn't be assumed to be the newest release.
- **A `platforms` lookup table with a foreign key** — the more classically "normalized" option, and it would
  remove the repeated literal list. Rejected anyway because it's exactly the "DB-driven lookup table" the
  assumptions doc already ruled out: the point there was that adding platform #10 is a deliberate code change
  (new adapter, new union member), not a config-only `INSERT`.

Accepted cost: the 9-value list is duplicated across three `CHECK` constraints in the migration. Widening to
platform #10 touches all three in the same migration — an explicit, visible diff, which is the property being
optimized for over DRY-ness.

## Reply lifecycle: reconciling "pending/failed/posted" with "synchronous reply"

The task's acceptance criteria ask for a state machine — a reply we created that is pending, failed, or posted.
`docs/assumptions.md` separately states the reply is posted synchronously within the request, and "if the
upstream call fails, we surface `UpstreamPlatformError` and do not persist a local row." Read literally these
look like they conflict: how can there be a `pending` state if we never write a row until we already know the
outcome?

**Resolution:** the request is synchronous end-to-end from the caller's point of view — a client never observes
a `pending` reply, gets no polling endpoint, and a failed upstream call still surfaces as an in-request error
with no row visible through the API. But *internally*, the write path is:

1. Insert a `comments` row with `origin = 'reply'`, `reply_status = 'pending'`, `platform_comment_id = null`,
   `platform_created_at = null` — before calling the adapter.
2. Call `PlatformAdapter.replyToComment`.
3. On success: `update ... set reply_status = 'posted', platform_comment_id = <native id>, platform_created_at =
   <platform's timestamp>`.
4. On failure: `update ... set reply_status = 'failed'`, then surface `UpstreamPlatformError` to the caller.

The `pending` row is what makes a crash between "the platform accepted the reply" and "we recorded that fact"
recoverable and detectable — without it, a crash at that exact point would leave us with no record that the
reply might already exist upstream, and a client retry (or our own sync) could double-post. A `failed` row is
kept (not deleted) for debugging/audit, but is inert for every reader: `GET` comments and the reply-idempotency
lookup both only consider `pending`/`posted` rows (see the partial index below), so a failed attempt is
functionally invisible to the rest of the system, matching the "do not persist a local row" framing in
`docs/assumptions.md` at the level of *observable effect* rather than literal DB writes. This is enforced with a
`CHECK ((origin = 'reply') = (reply_status is not null))` constraint (a platform-sourced comment can never carry
a reply status, and a reply must always carry one), tested directly in `test/schema.test.ts`.

The reply-idempotency natural key from `docs/assumptions.md` — `(accountId, parentCommentId, text)` scoped to a
short window — is **not** a database `unique` constraint: a hard constraint would forever forbid two genuinely
identical replies (same account, same parent, same text) even posted months apart, which is a real and legitimate
case, not just a retry. The window-scoping means this has to be a time-bounded check, which a static constraint
can't express. Instead, `idx_comments_reply_dedupe (account_id, parent_comment_id, created_at desc) where origin
= 'reply'` is a plain (non-unique) partial index that makes the service's "does a matching reply already exist
within the window" lookup an index scan instead of a sequential scan on the `(accountId, parentCommentId)` pair;
the residual `text = $3` equality (unindexed) and the actual dedupe decision are both made in the service layer
(TASK-5), not the database. `text` was originally part of the index key too, but a Postgres btree index entry is
capped at ~2704 bytes — any reply text longer than that made the insert fail outright (`index row size ...
exceeds btree version 4 maximum 2704`); dropped from the key in `migrations/0003_reply_dedupe_index_drop_text.sql`
(TASK-21). The remaining three key columns already narrow the candidate set to a handful of rows for one specific
reply target within the window, so filtering the rest by `text` unindexed on that tiny row set stays cheap.

## Threading

A single self-referencing `comments.parent_comment_id` (nullable, `on delete set null`), per
`docs/assumptions.md` "Scope of comment: threading depth" — no fixed `depth` or materialized path column. The
task acceptance criteria's "a `comment_replies` path" is realized as this self-join, not a second table: a reply
*is* a comment (same author/text/timestamp/platform shape), so a separate `comment_replies` table would either
duplicate every column `comments` already has or become a thin wrapper that just points back at `comments` —
neither adds anything the self-reference doesn't already give us, and it would double the write path for every
reply. `on delete set null` (rather than `cascade`) is deliberate: if a parent comment is ever hard-deleted, its
replies survive as now-top-level comments rather than being wiped out with it — losing one level of thread shape
is preferable to silently deleting content a user actually wrote.

## Soft-delete stance

All three tables (`social_accounts`, `posts`, `comments`) carry a nullable `deleted_at`; nothing is ever hard-deleted
by the application. Reasons:

- **Referential integrity for threads:** if a comment is hard-deleted (e.g. removed on the platform, discovered on
  a later sync) but other rows reference it via `parent_comment_id`, hard-deleting would force an immediate choice
  between cascading (silently deleting replies the deleted comment's author never touched) or nulling on every
  sync-driven delete (fine, but soft-delete gets the same effect while keeping the row for audit/debugging).
- **Sync is the natural place to detect a deletion:** on a re-sync, a native id that no longer appears upstream
  gets `deleted_at = now()` rather than a `DELETE`, matching the cache-in-DB model (`docs/assumptions.md`)
  where our DB is a point-in-time mirror, not a live view — we can still tell a later reader "this existed as of
  a sync, then disappeared" instead of erasing that history.
- **Reads filter it out by default:** `GET` comments (TASK-5/6) adds `where deleted_at is null`; nothing in this
  schema auto-hides soft-deleted rows, since that's a query-layer, not a storage-layer, concern.

This is a stance for platform-driven removal, not a delete API — this project explicitly does not expose an
endpoint to delete or edit a comment/reply (`docs/assumptions.md` "Out of scope").

## Indexes for the two hot reads

- **Comments for a post, ordered:** `idx_comments_post_order (post_id, platform_created_at, id)` — supports
  `where post_id = $1 order by platform_created_at, id` (the trailing `id` breaks ties between same-instant
  comments deterministically, since offset/limit pagination, per `docs/assumptions.md`, needs a stable total
  order to avoid skipped/duplicated rows across pages).
- **Replies for a comment, ordered:** `idx_comments_parent_order (parent_comment_id, platform_created_at, id)`
  — same shape, scoped to `parent_comment_id` instead of `post_id`.

Ordering is by `platform_created_at` (when the comment happened on the platform), not `created_at` (when we
ingested it) — a human expects comments in the order they were actually posted, not the order our sync happened
to pick them up in.

## Timestamps

- `created_at` — when our system wrote the row (ingestion time for synced comments, request time for replies).
- `updated_at` — bumped by a shared `set_updated_at()` trigger on every table; covers reply-status transitions
  and any future in-place update.
- `platform_created_at` (comments only) — when the comment was actually made on the platform; null only for a
  `pending` reply that the platform hasn't confirmed yet.

## Schema-contract tests

`test/schema.test.ts` runs the actual migration against [PGlite](https://pglite.dev/), an embedded
(WASM, in-process) Postgres — not a hand-parsed approximation of the DDL, and not a live external database
server, keeping with the testing skill's "no external services, no live DB required" rule for the unit tier.
Covered: the `(platform, platform_comment_id)` unique constraint rejects a same-platform duplicate but allows the
same native id across two platforms and allows multiple `null`s (pending replies); comments-by-post and
replies-by-parent both return in `platform_created_at` order; the `origin`/`reply_status` check constraint; the
composite-FK integrity between `comments` and its parent `post`. A real standalone Postgres integration suite
(migrating a throwaway database, e.g. in CI) is the natural next step but was out of scope to stand up for this
take-home, per `docs/reuse-from-claude-kit.md`'s decision to skip the full CI/orchestration machinery.
