import {
  NotFoundError,
  UnsupportedOperationError,
} from '../../domain/errors.js';
import type { AdapterComment } from '../../domain/types.js';
import type { AdapterOperation, PlatformAdapter } from '../adapter.js';

/**
 * YouTube (stubbed): a reply's `parentId` always points at the thread's top-level comment — no replying
 * to a reply, one level of nesting only (contrast `x.adapter.ts`).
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
 * Stubbed YouTube adapter — in-memory fixture data, no real HTTP/OAuth. A live implementation would call
 * `commentThreads.list` (1 quota unit) for `getComments` and `comments.insert` (50 quota units, against a
 * ~10k/day default project quota) for `replyToComment` — motivates the cache-in-DB read model.
 * Each factory call owns its own fixture state.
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
