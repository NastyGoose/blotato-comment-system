import { describe, expect, it } from 'vitest';
import {
  NotFoundError,
  UnsupportedOperationError,
} from '../../domain/errors.js';
import { createYoutubeAdapter } from './youtube.adapter.js';

describe('createYoutubeAdapter — getComments', () => {
  it("should normalize the known video's comments to AdapterComment, preserving externalId and metadata", async () => {
    const adapter = createYoutubeAdapter();

    const comments = await adapter.getComments('video-1', 'account-1');

    expect(comments).toHaveLength(2);
    const topLevel = comments.find((c) => c.externalId === 'yt-comment-1');
    expect(topLevel).toEqual({
      accountId: 'account-1',
      platform: 'youtube',
      parentCommentId: null,
      authorName: 'Carol',
      text: 'Great video!',
      createdAt: '2026-07-02T09:00:00.000Z',
      externalId: 'yt-comment-1',
      metadata: {
        authorChannelId: 'channel-1',
        nativeParentId: null,
        likeCount: 15,
      },
    });
  });

  it('should preserve the top-level comment id as nativeParentId for a reply (one-level nesting)', async () => {
    const adapter = createYoutubeAdapter();

    const comments = await adapter.getComments('video-1', 'account-1');

    const reply = comments.find((c) => c.externalId === 'yt-reply-1');
    expect(reply?.metadata.nativeParentId).toBe('yt-comment-1');
    expect(reply?.parentCommentId).toBeNull();
  });

  it('should throw NotFoundError when postExternalId is not a known video', async () => {
    const adapter = createYoutubeAdapter();

    await expect(
      adapter.getComments('unknown-video', 'account-1'),
    ).rejects.toThrow(NotFoundError);
  });
});

describe('createYoutubeAdapter — replyToComment', () => {
  it('should post a reply to a top-level comment and return it normalized', async () => {
    const adapter = createYoutubeAdapter();

    const reply = await adapter.replyToComment(
      'account-1',
      'yt-comment-1',
      'thanks!',
    );

    expect(reply.text).toBe('thanks!');
    expect(reply.platform).toBe('youtube');
    expect(reply.parentCommentId).toBeNull();
    expect(reply.metadata.nativeParentId).toBe('yt-comment-1');
  });

  it('should throw UnsupportedOperationError when replying to a reply (not a top-level comment)', async () => {
    const adapter = createYoutubeAdapter();

    await expect(
      adapter.replyToComment('account-1', 'yt-reply-1', 'nested reply'),
    ).rejects.toThrow(UnsupportedOperationError);
  });

  it('should throw NotFoundError when parentExternalId is not a known comment', async () => {
    const adapter = createYoutubeAdapter();

    await expect(
      adapter.replyToComment('account-1', 'unknown-comment', 'text'),
    ).rejects.toThrow(NotFoundError);
  });

  it('should not leak posted replies between separate adapter instances', async () => {
    const first = createYoutubeAdapter();
    const second = createYoutubeAdapter();

    await first.replyToComment('account-1', 'yt-comment-1', 'only on first');

    const secondComments = await second.getComments('video-1', 'account-1');
    expect(secondComments.map((c) => c.text)).not.toContain('only on first');
  });
});

describe('createYoutubeAdapter — capabilities', () => {
  it('should report both operations as supported', () => {
    const adapter = createYoutubeAdapter();
    expect(adapter.capabilities).toEqual({
      getComments: true,
      replyToComment: true,
    });
  });
});
