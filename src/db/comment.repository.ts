import type { Platform } from '../domain/types.js';

/**
 * A `comments` row as persistence sees it — not the domain `Comment` type.
 * Carries the reply-lifecycle fields (`origin`, `replyStatus`) the service
 * needs to enforce ADR 0003, and keeps `externalId`/`platformCreatedAt`
 * nullable to mirror a still-`pending` reply row honestly (see
 * `docs/decisions/0003-reply-lifecycle-pending-failed-posted.md`).
 */
export interface CommentRecord {
  id: string;
  postId: string;
  accountId: string;
  platform: Platform;
  parentCommentId: string | null;
  authorName: string;
  text: string;
  /** Platform-native id (`platform_comment_id`); null only while `pending`. */
  externalId: string | null;
  /** When the comment happened on the platform; null only while `pending`. */
  platformCreatedAt: string | null;
  /** When our system wrote the row (ingestion/request time). */
  createdAt: string;
  metadata: Record<string, unknown>;
  origin: 'platform' | 'reply';
  replyStatus: 'pending' | 'posted' | 'failed' | null;
  /** ADR 0005 soft-delete stance; every read method already filters this out. */
  deletedAt: string | null;
}

/** A `posts` row joined just enough to resolve post → account → platform. */
export interface PostRecord {
  id: string;
  accountId: string;
  platform: Platform;
  platformPostId: string;
}

export interface UpsertPlatformCommentInput {
  postId: string;
  accountId: string;
  platform: Platform;
  externalId: string;
  authorName: string;
  text: string;
  platformCreatedAt: string;
  metadata: Record<string, unknown>;
}

export interface InsertPendingReplyInput {
  postId: string;
  accountId: string;
  platform: Platform;
  parentCommentId: string;
  text: string;
}

export interface MarkReplyPostedInput {
  externalId: string;
  authorName: string;
  platformCreatedAt: string;
  metadata: Record<string, unknown>;
}

export interface FindRecentReplyInput {
  accountId: string;
  parentCommentId: string;
  text: string;
  /** Inclusive lower bound — only rows created at or after this instant count. */
  since: string;
}

export interface ListCommentsForPostOptions {
  limit: number;
  offset: number;
}

/**
 * Persistence port for the comment domain — the seam between
 * `services/comment.service.ts` and Postgres. `findPostForTenant` /
 * `findCommentForTenant` do the tenant-scoping join themselves (rather than
 * returning a row for the service to check afterwards) so a cross-tenant
 * lookup and a genuinely unknown id are indistinguishable to every caller,
 * matching the 404-not-403 stance in `docs/assumptions.md` "Auth / tenancy".
 *
 * Every read here also implements the `deleted_at is null` filter (ADR 0005)
 * and, for reads that touch reply rows, excludes `reply_status = 'failed'`
 * (ADR 0003 — a failed attempt is kept for audit but inert to every reader).
 */
export interface CommentRepository {
  findPostForTenant(
    postId: string,
    tenantId: string,
  ): Promise<PostRecord | null>;

  findCommentForTenant(
    commentId: string,
    tenantId: string,
  ): Promise<CommentRecord | null>;

  /** Looks up a comment by its platform-native id — resolves a sync's `nativeParentId`. */
  findByExternalId(
    platform: Platform,
    externalId: string,
  ): Promise<CommentRecord | null>;

  listCommentsForPost(
    postId: string,
    opts: ListCommentsForPostOptions,
  ): Promise<CommentRecord[]>;

  /** Insert-or-update on `(platform, externalId)`; never touches `parentCommentId`. */
  upsertPlatformComment(
    input: UpsertPlatformCommentInput,
  ): Promise<CommentRecord>;

  setParentCommentId(id: string, parentCommentId: string): Promise<void>;

  /** The idempotency lookup for `(accountId, parentCommentId, text)` within a window. */
  findRecentReply(input: FindRecentReplyInput): Promise<CommentRecord | null>;

  insertPendingReply(input: InsertPendingReplyInput): Promise<CommentRecord>;

  markReplyPosted(
    id: string,
    input: MarkReplyPostedInput,
  ): Promise<CommentRecord>;

  markReplyFailed(id: string): Promise<void>;
}
