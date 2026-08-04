import type { CommentRecord, Platform, PostRecord } from '../domain/types.js';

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
