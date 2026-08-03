import { describe, expect, it } from 'vitest';
import { NotFoundError } from '../../domain/errors.js';
import { createXAdapter } from './x.adapter.js';

describe('createXAdapter — getComments', () => {
  it("should normalize the known post's reply tweets to AdapterComment, preserving externalId and metadata", async () => {
    const adapter = createXAdapter();

    const comments = await adapter.getComments('tweet-root-1', 'account-1');

    expect(comments).toHaveLength(2);
    const first = comments.find((c) => c.externalId === 'tweet-reply-1');
    expect(first).toEqual({
      accountId: 'account-1',
      platform: 'x',
      parentCommentId: null,
      authorName: 'Alice',
      text: 'This looks great!',
      createdAt: '2026-07-01T12:05:00.000Z',
      externalId: 'tweet-reply-1',
      metadata: {
        authorUsername: 'alice',
        authorId: 'user-2',
        conversationId: 'tweet-root-1',
        nativeParentId: 'tweet-root-1',
        publicMetrics: { likeCount: 4, replyCount: 1, retweetCount: 0 },
      },
    });
  });

  it('should preserve the native parent id in metadata for a reply-to-a-reply (deep threading)', async () => {
    const adapter = createXAdapter();

    const comments = await adapter.getComments('tweet-root-1', 'account-1');

    const deepReply = comments.find((c) => c.externalId === 'tweet-reply-2');
    expect(deepReply?.metadata.nativeParentId).toBe('tweet-reply-1');
    expect(deepReply?.parentCommentId).toBeNull();
  });

  it('should throw NotFoundError when postExternalId is not a known post', async () => {
    const adapter = createXAdapter();

    await expect(
      adapter.getComments('unknown-tweet', 'account-1'),
    ).rejects.toThrow(NotFoundError);
  });
});

describe('createXAdapter — replyToComment', () => {
  it('should post a reply and return it normalized with a fresh externalId', async () => {
    const adapter = createXAdapter();

    const reply = await adapter.replyToComment(
      'account-1',
      'tweet-reply-1',
      'me too!',
    );

    expect(reply.text).toBe('me too!');
    expect(reply.accountId).toBe('account-1');
    expect(reply.platform).toBe('x');
    expect(reply.parentCommentId).toBeNull();
    expect(reply.metadata.nativeParentId).toBe('tweet-reply-1');
    expect(reply.externalId).not.toBe('tweet-reply-1');
  });

  it('should make a posted reply visible to a later getComments call on the same instance', async () => {
    const adapter = createXAdapter();
    const reply = await adapter.replyToComment(
      'account-1',
      'tweet-root-1',
      'new reply',
    );

    const comments = await adapter.getComments('tweet-root-1', 'account-1');

    expect(comments.map((c) => c.externalId)).toContain(reply.externalId);
  });

  it('should throw NotFoundError when parentExternalId is not a known comment', async () => {
    const adapter = createXAdapter();

    await expect(
      adapter.replyToComment('account-1', 'unknown-tweet', 'text'),
    ).rejects.toThrow(NotFoundError);
  });

  it('should not leak posted replies between separate adapter instances', async () => {
    const first = createXAdapter();
    const second = createXAdapter();

    await first.replyToComment('account-1', 'tweet-root-1', 'only on first');

    const secondComments = await second.getComments(
      'tweet-root-1',
      'account-1',
    );
    expect(secondComments.map((c) => c.text)).not.toContain('only on first');
  });
});

describe('createXAdapter — capabilities', () => {
  it('should report both operations as supported', () => {
    const adapter = createXAdapter();
    expect(adapter.capabilities).toEqual({
      getComments: true,
      replyToComment: true,
    });
  });
});
