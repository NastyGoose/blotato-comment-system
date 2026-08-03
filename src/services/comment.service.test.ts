import { beforeEach, describe, expect, it } from 'vitest';
import { FakeCommentRepository } from '../db/fake-comment.repository.js';
import {
  NotFoundError,
  UnsupportedOperationError,
  UpstreamPlatformError,
  ValidationError,
} from '../domain/errors.js';
import type { AdapterComment } from '../platforms/adapter.js';
import { FakePlatformAdapter } from '../platforms/adapters/fake.adapter.js';
import { createCommentService } from './comment.service.js';

const TENANT = 'tenant-1';
const OTHER_TENANT = 'tenant-2';

function adapterComment(
  overrides: Partial<AdapterComment> = {},
): AdapterComment {
  return {
    accountId: 'account-1',
    platform: 'x',
    parentCommentId: null,
    authorName: 'Alice',
    text: 'hi',
    createdAt: '2026-01-01T00:00:00.000Z',
    externalId: 'ext-1',
    metadata: {},
    ...overrides,
  };
}

describe('createCommentService — getCommentsForPost', () => {
  let repository: FakeCommentRepository;

  beforeEach(() => {
    repository = new FakeCommentRepository();
    repository.seedAccount({
      id: 'account-1',
      tenantId: TENANT,
      platform: 'x',
    });
    repository.seedPost({
      id: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      platformPostId: 'ext-post-1',
    });
  });

  it('should return comments ordered by platform-chronological time', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [
          adapterComment({
            externalId: 'c-late',
            text: 'second',
            createdAt: '2026-01-02T00:00:00.000Z',
          }),
          adapterComment({
            externalId: 'c-early',
            text: 'first',
            createdAt: '2026-01-01T00:00:00.000Z',
          }),
        ],
      },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    const comments = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });

    expect(comments.map((c) => c.text)).toEqual(['first', 'second']);
    expect(comments[0]).toMatchObject({
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      parentCommentId: null,
      externalId: 'c-early',
    });
  });

  it('should resolve a reply’s nativeParentId to the surrogate parentCommentId', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [
          adapterComment({ externalId: 'c-parent', text: 'root' }),
          adapterComment({
            externalId: 'c-child',
            text: 'reply',
            createdAt: '2026-01-01T00:05:00.000Z',
            metadata: { nativeParentId: 'c-parent' },
          }),
        ],
      },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    const comments = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });

    const parent = comments.find((c) => c.externalId === 'c-parent');
    const child = comments.find((c) => c.externalId === 'c-child');
    expect(parent).toBeDefined();
    expect(child?.parentCommentId).toBe(parent?.id);
  });

  it('should paginate with limit/offset over the ordered result', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [0, 1, 2, 3, 4].map((n) =>
          adapterComment({
            externalId: `c-${n}`,
            text: `comment-${n}`,
            createdAt: `2026-01-0${n + 1}T00:00:00.000Z`,
          }),
        ),
      },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    const page = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
      limit: 2,
      offset: 2,
    });

    expect(page.map((c) => c.text)).toEqual(['comment-2', 'comment-3']);
  });

  it('should throw NotFoundError for an unknown post', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.getCommentsForPost('no-such-post', { tenantId: TENANT }),
    ).rejects.toThrow(NotFoundError);
  });

  it('should throw NotFoundError when the post belongs to a different tenant', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.getCommentsForPost('post-1', { tenantId: OTHER_TENANT }),
    ).rejects.toThrow(NotFoundError);
  });

  it('should serve the DB cache without erroring when the platform cannot sync on-demand', async () => {
    repository.seedComment({
      id: 'cached-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: 'ext-cached',
      text: 'already cached',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
    });
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      capabilities: { getComments: false },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    const comments = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });

    expect(comments.map((c) => c.text)).toEqual(['already cached']);
  });

  it('should propagate an upstream adapter error from the sync step', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      getCommentsError: new UpstreamPlatformError('platform is down'),
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.getCommentsForPost('post-1', { tenantId: TENANT }),
    ).rejects.toThrow(UpstreamPlatformError);
  });

  it('should reject an out-of-range limit', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.getCommentsForPost('post-1', { tenantId: TENANT, limit: 0 }),
    ).rejects.toThrow(ValidationError);
  });
});

describe('createCommentService — replyToComment', () => {
  let repository: FakeCommentRepository;

  beforeEach(() => {
    repository = new FakeCommentRepository();
    repository.seedAccount({
      id: 'account-1',
      tenantId: TENANT,
      platform: 'x',
    });
    repository.seedPost({
      id: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      platformPostId: 'ext-post-1',
    });
    repository.seedComment({
      id: 'comment-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: 'ext-comment-1',
      text: 'original comment',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
    });
  });

  it('should post a reply and return it with the parent pointer set', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    const reply = await service.replyToComment('comment-1', 'thanks!', {
      tenantId: TENANT,
    });

    expect(reply.parentCommentId).toBe('comment-1');
    expect(reply.text).toBe('thanks!');
    expect(reply.platform).toBe('x');
    expect(adapter.getPostedReplies()).toHaveLength(1);
  });

  it('should throw NotFoundError for an unknown comment', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.replyToComment('no-such-comment', 'hi', { tenantId: TENANT }),
    ).rejects.toThrow(NotFoundError);
  });

  it('should throw NotFoundError when the comment belongs to a different tenant', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.replyToComment('comment-1', 'hi', { tenantId: OTHER_TENANT }),
    ).rejects.toThrow(NotFoundError);
  });

  it('should reject empty reply text', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.replyToComment('comment-1', '   ', { tenantId: TENANT }),
    ).rejects.toThrow(ValidationError);
  });

  it('should reject replying to a comment with no confirmed platform id yet', async () => {
    repository.seedComment({
      id: 'pending-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: null,
      origin: 'reply',
      replyStatus: 'pending',
      text: 'not confirmed',
    });
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.replyToComment('pending-1', 'hi', { tenantId: TENANT }),
    ).rejects.toThrow(ValidationError);
  });

  it('should propagate UnsupportedOperationError without touching the adapter when replyToComment is unsupported', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      capabilities: { replyToComment: false },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.replyToComment('comment-1', 'hi', { tenantId: TENANT }),
    ).rejects.toThrow(UnsupportedOperationError);
    expect(adapter.getPostedReplies()).toHaveLength(0);
  });

  it('should propagate an upstream adapter error and not double-count it as an existing reply', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      replyToCommentError: new UpstreamPlatformError('platform rejected it'),
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.replyToComment('comment-1', 'retry me', { tenantId: TENANT }),
    ).rejects.toThrow(UpstreamPlatformError);

    // A failed attempt must not block a genuine retry from trying again.
    await expect(
      service.replyToComment('comment-1', 'retry me', { tenantId: TENANT }),
    ).rejects.toThrow(UpstreamPlatformError);
  });

  it('should not double-post when the same reply is retried within the dedupe window', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    const first = await service.replyToComment('comment-1', 'same text', {
      tenantId: TENANT,
    });
    const second = await service.replyToComment('comment-1', 'same text', {
      tenantId: TENANT,
    });

    expect(second.id).toBe(first.id);
    expect(second.externalId).toBe(first.externalId);
    expect(adapter.getPostedReplies()).toHaveLength(1);
  });

  it('should post again once the dedupe window has passed', async () => {
    let currentMs = Date.parse('2026-01-01T00:00:00.000Z');
    const clock = () => new Date(currentMs);
    repository = new FakeCommentRepository(clock);
    repository.seedAccount({
      id: 'account-1',
      tenantId: TENANT,
      platform: 'x',
    });
    repository.seedPost({
      id: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      platformPostId: 'ext-post-1',
    });
    repository.seedComment({
      id: 'comment-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: 'ext-comment-1',
      text: 'original comment',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
    });
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
      now: clock,
      replyDedupeWindowMs: 1000,
    });

    await service.replyToComment('comment-1', 'same text', {
      tenantId: TENANT,
    });
    currentMs += 5000;
    await service.replyToComment('comment-1', 'same text', {
      tenantId: TENANT,
    });

    expect(adapter.getPostedReplies()).toHaveLength(2);
  });
});
