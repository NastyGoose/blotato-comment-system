import { beforeEach, describe, expect, it, vi } from 'vitest';
import { FakeCommentRepository } from '../db/fake-comment.repository.js';
import {
  NotFoundError,
  UnsupportedOperationError,
  UpstreamPlatformError,
  ValidationError,
} from '../domain/errors.js';
import type { AdapterComment } from '../domain/types.js';
import { FakePlatformAdapter } from '../platforms/adapters/fake.adapter.js';
import { createXAdapter } from '../platforms/adapters/x.adapter.js';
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

  it('should exclude a still-pending reply from the listing', async () => {
    repository.seedComment({
      id: 'posted-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: 'ext-posted',
      text: 'already posted',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
    });
    repository.seedComment({
      id: 'pending-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      origin: 'reply',
      replyStatus: 'pending',
      authorName: '',
      externalId: null,
      text: 'still posting',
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

    expect(comments.map((c) => c.id)).toEqual(['posted-1']);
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

describe('createCommentService — sync staleness gate', () => {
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

  it('should sync on the first call against a cold cache regardless of the freshness window', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: { 'ext-post-1': [adapterComment()] },
    });
    const getCommentsSpy = vi.spyOn(adapter, 'getComments');
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
      syncFreshnessMs: 60_000,
    });

    await service.getCommentsForPost('post-1', { tenantId: TENANT });

    expect(getCommentsSpy).toHaveBeenCalledTimes(1);
  });

  it('should not re-invoke the adapter on a second call within the freshness window', async () => {
    let currentMs = Date.parse('2026-01-01T00:00:00.000Z');
    const clock = () => new Date(currentMs);
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: { 'ext-post-1': [adapterComment()] },
    });
    const getCommentsSpy = vi.spyOn(adapter, 'getComments');
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
      now: clock,
      syncFreshnessMs: 60_000,
    });

    await service.getCommentsForPost('post-1', { tenantId: TENANT });
    currentMs += 30_000;
    await service.getCommentsForPost('post-1', { tenantId: TENANT });

    expect(getCommentsSpy).toHaveBeenCalledTimes(1);
  });

  it('should re-invoke the adapter once the freshness window has elapsed', async () => {
    let currentMs = Date.parse('2026-01-01T00:00:00.000Z');
    const clock = () => new Date(currentMs);
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: { 'ext-post-1': [adapterComment()] },
    });
    const getCommentsSpy = vi.spyOn(adapter, 'getComments');
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
      now: clock,
      syncFreshnessMs: 60_000,
    });

    await service.getCommentsForPost('post-1', { tenantId: TENANT });
    currentMs += 60_000;
    await service.getCommentsForPost('post-1', { tenantId: TENANT });

    expect(getCommentsSpy).toHaveBeenCalledTimes(2);
  });

  it('should still skip the adapter entirely when getComments is unsupported, independent of staleness', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      capabilities: { getComments: false },
    });
    const getCommentsSpy = vi.spyOn(adapter, 'getComments');
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
      syncFreshnessMs: 60_000,
    });

    await service.getCommentsForPost('post-1', { tenantId: TENANT });
    await service.getCommentsForPost('post-1', { tenantId: TENANT });

    expect(getCommentsSpy).not.toHaveBeenCalled();
  });
});

describe('createCommentService — sync-detected soft-delete', () => {
  let repository: FakeCommentRepository;
  let currentMs: number;
  let clock: () => Date;

  beforeEach(() => {
    currentMs = Date.parse('2026-01-01T00:00:00.000Z');
    clock = () => new Date(currentMs);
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
  });

  it('should soft-delete a comment absent from a later sync’s fetched batch', async () => {
    let currentAdapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [
          adapterComment({ externalId: 'c-1', text: 'stays' }),
          adapterComment({ externalId: 'c-2', text: 'removed upstream' }),
        ],
      },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => currentAdapter,
      now: clock,
      syncFreshnessMs: 60_000,
    });

    const first = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });
    expect(first.map((c) => c.text).sort()).toEqual([
      'removed upstream',
      'stays',
    ]);

    currentMs += 60_000;
    currentAdapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [adapterComment({ externalId: 'c-1', text: 'stays' })],
      },
    });
    const second = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });

    expect(second.map((c) => c.text)).toEqual(['stays']);
  });

  it('should never soft-delete a reply-origin comment even when the adapter’s fetch omits it', async () => {
    const currentAdapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [adapterComment({ externalId: 'c-1', text: 'root' })],
      },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => currentAdapter,
      now: clock,
      syncFreshnessMs: 60_000,
    });

    const initial = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });
    const parent = initial.find((c) => c.externalId === 'c-1');
    if (!parent) throw new Error('parent comment not found');
    const reply = await service.replyToComment(parent.id, 'thanks!', {
      tenantId: TENANT,
    });

    // A re-sync that only re-confirms the parent must not touch the reply — the adapter's fetch never independently returns it.
    currentMs += 60_000;
    const afterSync = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });

    expect(afterSync.some((c) => c.id === reply.id)).toBe(true);
  });

  it('should un-delete a comment that reappears in a later sync after being soft-deleted', async () => {
    let currentAdapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [
          adapterComment({ externalId: 'c-1', text: 'first' }),
          adapterComment({ externalId: 'c-2', text: 'second' }),
        ],
      },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => currentAdapter,
      now: clock,
      syncFreshnessMs: 60_000,
    });

    await service.getCommentsForPost('post-1', { tenantId: TENANT });

    currentMs += 60_000;
    currentAdapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [adapterComment({ externalId: 'c-1', text: 'first' })],
      },
    });
    const afterRemoval = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });
    expect(afterRemoval.map((c) => c.externalId)).toEqual(['c-1']);

    currentMs += 60_000;
    currentAdapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [
          adapterComment({ externalId: 'c-1', text: 'first' }),
          adapterComment({ externalId: 'c-2', text: 'second' }),
        ],
      },
    });
    const afterReappearance = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });

    expect(afterReappearance.map((c) => c.externalId).sort()).toEqual([
      'c-1',
      'c-2',
    ]);
  });

  it('should not soft-delete anything when the sync is skipped because the cache is still fresh', async () => {
    repository.seedPost({
      id: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      platformPostId: 'ext-post-1',
      lastSyncedAt: clock().toISOString(),
    });
    repository.seedComment({
      id: 'cached-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: 'c-1',
      text: 'already cached',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
    });
    // If the diff ran against this empty batch, it would wipe the cached comment — it must not run at all while the cache is fresh.
    const adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: { 'ext-post-1': [] },
    });
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
      now: clock,
      syncFreshnessMs: 60_000,
    });

    const comments = await service.getCommentsForPost('post-1', {
      tenantId: TENANT,
    });

    expect(comments.map((c) => c.text)).toEqual(['already cached']);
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

describe('createCommentService — replyToComment against real adapter instances', () => {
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
      platformPostId: 'tweet-root-1',
    });
    repository.seedComment({
      id: 'comment-1',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: 'tweet-reply-1',
      text: 'This looks great!',
      platformCreatedAt: '2026-07-01T12:05:00.000Z',
    });
    repository.seedComment({
      id: 'comment-2',
      postId: 'post-1',
      accountId: 'account-1',
      platform: 'x',
      externalId: 'tweet-reply-2',
      text: 'Agreed, been waiting for this.',
      platformCreatedAt: '2026-07-01T12:10:00.000Z',
    });
  });

  it('should not collide on the generated native reply id across two distinct replies, each resolved to a fresh adapter instance (matching the registry)', async () => {
    // Regression for TASK-26: a per-adapter-instance `replySeq` restarting at 0 on every fresh instance
    // made every real reply's generated id identical, colliding on `comments`' unique (platform,
    // platform_comment_id) constraint. `resolvePlatformAdapter` here mirrors `getPlatformAdapter` by
    // constructing a brand new adapter on every call — reusing one instance across both calls would hide
    // the bug entirely.
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => createXAdapter(),
    });

    const first = await service.replyToComment('comment-1', 'first reply', {
      tenantId: TENANT,
    });
    const second = await service.replyToComment('comment-2', 'second reply', {
      tenantId: TENANT,
    });

    expect(first.externalId).not.toBe(second.externalId);
    expect(first.externalId).toBeTruthy();
    expect(second.externalId).toBeTruthy();
  });
});

describe('createCommentService — replyToComment post-adapter-call write failure', () => {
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

  it('should mark the pending reply failed and surface a real error, not a stuck-pending row a later retry can pass off as success, when markReplyPosted fails', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'x' });
    repository.failNextMarkReplyPosted(new Error('write failed'));
    const insertSpy = vi.spyOn(repository, 'insertPendingReply');
    const service = createCommentService({
      repository,
      resolvePlatformAdapter: () => adapter,
    });

    await expect(
      service.replyToComment('comment-1', 'reconciliation test', {
        tenantId: TENANT,
      }),
    ).rejects.toThrow('write failed');

    const pending = await insertSpy.mock.results[0]?.value;
    expect(pending).toBeDefined();
    // isVisibleReply only excludes `failed` rows — a still-`pending` row (the bug) would still be visible here.
    const stuck = await repository.findCommentForTenant(pending.id, TENANT);
    expect(stuck).toBeNull();

    // The write failure was one-shot; adapter.replyToComment was already called once above, so the platform
    // genuinely did accept the first reply — this is the "worse" failure mode the ADR 0003 addendum names.
    expect(adapter.getPostedReplies()).toHaveLength(1);

    const retry = await service.replyToComment(
      'comment-1',
      'reconciliation test',
      {
        tenantId: TENANT,
      },
    );

    expect(retry.authorName).not.toBe('');
    expect(retry.externalId).not.toBe('');
    expect(retry.id).not.toBe(pending.id);
    expect(adapter.getPostedReplies()).toHaveLength(2);
  });
});
