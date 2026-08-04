import { describe, expect, it } from 'vitest';
import { UnsupportedOperationError } from '../../domain/errors.js';
import { RateLimitedError } from '../../domain/errors.js';
import type { AdapterComment } from '../../domain/types.js';
import { FakePlatformAdapter } from './fake.adapter.js';

const sampleComment: AdapterComment = {
  accountId: 'account-1',
  platform: 'instagram',
  parentCommentId: null,
  authorName: 'Dana',
  text: 'nice post',
  createdAt: '2026-07-01T00:00:00.000Z',
  externalId: 'native-1',
  metadata: {},
};

describe('FakePlatformAdapter — configurable comments', () => {
  it('should return the configured comments for a matching postExternalId', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'instagram',
      commentsByPost: { 'post-1': [sampleComment] },
    });

    const comments = await adapter.getComments('post-1', 'account-1');

    expect(comments).toEqual([sampleComment]);
  });

  it('should return an empty list for a postExternalId with no configured comments', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'instagram' });

    const comments = await adapter.getComments('post-1', 'account-1');

    expect(comments).toEqual([]);
  });

  it('should take on the platform passed at construction', () => {
    const adapter = new FakePlatformAdapter({ platform: 'bluesky' });
    expect(adapter.platform).toBe('bluesky');
  });
});

describe('FakePlatformAdapter — configurable errors', () => {
  it('should throw the configured getCommentsError instead of returning', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'instagram',
      getCommentsError: new RateLimitedError('too many requests'),
    });

    await expect(adapter.getComments('post-1', 'account-1')).rejects.toThrow(
      RateLimitedError,
    );
  });

  it('should throw the configured replyToCommentError instead of returning', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'instagram',
      replyToCommentError: new RateLimitedError('too many requests'),
    });

    await expect(
      adapter.replyToComment('account-1', 'native-1', 'hi'),
    ).rejects.toThrow(RateLimitedError);
  });
});

describe('FakePlatformAdapter — replyToComment', () => {
  it('should return a reply normalized with the given text and a generated externalId', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'instagram' });

    const reply = await adapter.replyToComment('account-1', 'native-1', 'hi');

    expect(reply.text).toBe('hi');
    expect(reply.accountId).toBe('account-1');
    expect(reply.platform).toBe('instagram');
    expect(reply.metadata.nativeParentId).toBe('native-1');
    expect(reply.externalId).toEqual(expect.any(String));
  });

  it('should record posted replies in order via getPostedReplies', async () => {
    const adapter = new FakePlatformAdapter({ platform: 'instagram' });

    await adapter.replyToComment('account-1', 'native-1', 'first');
    await adapter.replyToComment('account-1', 'native-1', 'second');

    expect(adapter.getPostedReplies().map((r) => r.text)).toEqual([
      'first',
      'second',
    ]);
  });
});

describe('FakePlatformAdapter — capabilities', () => {
  it('should default both operations to supported when capabilities is omitted', () => {
    const adapter = new FakePlatformAdapter({ platform: 'instagram' });
    expect(adapter.capabilities).toEqual({
      getComments: true,
      replyToComment: true,
    });
  });

  it('should throw UnsupportedOperationError from getComments when configured unsupported', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'instagram',
      capabilities: { getComments: false },
    });

    await expect(adapter.getComments('post-1', 'account-1')).rejects.toThrow(
      UnsupportedOperationError,
    );
  });

  it('should throw UnsupportedOperationError from replyToComment when configured unsupported', async () => {
    const adapter = new FakePlatformAdapter({
      platform: 'instagram',
      capabilities: { replyToComment: false },
    });

    await expect(
      adapter.replyToComment('account-1', 'native-1', 'hi'),
    ).rejects.toThrow(UnsupportedOperationError);
  });
});
