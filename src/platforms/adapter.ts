import type { Comment, Platform } from '../domain/types.js';

/**
 * The two operations a `PlatformAdapter` exposes; see `capabilities` below. A `const` object + derived
 * union, not a TS `enum` — `Record<AdapterOperation, boolean>` below needs plain string keys, and Fastify's
 * JSON-schema `enum: [...]` (used elsewhere for this project's other closed sets) wants plain string values
 * too; a real `enum` would need unwrapping to satisfy either.
 */
export const AdapterOperation = {
  GetComments: 'getComments',
  ReplyToComment: 'replyToComment',
} as const;

export type AdapterOperation =
  (typeof AdapterOperation)[keyof typeof AdapterOperation];

/**
 * A comment as an adapter can honestly produce it: no surrogate `id`/`postId` (assigned on persistence),
 * and `parentCommentId` always `null` — only the service can resolve a native parent id to our surrogate
 * id. The native parent id, if any, travels in `metadata.nativeParentId` instead.
 */
export type AdapterComment = Omit<Comment, 'id' | 'postId'>;

/** Boundary between a platform's native API and the domain model — nothing platform-shaped escapes into services or routes. */
export interface PlatformAdapter {
  readonly platform: Platform;

  /**
   * Static capability signal, not a success guarantee — a capability-true op can still fail per-call for
   * a data-dependent reason (e.g. YouTube only accepts top-level reply targets), throwing the same
   * `UnsupportedOperationError`.
   */
  readonly capabilities: Readonly<Record<AdapterOperation, boolean>>;

  /** Lists comments for a post. Throws `UnsupportedOperationError` if `capabilities.getComments` is `false`. */
  getComments(
    postExternalId: string,
    accountId: string,
  ): Promise<AdapterComment[]>;

  /**
   * Posts a reply to `parentExternalId`. Throws `UnsupportedOperationError` if unsupported, or if this
   * specific call is structurally impossible on the platform (e.g. replying to a reply on a
   * top-level-only platform).
   */
  replyToComment(
    accountId: string,
    parentExternalId: string,
    text: string,
  ): Promise<AdapterComment>;
}
