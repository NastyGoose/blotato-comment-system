import type { Platform } from '../domain/types.js';

/**
 * Whether a comment row was ingested from the platform or created here as a reply (ADR 0003). A `const`
 * object + derived union, not a TS `enum` — the values stay plain strings, so they interpolate directly
 * into hand-written SQL (`postgres-comment.repository.ts`) and compare directly in the fake repository's
 * JS equality checks, with no enum-wrapper unwrapping either place.
 */
export const CommentOrigin = {
  Platform: 'platform',
  Reply: 'reply',
} as const;

export type CommentOrigin = (typeof CommentOrigin)[keyof typeof CommentOrigin];

/** A reply's posting lifecycle (ADR 0003); only set when `origin` is `CommentOrigin.Reply`. Same `const`-object rationale as `CommentOrigin`. */
export const ReplyStatus = {
  Pending: 'pending',
  Posted: 'posted',
  Failed: 'failed',
} as const;

export type ReplyStatus = (typeof ReplyStatus)[keyof typeof ReplyStatus];

/** A `comments` row as persistence sees it — carries the reply-lifecycle fields (`origin`, `replyStatus`) for ADR 0003. */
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
  origin: CommentOrigin;
  replyStatus: ReplyStatus | null;
  /** ADR 0005 soft-delete stance; every read method already filters this out. */
  deletedAt: string | null;
}

/** A `posts` row joined just enough to resolve post → account → platform. */
export interface PostRecord {
  id: string;
  accountId: string;
  platform: Platform;
  platformPostId: string;
  /** When the on-demand sync last completed for this post; null if it has never synced. */
  lastSyncedAt: string | null;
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
 * Persistence port for the comment domain. `findPostForTenant`/`findCommentForTenant` resolve the
 * tenant-scoping join themselves, so a cross-tenant lookup and an unknown id are indistinguishable
 * (404, not 403 — assumptions "Auth / tenancy"). Reads filter `deleted_at` (ADR 0005) and exclude failed
 * replies (ADR 0003); `listCommentsForPost` also excludes pending replies (ADR 0003/0018).
 */
export interface CommentRepository {
  findPostForTenant(
    postId: string,
    tenantId: string,
  ): Promise<PostRecord | null>;

  /** Staleness gate `getCommentsForPost` checks before re-syncing. */
  markPostSynced(postId: string, syncedAt: string): Promise<void>;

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

  /** Soft-deletes platform-origin rows for `postId` absent from `seenExternalIds` (ADR 0005); never touches reply rows. */
  softDeleteMissingComments(
    postId: string,
    seenExternalIds: string[],
  ): Promise<void>;

  /** The idempotency lookup for `(accountId, parentCommentId, text)` within a window. */
  findRecentReply(input: FindRecentReplyInput): Promise<CommentRecord | null>;

  insertPendingReply(input: InsertPendingReplyInput): Promise<CommentRecord>;

  markReplyPosted(
    id: string,
    input: MarkReplyPostedInput,
  ): Promise<CommentRecord>;

  markReplyFailed(id: string): Promise<void>;
}
