import type { Generated } from 'kysely';
import type { Platform } from '../domain/types.js';
import type { CommentOrigin, ReplyStatus } from './comment.repository.js';

/** `social_accounts` (migrations/0001_init.sql) — Kysely's `Generated<T>` marks DB-defaulted columns optional on insert. */
interface SocialAccountsTable {
  id: Generated<string>;
  tenant_id: string;
  platform: Platform;
  external_account_id: string;
  deleted_at: string | null;
  created_at: Generated<string>;
  updated_at: Generated<string>;
}

/** `posts` (migrations/0001_init.sql, 0002_posts_last_synced_at.sql). */
interface PostsTable {
  id: Generated<string>;
  account_id: string;
  platform: Platform;
  platform_post_id: string;
  deleted_at: string | null;
  created_at: Generated<string>;
  updated_at: Generated<string>;
  last_synced_at: string | null;
}

/**
 * `comments` (migrations/0001_init.sql). `origin`/`reply_status` mirror ADR 0003; `parent_comment_id`,
 * `platform_comment_id`, and `platform_created_at` are null only for a pending reply.
 */
interface CommentsTable {
  id: Generated<string>;
  post_id: string;
  account_id: string;
  platform: Platform;
  parent_comment_id: string | null;
  author_name: string;
  text: string;
  metadata: Generated<Record<string, unknown>>;
  platform_comment_id: string | null;
  origin: Generated<CommentOrigin>;
  reply_status: ReplyStatus | null;
  platform_created_at: string | null;
  deleted_at: string | null;
  created_at: Generated<string>;
  updated_at: Generated<string>;
}

/**
 * Kysely's table-shape description of the schema in `migrations/`. Column types are kept manifestly
 * consistent with `src/domain/types.ts`'s `Platform` and `comment.repository.ts`'s
 * `CommentOrigin`/`ReplyStatus` (TASK-22) rather than re-declaring parallel string-literal unions here.
 */
export interface Database {
  social_accounts: SocialAccountsTable;
  posts: PostsTable;
  comments: CommentsTable;
}
