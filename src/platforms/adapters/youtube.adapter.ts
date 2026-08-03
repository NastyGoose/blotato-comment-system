import {
  NotFoundError,
  UnsupportedOperationError,
} from '../../domain/errors.js';
import type {
  AdapterComment,
  AdapterOperation,
  PlatformAdapter,
} from '../adapter.js';

/**
 * YouTube's native shape (stubbed), modeled on the real Data API v3
 * `commentThreads.list` response: a "post" is a video; top-level comments
 * come back as `commentThread`s, and every reply's `parentId` always points
 * at the thread's top-level comment — YouTube has no concept of replying to
 * a reply (the API flattens all of a thread's replies under one parent).
 * This is the genuinely different comment model from X's arbitrarily deep
 * reply chains (`x.adapter.ts`): effectively one level of nesting, not N.
 */
interface YouTubeNativeComment {
  id: string;
  videoId: string;
  /** `null` for a top-level comment; otherwise the thread's top-level id. */
  parentId: string | null;
  authorDisplayName: string;
  authorChannelId: string;
  textDisplay: string;
  publishedAt: string;
  likeCount: number;
}

const videoIds = ['video-1'];

function seedComments(): Record<string, YouTubeNativeComment> {
  return {
    'yt-comment-1': {
      id: 'yt-comment-1',
      videoId: 'video-1',
      parentId: null,
      authorDisplayName: 'Carol',
      authorChannelId: 'channel-1',
      textDisplay: 'Great video!',
      publishedAt: '2026-07-02T09:00:00.000Z',
      likeCount: 15,
    },
    'yt-reply-1': {
      id: 'yt-reply-1',
      videoId: 'video-1',
      parentId: 'yt-comment-1',
      authorDisplayName: 'Blotato',
      authorChannelId: 'channel-owner',
      textDisplay: 'Thanks for watching!',
      publishedAt: '2026-07-02T09:10:00.000Z',
      likeCount: 3,
    },
  };
}

function toAdapterComment(
  comment: YouTubeNativeComment,
  accountId: string,
): AdapterComment {
  return {
    accountId,
    platform: 'youtube',
    parentCommentId: null,
    authorName: comment.authorDisplayName,
    text: comment.textDisplay,
    createdAt: comment.publishedAt,
    externalId: comment.id,
    metadata: {
      authorChannelId: comment.authorChannelId,
      nativeParentId: comment.parentId,
      likeCount: comment.likeCount,
    },
  };
}

const capabilities: Readonly<Record<AdapterOperation, boolean>> = {
  getComments: true,
  replyToComment: true,
};

/**
 * Stubbed YouTube adapter — in-memory fixture data, no real HTTP/OAuth. A
 * live implementation would call `commentThreads.list?videoId=` for
 * `getComments` and `comments.insert` (with `parentId` set) for
 * `replyToComment`, authenticated with the channel owner's OAuth2 refresh
 * token (scope `youtube.force-ssl`) resolved from `accountId`. Worth noting
 * for the cache-in-DB decision in `docs/assumptions.md`: `comments.insert`
 * costs 50 quota units against YouTube's ~10k/day default project quota,
 * `commentThreads.list` costs 1 — another reason not to call live on every
 * read.
 *
 * Each call to this factory owns its own fixture state, same reasoning as
 * `x.adapter.ts`.
 */
export function createYoutubeAdapter(): PlatformAdapter {
  const comments = seedComments();
  let replySeq = 0;

  return {
    platform: 'youtube',
    capabilities,

    async getComments(postExternalId, accountId) {
      if (!videoIds.includes(postExternalId)) {
        throw new NotFoundError(
          `youtube: no video with id "${postExternalId}"`,
        );
      }
      return Object.values(comments)
        .filter((comment) => comment.videoId === postExternalId)
        .map((comment) => toAdapterComment(comment, accountId));
    },

    async replyToComment(accountId, parentExternalId, text) {
      const parent = comments[parentExternalId];
      if (!parent) {
        throw new NotFoundError(
          `youtube: no comment with id "${parentExternalId}"`,
        );
      }
      if (parent.parentId !== null) {
        throw new UnsupportedOperationError(
          `youtube: cannot reply to "${parentExternalId}" — it is itself a reply; YouTube only supports replying to a top-level comment`,
        );
      }
      replySeq += 1;
      const reply: YouTubeNativeComment = {
        id: `yt-reply-generated-${replySeq}`,
        videoId: parent.videoId,
        parentId: parent.id,
        authorDisplayName: 'Connected Channel',
        authorChannelId: 'connected-account',
        textDisplay: text,
        publishedAt: new Date().toISOString(),
        likeCount: 0,
      };
      comments[reply.id] = reply;
      return toAdapterComment(reply, accountId);
    },
  };
}
