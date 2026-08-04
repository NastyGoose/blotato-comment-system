/**
 * Platforms supported today; the array grows as adapters are added (TASK-4). A `const` array (not a TS
 * `enum`) so the values stay plain strings usable as-is in SQL, JSON-schema `enum: [...]`, and JS equality
 * — and so the same array can be enumerated at runtime (Swagger schema, the TS-vs-SQL drift guard in
 * `src/scripts/check-platform-drift.ts`), which a type-only union can't be.
 */
export const PLATFORMS = [
  'instagram',
  'tiktok',
  'linkedin',
  'facebook',
  'x',
  'threads',
  'bluesky',
  'pinterest',
  'youtube',
] as const;

export type Platform = (typeof PLATFORMS)[number];

/** A comment (or reply) normalized to a platform-agnostic shape. */
export interface Comment {
  id: string;
  postId: string;
  accountId: string;
  platform: Platform;
  parentCommentId: string | null;
  authorName: string;
  text: string;
  createdAt: string;
  /** Platform-native id, preserved for round-tripping replies back through the adapter. */
  externalId: string;
  /** Raw platform-specific fields that don't map to the canonical shape. */
  metadata: Record<string, unknown>;
}

/**
 * A comment as an adapter can honestly produce it: no surrogate `id`/`postId` (assigned on persistence),
 * and `parentCommentId` always `null` — only the service can resolve a native parent id to our surrogate
 * id. The native parent id, if any, travels in `metadata.nativeParentId` instead.
 */
export type AdapterComment = Omit<Comment, 'id' | 'postId'>;

/**
 * Whether a comment row was ingested from the platform or created here as a reply (ADR 0003). A `const`
 * object + derived union, not a TS `enum` — the values stay plain strings, so they interpolate directly
 * into hand-written SQL (`db/postgres-comment.repository.ts`) and compare directly in the fake
 * repository's JS equality checks, with no enum-wrapper unwrapping either place.
 */
export const CommentOrigin = {
  Platform: 'platform',
  Reply: 'reply',
} as const;

export type CommentOrigin = (typeof CommentOrigin)[keyof typeof CommentOrigin];

/** A reply's posting lifecycle (ADR 0003); only set when `origin` is `CommentOrigin.Reply`. Same `const`-object rationale as `CommentOrigin`. */
export const ReplyStatus = {
  Pending: 'pending',
  Posted: 'posted',
  Failed: 'failed',
} as const;

export type ReplyStatus = (typeof ReplyStatus)[keyof typeof ReplyStatus];

/** A `comments` row as persistence sees it — carries the reply-lifecycle fields (`origin`, `replyStatus`) for ADR 0003. */
export interface CommentRecord {
  id: string;
  postId: string;
  accountId: string;
  platform: Platform;
  parentCommentId: string | null;
  authorName: string;
  text: string;
  /** Platform-native id (`platform_comment_id`); null only while `pending`. */
  externalId: string | null;
  /** When the comment happened on the platform; null only while `pending`. */
  platformCreatedAt: string | null;
  /** When our system wrote the row (ingestion/request time). */
  createdAt: string;
  metadata: Record<string, unknown>;
  origin: CommentOrigin;
  replyStatus: ReplyStatus | null;
  /** ADR 0005 soft-delete stance; every read method already filters this out. */
  deletedAt: string | null;
}

/** A `posts` row joined just enough to resolve post → account → platform. */
export interface PostRecord {
  id: string;
  accountId: string;
  platform: Platform;
  platformPostId: string;
  /** When the on-demand sync last completed for this post; null if it has never synced. */
  lastSyncedAt: string | null;
}
