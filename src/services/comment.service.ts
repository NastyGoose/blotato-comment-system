import type { CommentRepository } from '../db/comment.repository.js';
import {
  NotFoundError,
  UnsupportedOperationError,
  ValidationError,
} from '../domain/errors.js';
import type {
  AdapterComment,
  Comment,
  CommentRecord,
  Platform,
} from '../domain/types.js';
import type { PlatformAdapter } from '../platforms/adapter.js';
import { getPlatformAdapter } from '../platforms/registry.js';

/** Exported so the route layer can report the applied default in its pagination envelope without duplicating it. */
export const DEFAULT_LIMIT = 20;
export const MAX_LIMIT = 100;
export const DEFAULT_OFFSET = 0;

/** Reply dedupe window for an (accountId, parentCommentId, text) match — see ADR 0003. */
const REPLY_DEDUPE_WINDOW_MS = 5 * 60 * 1000;

/** Sync cache freshness window before `getCommentsForPost` re-fetches from the adapter — see ADR 0007. */
const SYNC_FRESHNESS_MS = 60 * 1000;

export interface GetCommentsForPostOptions {
  /** Caller's tenant, resolved from `blotato-api-key` upstream of this layer. */
  tenantId: string;
  limit?: number;
  offset?: number;
}

export interface ReplyToCommentOptions {
  tenantId: string;
}

/** Structural subset of pino's call signature — kept local so the service doesn't import Fastify/pino directly. */
export interface Logger {
  info(fields: Record<string, unknown>, msg: string): void;
  warn(fields: Record<string, unknown>, msg: string): void;
  error(fields: Record<string, unknown>, msg: string): void;
}

const noopLogger: Logger = {
  info: () => {},
  warn: () => {},
  error: () => {},
};

export interface CommentServiceDeps {
  repository: CommentRepository;
  /** Defaults to the real registry; tests override with `FakePlatformAdapter`. */
  resolvePlatformAdapter?: (platform: Platform) => PlatformAdapter;
  /** Injectable clock for deterministic idempotency-window tests. */
  now?: () => Date;
  replyDedupeWindowMs?: number;
  /** Injectable staleness window for deterministic sync-gate tests; defaults to `SYNC_FRESHNESS_MS`. */
  syncFreshnessMs?: number;
  /** Defaults to a no-op — tests and callers that don't care about logs never need to supply one. */
  logger?: Logger;
}

export interface CommentService {
  getCommentsForPost(
    postId: string,
    opts: GetCommentsForPostOptions,
  ): Promise<Comment[]>;
  replyToComment(
    commentId: string,
    text: string,
    opts: ReplyToCommentOptions,
  ): Promise<Comment>;
}

function toComment(record: CommentRecord): Comment {
  return {
    id: record.id,
    postId: record.postId,
    accountId: record.accountId,
    platform: record.platform,
    parentCommentId: record.parentCommentId,
    authorName: record.authorName,
    text: record.text,
    // platform_created_at is null only for a crash-orphaned pending reply (ADR 0003); created_at stands in.
    createdAt: record.platformCreatedAt ?? record.createdAt,
    externalId: record.externalId ?? '',
    metadata: record.metadata,
  };
}

function validatePagination(limit: number, offset: number): void {
  if (!Number.isInteger(limit) || limit < 1 || limit > MAX_LIMIT) {
    throw new ValidationError(
      `limit must be an integer between 1 and ${MAX_LIMIT}`,
    );
  }
  if (!Number.isInteger(offset) || offset < 0) {
    throw new ValidationError('offset must be a non-negative integer');
  }
}

/**
 * Resolves each comment's native parent id to our surrogate `parentCommentId` (ADR 0006).
 * Two passes: upsert all first, since a batch can contain a reply before its parent.
 */
async function syncComments(
  repository: CommentRepository,
  postId: string,
  accountId: string,
  platform: Platform,
  fetched: AdapterComment[],
): Promise<void> {
  const upserted: Array<{ id: string; nativeParentId: string | null }> = [];

  for (const comment of fetched) {
    const record = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform,
      externalId: comment.externalId,
      authorName: comment.authorName,
      text: comment.text,
      platformCreatedAt: comment.createdAt,
      metadata: comment.metadata,
    });
    const nativeParentId = comment.metadata.nativeParentId;
    upserted.push({
      id: record.id,
      nativeParentId:
        typeof nativeParentId === 'string' ? nativeParentId : null,
    });
  }

  for (const { id, nativeParentId } of upserted) {
    if (!nativeParentId) continue;
    const parent = await repository.findByExternalId(platform, nativeParentId);
    if (parent && parent.id !== id) {
      await repository.setParentCommentId(id, parent.id);
    }
  }

  await repository.softDeleteMissingComments(
    postId,
    fetched.map((comment) => comment.externalId),
  );
}

/** Builds the comment domain service; `getCommentsForPost` reads from the DB, syncing first if stale (ADR 0007). */
export function createCommentService(deps: CommentServiceDeps): CommentService {
  const { repository } = deps;
  const resolvePlatformAdapter =
    deps.resolvePlatformAdapter ?? getPlatformAdapter;
  const now = deps.now ?? (() => new Date());
  const dedupeWindowMs = deps.replyDedupeWindowMs ?? REPLY_DEDUPE_WINDOW_MS;
  const syncFreshnessMs = deps.syncFreshnessMs ?? SYNC_FRESHNESS_MS;
  const logger = deps.logger ?? noopLogger;

  function isSyncStale(lastSyncedAt: string | null): boolean {
    if (lastSyncedAt === null) return true;
    return (
      now().getTime() - new Date(lastSyncedAt).getTime() >= syncFreshnessMs
    );
  }

  async function getCommentsForPost(
    postId: string,
    opts: GetCommentsForPostOptions,
  ): Promise<Comment[]> {
    const limit = opts.limit ?? DEFAULT_LIMIT;
    const offset = opts.offset ?? DEFAULT_OFFSET;
    validatePagination(limit, offset);

    const post = await repository.findPostForTenant(postId, opts.tenantId);
    if (!post) {
      throw new NotFoundError(`no post with id "${postId}"`);
    }

    const adapter = resolvePlatformAdapter(post.platform);
    if (adapter.capabilities.getComments && isSyncStale(post.lastSyncedAt)) {
      try {
        const fetched = await adapter.getComments(
          post.platformPostId,
          post.accountId,
        );
        await syncComments(
          repository,
          post.id,
          post.accountId,
          post.platform,
          fetched,
        );
        await repository.markPostSynced(post.id, now().toISOString());
        logger.info(
          { postId: post.id, platform: post.platform, synced: fetched.length },
          'comment sync succeeded',
        );
      } catch (error) {
        logger.error(
          { postId: post.id, platform: post.platform, err: error },
          'comment sync failed',
        );
        throw error;
      }
    }

    const records = await repository.listCommentsForPost(post.id, {
      limit,
      offset,
    });
    return records.map(toComment);
  }

  async function replyToComment(
    commentId: string,
    text: string,
    opts: ReplyToCommentOptions,
  ): Promise<Comment> {
    if (text.trim().length === 0) {
      throw new ValidationError('reply text must not be empty');
    }

    const target = await repository.findCommentForTenant(
      commentId,
      opts.tenantId,
    );
    if (!target) {
      throw new NotFoundError(`no comment with id "${commentId}"`);
    }
    if (!target.externalId) {
      throw new ValidationError(
        `comment "${commentId}" has no confirmed platform id yet and cannot be replied to`,
      );
    }

    const adapter = resolvePlatformAdapter(target.platform);
    if (!adapter.capabilities.replyToComment) {
      throw new UnsupportedOperationError(
        `platform "${target.platform}" does not support replying to comments`,
      );
    }

    const since = new Date(now().getTime() - dedupeWindowMs).toISOString();
    const existing = await repository.findRecentReply({
      accountId: target.accountId,
      parentCommentId: target.id,
      text,
      since,
    });
    if (existing) {
      logger.info(
        {
          commentId: existing.id,
          parentCommentId: target.id,
          accountId: target.accountId,
          platform: target.platform,
        },
        'reply dedupe hit',
      );
      return toComment(existing);
    }

    const pending = await repository.insertPendingReply({
      postId: target.postId,
      accountId: target.accountId,
      platform: target.platform,
      parentCommentId: target.id,
      text,
    });

    let adapterComment: AdapterComment;
    try {
      adapterComment = await adapter.replyToComment(
        target.accountId,
        target.externalId,
        text,
      );
      logger.info(
        {
          commentId: pending.id,
          parentCommentId: target.id,
          platform: target.platform,
        },
        'reply posted',
      );
    } catch (error) {
      await repository.markReplyFailed(pending.id);
      logger.error(
        {
          commentId: pending.id,
          parentCommentId: target.id,
          platform: target.platform,
          err: error,
        },
        'reply failed',
      );
      throw error;
    }

    try {
      const posted = await repository.markReplyPosted(pending.id, {
        externalId: adapterComment.externalId,
        authorName: adapterComment.authorName,
        platformCreatedAt: adapterComment.createdAt,
        metadata: adapterComment.metadata,
      });
      return toComment(posted);
    } catch (error) {
      // Unlike the adapter-call failure above, the platform already accepted this reply — `failed` here
      // means "posted upstream but not reconciled locally," a worse, orphaned-write failure mode than a
      // clean adapter rejection (ADR 0003 addendum). Logged at `error` for that reason.
      await repository.markReplyFailed(pending.id);
      logger.error(
        {
          commentId: pending.id,
          parentCommentId: target.id,
          platform: target.platform,
          externalId: adapterComment.externalId,
          err: error,
        },
        'reply accepted upstream but local reconciliation failed',
      );
      throw error;
    }
  }

  return { getCommentsForPost, replyToComment };
}
