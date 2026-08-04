import { NotFoundError } from '../../domain/errors.js';
import type { AdapterComment } from '../../domain/types.js';
import type { AdapterOperation, PlatformAdapter } from '../adapter.js';

/**
 * X (stubbed): a comment is any reply tweet in the root's conversation, chained via `inReplyToTweetId` —
 * X supports arbitrarily deep reply nesting, unlike YouTube's one level (see `youtube.adapter.ts`).
 */
interface XNativeTweet {
  id: string;
  conversationId: string;
  text: string;
  authorId: string;
  authorUsername: string;
  authorName: string;
  createdAt: string;
  inReplyToTweetId: string | null;
  publicMetrics: {
    likeCount: number;
    replyCount: number;
    retweetCount: number;
  };
}

const rootTweetIds = ['tweet-root-1'];

function seedTweets(): Record<string, XNativeTweet> {
  return {
    'tweet-root-1': {
      id: 'tweet-root-1',
      conversationId: 'tweet-root-1',
      text: 'Announcing our new feature!',
      authorId: 'user-1',
      authorUsername: 'blotato',
      authorName: 'Blotato',
      createdAt: '2026-07-01T12:00:00.000Z',
      inReplyToTweetId: null,
      publicMetrics: { likeCount: 120, replyCount: 2, retweetCount: 10 },
    },
    'tweet-reply-1': {
      id: 'tweet-reply-1',
      conversationId: 'tweet-root-1',
      text: 'This looks great!',
      authorId: 'user-2',
      authorUsername: 'alice',
      authorName: 'Alice',
      createdAt: '2026-07-01T12:05:00.000Z',
      inReplyToTweetId: 'tweet-root-1',
      publicMetrics: { likeCount: 4, replyCount: 1, retweetCount: 0 },
    },
    'tweet-reply-2': {
      id: 'tweet-reply-2',
      conversationId: 'tweet-root-1',
      text: 'Agreed, been waiting for this.',
      authorId: 'user-3',
      authorUsername: 'bob',
      authorName: 'Bob',
      createdAt: '2026-07-01T12:10:00.000Z',
      inReplyToTweetId: 'tweet-reply-1',
      publicMetrics: { likeCount: 1, replyCount: 0, retweetCount: 0 },
    },
  };
}

function toAdapterComment(
  tweet: XNativeTweet,
  accountId: string,
): AdapterComment {
  return {
    accountId,
    platform: 'x',
    parentCommentId: null,
    authorName: tweet.authorName,
    text: tweet.text,
    createdAt: tweet.createdAt,
    externalId: tweet.id,
    metadata: {
      authorUsername: tweet.authorUsername,
      authorId: tweet.authorId,
      conversationId: tweet.conversationId,
      nativeParentId: tweet.inReplyToTweetId,
      publicMetrics: tweet.publicMetrics,
    },
  };
}

const capabilities: Readonly<Record<AdapterOperation, boolean>> = {
  getComments: true,
  replyToComment: true,
};

/**
 * Stubbed X/Twitter adapter — in-memory fixture data, no real HTTP/OAuth. A live implementation would call
 * X API v2 `GET /2/tweets/search/recent` for `getComments` and `POST /2/tweets` for `replyToComment`.
 * Each factory call owns its own fixture state, so instances don't leak state between tests.
 */
export function createXAdapter(): PlatformAdapter {
  const tweets = seedTweets();
  let replySeq = 0;

  return {
    platform: 'x',
    capabilities,

    async getComments(postExternalId, accountId) {
      if (!rootTweetIds.includes(postExternalId)) {
        throw new NotFoundError(`x: no post with id "${postExternalId}"`);
      }
      return Object.values(tweets)
        .filter(
          (tweet) =>
            tweet.conversationId === postExternalId &&
            tweet.id !== postExternalId,
        )
        .map((tweet) => toAdapterComment(tweet, accountId));
    },

    async replyToComment(accountId, parentExternalId, text) {
      const parent = tweets[parentExternalId];
      if (!parent) {
        throw new NotFoundError(`x: no comment with id "${parentExternalId}"`);
      }
      replySeq += 1;
      const reply: XNativeTweet = {
        id: `tweet-reply-generated-${replySeq}`,
        conversationId: parent.conversationId,
        text,
        authorId: 'connected-account',
        authorUsername: 'connected-account',
        authorName: 'Connected Account',
        createdAt: new Date().toISOString(),
        inReplyToTweetId: parentExternalId,
        publicMetrics: { likeCount: 0, replyCount: 0, retweetCount: 0 },
      };
      tweets[reply.id] = reply;
      return toAdapterComment(reply, accountId);
    },
  };
}
