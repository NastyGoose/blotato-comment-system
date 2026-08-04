-- Portable Postgres (Supabase-compatible): no vendor-only extensions/types.
-- gen_random_uuid() is core as of Postgres 13 (moved out of pgcrypto) — assumed baseline.

create function set_updated_at() returns trigger as $$
begin
  new.updated_at = now();
  return new;
end;
$$ language plpgsql;

-- Closed platform set enforced via CHECK, not ENUM/lookup table (assumptions "Multi-platform
-- normalization"); the 9-value list is repeated on every table with a platform column since
-- Postgres CHECK constraints share no constant.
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

  unique (platform, external_account_id),
  -- Supports the composite FK from posts (pins posts.platform to its account).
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
  -- Native platform post id; no TS domain type maps posts yet (see docs/schema.md).
  platform_post_id text not null,
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  -- Composite FK keeps posts.platform from drifting from its account's platform.
  foreign key (account_id, platform) references social_accounts (id, platform),

  unique (platform, platform_post_id),
  -- Supports the composite FKs from comments (pins comments.account_id/platform to their post).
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
  -- Denormalized from posts.account_id: Comment.accountId is used directly, and
  -- replyToComment(accountId, ...) has no post in scope.
  account_id uuid not null,
  -- Denormalized from posts.platform: needed by the unique constraint below and Comment.platform.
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

  -- Native comment id (`externalId` in TS, see docs/schema.md); null while a reply is still pending.
  platform_comment_id text,

  -- origin distinguishes ingested vs. created-here; reply_status only applies to origin = 'reply'
  -- (docs/schema.md "Reply lifecycle").
  origin text not null default 'platform' check (origin in ('platform', 'reply')),
  reply_status text check (reply_status in ('pending', 'posted', 'failed')),
  check (
    (origin = 'reply' and reply_status is not null) or
    (origin = 'platform' and reply_status is null)
  ),

  -- Platform-side timestamp; null only while a reply is pending.
  platform_created_at timestamptz,
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  -- Pins comments.account_id/platform to their post, so the denormalization above can't drift.
  foreign key (post_id, account_id) references posts (id, account_id),
  foreign key (post_id, platform) references posts (id, platform),

  -- Sync idempotency: re-ingest upserts instead of duplicating. NULLs (pending replies) don't
  -- collide under standard SQL unique semantics.
  unique (platform, platform_comment_id)
);

-- Hot read: comments for a post, ordered by platform_created_at with id as tiebreak.
create index idx_comments_post_order on comments (post_id, platform_created_at, id);

-- Hot read #2: replies to a single comment, same ordering rule.
create index idx_comments_parent_order on comments (parent_comment_id, platform_created_at, id);

-- Supports the reply idempotency lookup (accountId, parentCommentId, text) within a time window;
-- not a unique constraint since identical replies posted far apart are both allowed.
create index idx_comments_reply_dedupe
  on comments (account_id, parent_comment_id, text, created_at desc)
  where origin = 'reply';

create trigger comments_set_updated_at
  before update on comments
  for each row execute function set_updated_at();
