/** Platforms supported today; the union grows as adapters are added (TASK-4). */
export type Platform =
  | 'instagram'
  | 'tiktok'
  | 'linkedin'
  | 'facebook'
  | 'x'
  | 'threads'
  | 'bluesky'
  | 'pinterest'
  | 'youtube';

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
