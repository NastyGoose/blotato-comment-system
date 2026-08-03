import { UnsupportedOperationError } from '../../domain/errors.js';
import type { Platform } from '../../domain/types.js';
import type {
  AdapterComment,
  AdapterOperation,
  PlatformAdapter,
} from '../adapter.js';

export interface FakePlatformAdapterOptions {
  platform: Platform;
  /** Defaults both operations to supported; override to simulate a gap. */
  capabilities?: Partial<Record<AdapterOperation, boolean>>;
  /** Canned comments to return from `getComments`, keyed by `postExternalId`. */
  commentsByPost?: Record<string, AdapterComment[]>;
  /** When set, `getComments` throws this instead of returning. */
  getCommentsError?: Error;
  /** When set, `replyToComment` throws this instead of returning. */
  replyToCommentError?: Error;
}

/**
 * Deterministic, in-memory `PlatformAdapter` for tests — the seam TASK-5/6's
 * service and route tests use instead of a real (or even stubbed) platform.
 * `platform` is any member of the closed `Platform` union, not just `x`/
 * `youtube`, so a test can exercise the service against, e.g., a fake
 * `instagram` adapter before a real Instagram adapter exists.
 */
export class FakePlatformAdapter implements PlatformAdapter {
  readonly platform: Platform;
  readonly capabilities: Readonly<Record<AdapterOperation, boolean>>;

  private readonly commentsByPost: Record<string, AdapterComment[]>;
  private readonly getCommentsError: Error | undefined;
  private readonly replyToCommentError: Error | undefined;
  private readonly replies: AdapterComment[] = [];
  private replySeq = 0;

  constructor(options: FakePlatformAdapterOptions) {
    this.platform = options.platform;
    this.capabilities = {
      getComments: options.capabilities?.getComments ?? true,
      replyToComment: options.capabilities?.replyToComment ?? true,
    };
    this.commentsByPost = options.commentsByPost ?? {};
    this.getCommentsError = options.getCommentsError;
    this.replyToCommentError = options.replyToCommentError;
  }

  async getComments(
    postExternalId: string,
    _accountId: string,
  ): Promise<AdapterComment[]> {
    if (!this.capabilities.getComments) {
      throw new UnsupportedOperationError(
        `fake ${this.platform} adapter: getComments is not supported`,
      );
    }
    if (this.getCommentsError) {
      throw this.getCommentsError;
    }
    return this.commentsByPost[postExternalId] ?? [];
  }

  async replyToComment(
    accountId: string,
    parentExternalId: string,
    text: string,
  ): Promise<AdapterComment> {
    if (!this.capabilities.replyToComment) {
      throw new UnsupportedOperationError(
        `fake ${this.platform} adapter: replyToComment is not supported`,
      );
    }
    if (this.replyToCommentError) {
      throw this.replyToCommentError;
    }
    this.replySeq += 1;
    const reply: AdapterComment = {
      accountId,
      platform: this.platform,
      parentCommentId: null,
      authorName: 'fake-connected-account',
      text,
      createdAt: new Date().toISOString(),
      externalId: `fake-reply-${this.replySeq}`,
      metadata: { nativeParentId: parentExternalId },
    };
    this.replies.push(reply);
    return reply;
  }

  /** Test helper: replies posted through this instance, in call order. */
  getPostedReplies(): readonly AdapterComment[] {
    return this.replies;
  }
}
