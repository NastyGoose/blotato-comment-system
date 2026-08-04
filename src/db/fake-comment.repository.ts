import { CommentOrigin, ReplyStatus } from '../domain/types.js';
import type { CommentRecord, Platform, PostRecord } from '../domain/types.js';
import type {
  CommentRepository,
  FindRecentReplyInput,
  InsertPendingReplyInput,
  ListCommentsForPostOptions,
  MarkReplyPostedInput,
  UpsertPlatformCommentInput,
} from './comment.repository.js';

export interface FakeAccountSeed {
  id: string;
  tenantId: string;
  platform: Platform;
  deletedAt?: string | null;
}

export interface FakePostSeed {
  id: string;
  accountId: string;
  platform: Platform;
  platformPostId: string;
  deletedAt?: string | null;
  lastSyncedAt?: string | null;
}

/** Everything a seeded comment needs; anything omitted gets a sensible default. */
export type FakeCommentSeed = Partial<
  Omit<CommentRecord, 'id' | 'origin' | 'replyStatus'>
> & {
  id: string;
  origin?: CommentOrigin;
  replyStatus?: ReplyStatus | null;
};

export interface FakeCommentRepositoryOptions {
  /** When set, the next `markReplyPosted` call throws this instead of writing, then clears itself — mirrors a
   *  single transient write failure (e.g. a constraint collision), not a permanently broken repository. */
  markReplyPostedError?: Error;
}

/** In-memory `CommentRepository` — models all three tables (`social_accounts`, `posts`, `comments`) since the real tenant-scoping reads join across them. */
export class FakeCommentRepository implements CommentRepository {
  private readonly accounts = new Map<string, FakeAccountSeed>();
  private readonly posts = new Map<string, FakePostSeed>();
  private readonly comments = new Map<string, CommentRecord>();
  private seq = 0;
  private markReplyPostedError: Error | undefined;

  /** Injectable so tests can align this store's timestamps with the service's own clock. */
  constructor(
    private readonly now: () => Date = () => new Date(),
    options: FakeCommentRepositoryOptions = {},
  ) {
    this.markReplyPostedError = options.markReplyPostedError;
  }

  /** Arms a one-shot failure for the next `markReplyPosted` call; useful when the constructor-time option isn't handy. */
  failNextMarkReplyPosted(error: Error): void {
    this.markReplyPostedError = error;
  }

  seedAccount(account: FakeAccountSeed): void {
    this.accounts.set(account.id, account);
  }

  seedPost(post: FakePostSeed): void {
    this.posts.set(post.id, post);
  }

  seedComment(seed: FakeCommentSeed): CommentRecord {
    const record: CommentRecord = {
      id: seed.id,
      postId: seed.postId ?? '',
      accountId: seed.accountId ?? '',
      platform: seed.platform ?? 'x',
      parentCommentId: seed.parentCommentId ?? null,
      authorName: seed.authorName ?? 'author',
      text: seed.text ?? 'text',
      externalId: seed.externalId ?? null,
      platformCreatedAt: seed.platformCreatedAt ?? null,
      createdAt: seed.createdAt ?? this.now().toISOString(),
      metadata: seed.metadata ?? {},
      origin: seed.origin ?? CommentOrigin.Platform,
      replyStatus: seed.replyStatus ?? null,
      deletedAt: seed.deletedAt ?? null,
    };
    this.comments.set(record.id, record);
    return record;
  }

  private nextId(prefix: string): string {
    this.seq += 1;
    return `${prefix}-${this.seq}`;
  }

  private isVisibleReply(record: CommentRecord): boolean {
    return (
      record.replyStatus === null || record.replyStatus !== ReplyStatus.Failed
    );
  }

  /** Stricter than `isVisibleReply`: also excludes still-pending replies, whose fields are placeholders (ADR 0003). */
  private isListedReply(record: CommentRecord): boolean {
    return (
      record.replyStatus === null || record.replyStatus === ReplyStatus.Posted
    );
  }

  async findPostForTenant(
    postId: string,
    tenantId: string,
  ): Promise<PostRecord | null> {
    const post = this.posts.get(postId);
    if (!post || post.deletedAt) return null;
    const account = this.accounts.get(post.accountId);
    if (!account || account.deletedAt || account.tenantId !== tenantId) {
      return null;
    }
    return {
      id: post.id,
      accountId: post.accountId,
      platform: post.platform,
      platformPostId: post.platformPostId,
      lastSyncedAt: post.lastSyncedAt ?? null,
    };
  }

  async markPostSynced(postId: string, syncedAt: string): Promise<void> {
    const post = this.posts.get(postId);
    if (!post) return;
    this.posts.set(postId, { ...post, lastSyncedAt: syncedAt });
  }

  async findCommentForTenant(
    commentId: string,
    tenantId: string,
  ): Promise<CommentRecord | null> {
    const comment = this.comments.get(commentId);
    if (!comment || comment.deletedAt) return null;
    if (!this.isVisibleReply(comment)) return null;
    const account = this.accounts.get(comment.accountId);
    if (!account || account.deletedAt || account.tenantId !== tenantId) {
      return null;
    }
    return comment;
  }

  async findByExternalId(
    platform: Platform,
    externalId: string,
  ): Promise<CommentRecord | null> {
    for (const record of this.comments.values()) {
      if (
        record.platform === platform &&
        record.externalId === externalId &&
        !record.deletedAt
      ) {
        return record;
      }
    }
    return null;
  }

  async listCommentsForPost(
    postId: string,
    opts: ListCommentsForPostOptions,
  ): Promise<CommentRecord[]> {
    const rows = [...this.comments.values()]
      .filter(
        (record) =>
          record.postId === postId &&
          !record.deletedAt &&
          this.isListedReply(record),
      )
      .sort((a, b) => {
        const aTime = a.platformCreatedAt;
        const bTime = b.platformCreatedAt;
        if (aTime !== bTime) {
          if (aTime === null) return 1;
          if (bTime === null) return -1;
          if (aTime < bTime) return -1;
          if (aTime > bTime) return 1;
        }
        return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
      });
    return rows.slice(opts.offset, opts.offset + opts.limit);
  }

  async upsertPlatformComment(
    input: UpsertPlatformCommentInput,
  ): Promise<CommentRecord> {
    for (const existing of this.comments.values()) {
      if (
        existing.platform === input.platform &&
        existing.externalId === input.externalId
      ) {
        const updated: CommentRecord = {
          ...existing,
          authorName: input.authorName,
          text: input.text,
          platformCreatedAt: input.platformCreatedAt,
          metadata: input.metadata,
          deletedAt: null,
        };
        this.comments.set(updated.id, updated);
        return updated;
      }
    }
    const record: CommentRecord = {
      id: this.nextId('comment'),
      postId: input.postId,
      accountId: input.accountId,
      platform: input.platform,
      parentCommentId: null,
      authorName: input.authorName,
      text: input.text,
      externalId: input.externalId,
      platformCreatedAt: input.platformCreatedAt,
      createdAt: this.now().toISOString(),
      metadata: input.metadata,
      origin: CommentOrigin.Platform,
      replyStatus: null,
      deletedAt: null,
    };
    this.comments.set(record.id, record);
    return record;
  }

  async setParentCommentId(id: string, parentCommentId: string): Promise<void> {
    const record = this.comments.get(id);
    if (!record) return;
    this.comments.set(id, { ...record, parentCommentId });
  }

  async softDeleteMissingComments(
    postId: string,
    seenExternalIds: string[],
  ): Promise<void> {
    const seen = new Set(seenExternalIds);
    const deletedAt = this.now().toISOString();
    for (const record of this.comments.values()) {
      if (
        record.postId === postId &&
        record.origin === CommentOrigin.Platform &&
        !record.deletedAt &&
        (record.externalId === null || !seen.has(record.externalId))
      ) {
        this.comments.set(record.id, { ...record, deletedAt });
      }
    }
  }

  async findRecentReply(
    input: FindRecentReplyInput,
  ): Promise<CommentRecord | null> {
    const candidates = [...this.comments.values()]
      .filter(
        (record) =>
          record.origin === CommentOrigin.Reply &&
          !record.deletedAt &&
          record.accountId === input.accountId &&
          record.parentCommentId === input.parentCommentId &&
          record.text === input.text &&
          (record.replyStatus === ReplyStatus.Pending ||
            record.replyStatus === ReplyStatus.Posted) &&
          record.createdAt >= input.since,
      )
      .sort((a, b) => (a.createdAt < b.createdAt ? 1 : -1));
    return candidates[0] ?? null;
  }

  async insertPendingReply(
    input: InsertPendingReplyInput,
  ): Promise<CommentRecord> {
    const record: CommentRecord = {
      id: this.nextId('reply'),
      postId: input.postId,
      accountId: input.accountId,
      platform: input.platform,
      parentCommentId: input.parentCommentId,
      authorName: '',
      text: input.text,
      externalId: null,
      platformCreatedAt: null,
      createdAt: this.now().toISOString(),
      metadata: {},
      origin: CommentOrigin.Reply,
      replyStatus: ReplyStatus.Pending,
      deletedAt: null,
    };
    this.comments.set(record.id, record);
    return record;
  }

  async markReplyPosted(
    id: string,
    input: MarkReplyPostedInput,
  ): Promise<CommentRecord> {
    if (this.markReplyPostedError) {
      const error = this.markReplyPostedError;
      this.markReplyPostedError = undefined;
      throw error;
    }
    const record = this.comments.get(id);
    if (!record) {
      throw new Error(`fake repository: no pending reply with id "${id}"`);
    }
    const updated: CommentRecord = {
      ...record,
      externalId: input.externalId,
      authorName: input.authorName,
      platformCreatedAt: input.platformCreatedAt,
      metadata: input.metadata,
      replyStatus: ReplyStatus.Posted,
    };
    this.comments.set(id, updated);
    return updated;
  }

  async markReplyFailed(id: string): Promise<void> {
    const record = this.comments.get(id);
    if (!record) return;
    this.comments.set(id, { ...record, replyStatus: ReplyStatus.Failed });
  }
}
