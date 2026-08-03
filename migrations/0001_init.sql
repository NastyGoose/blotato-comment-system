-- TASK-3: initial schema for the comment system.
-- Portable Postgres (Supabase-compatible): no vendor-only extensions/types.
-- gen_random_uuid() is core as of Postgres 13 (moved out of pgcrypto) — assumed baseline.

-- Shared trigger: keep `updated_at` current on every row update. One function,
-- reused by all three tables below instead of repeating the logic per table.
create function set_updated_at() returns trigger as $$
begin
  new.updated_at = now();
  return new;
end;
$$ language plpgsql;

-- `platform` is a closed set (see docs/assumptions.md "Multi-platform normalization"):
-- a TypeScript union in code, widened by a migration + code change, not a runtime
-- lookup table. Enforced here with a CHECK constraint (not a native Postgres ENUM,
-- which is awkward to widen transactionally, and not a `platforms` lookup table,
-- which the assumptions doc explicitly rejected). The 9-value list is repeated
-- verbatim on every table that carries a `platform` column — Postgres has no shared
-- constant for CHECK constraints without an enum type or lookup table, both rejected
-- above — so widening to platform #10 touches every constraint below in one migration.
create table social_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  platform text not null check (
    platform in (
      'instagram', 'tiktok', 'linkedin', 'facebook', 'x',
      'threads', 'bluesky', 'pinterest', 'youtube'
    )
  ),
  external_account_id text not null,
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  -- Dedupe: the same platform account can only be connected once.
  unique (platform, external_account_id),
  -- Supports the composite FKs from `posts` below (pins posts.platform to its account).
  unique (id, platform)
);

create index idx_social_accounts_tenant on social_accounts (tenant_id);

create trigger social_accounts_set_updated_at
  before update on social_accounts
  for each row execute function set_updated_at();

create table posts (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null,
  platform text not null check (
    platform in (
      'instagram', 'tiktok', 'linkedin', 'facebook', 'x',
      'threads', 'bluesky', 'pinterest', 'youtube'
    )
  ),
  -- Native platform id (the take-home task file's `platform_post_id`); the
  -- TypeScript-facing domain type does not yet model posts, so there is no
  -- `externalId` mapping to reconcile here (see docs/schema.md).
  platform_post_id text not null,
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  -- account_id + platform together must reference a real (account, platform) pair —
  -- this is what makes the denormalized `platform` column below impossible to drift
  -- from the account it belongs to, rather than relying on application discipline.
  foreign key (account_id, platform) references social_accounts (id, platform),

  unique (platform, platform_post_id),
  -- Supports the composite FKs from `comments` below (pins comments.account_id
  -- and comments.platform to their post).
  unique (id, account_id),
  unique (id, platform)
);

create index idx_posts_account on posts (account_id);

create trigger posts_set_updated_at
  before update on posts
  for each row execute function set_updated_at();

create table comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null,
  -- Denormalized from posts.account_id: the `Comment` domain type
  -- (src/domain/types.ts) carries `accountId` directly, and the reply path calls
  -- `PlatformAdapter.replyToComment(accountId, ...)` without a post in scope, so this
  -- column exists for exact round-trip + adapter-call convenience, not just as a cache.
  account_id uuid not null,
  -- Denormalized from posts.platform: required directly by the acceptance-criteria
  -- unique constraint below and by the `Comment.platform` domain field.
  platform text not null check (
    platform in (
      'instagram', 'tiktok', 'linkedin', 'facebook', 'x',
      'threads', 'bluesky', 'pinterest', 'youtube'
    )
  ),
  parent_comment_id uuid references comments (id) on delete set null,

  author_name text not null,
  text text not null,
  metadata jsonb not null default '{}'::jsonb,

  -- Native platform comment id ("externalId" in TypeScript — see docs/schema.md's
  -- externalId <-> platform_comment_id mapping note). Null while a reply we created
  -- is still `pending` (see reply-lifecycle columns below): we don't have the
  -- platform's id for it until the platform confirms the post.
  platform_comment_id text,

  -- `origin` distinguishes a comment we ingested from the platform vs. a reply we
  -- created through this API. `reply_status` only applies to origin = 'reply' rows;
  -- see docs/schema.md "Reply lifecycle" for the pending/posted/failed reconciliation
  -- with the assumptions doc's synchronous-reply model.
  origin text not null default 'platform' check (origin in ('platform', 'reply')),
  reply_status text check (reply_status in ('pending', 'posted', 'failed')),
  check (
    (origin = 'reply' and reply_status is not null) or
    (origin = 'platform' and reply_status is null)
  ),

  -- When the comment was actually made on the platform. Null for a `pending` reply
  -- (the platform hasn't confirmed it yet); always set once `posted` or ingested.
  platform_created_at timestamptz,
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  -- Pins comments.account_id / comments.platform to the post they belong to —
  -- the denormalization above can never drift from its parent post.
  foreign key (post_id, account_id) references posts (id, account_id),
  foreign key (post_id, platform) references posts (id, platform),

  -- Sync idempotency (acceptance criteria): re-ingesting the same native comment on a
  -- later sync upserts instead of duplicating. NULLs (pending/failed replies without a
  -- platform id yet) do not collide with each other under standard SQL unique semantics.
  unique (platform, platform_comment_id)
);

-- Hot read #1: comments for a post, in the order a human should see them
-- (platform_created_at — chronological on-platform time — with `id` as a stable
-- tiebreak for same-timestamp comments).
create index idx_comments_post_order on comments (post_id, platform_created_at, id);

-- Hot read #2: replies to a single comment, same ordering rule.
create index idx_comments_parent_order on comments (parent_comment_id, platform_created_at, id);

-- Supports the reply idempotency check (docs/assumptions.md: natural key
-- (accountId, parentCommentId, text) scoped to a short window). Not a unique
-- constraint: the window is time-bounded, so two genuinely identical replies posted
-- far apart must both be allowed. The service does the bounded "does a recent one
-- already exist" lookup; this index just makes that lookup an index scan.
create index idx_comments_reply_dedupe
  on comments (account_id, parent_comment_id, text, created_at desc)
  where origin = 'reply';

create trigger comments_set_updated_at
  before update on comments
  for each row execute function set_updated_at();
