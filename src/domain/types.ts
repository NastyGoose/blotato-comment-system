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
