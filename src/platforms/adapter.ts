import type { Comment, Platform } from '../domain/types.js';

/** The two operations a `PlatformAdapter` exposes; see `capabilities` below. */
export type AdapterOperation = 'getComments' | 'replyToComment';

/**
 * A comment as an adapter can honestly produce it. Adapters normalize a
 * platform's native shape, but they cannot know our surrogate `id` (assigned
 * on persistence) or `postId` (the caller already knows it — it's how it
 * picked which post's native id to pass as `postExternalId` in the first
 * place, so re-deriving it inside the adapter would be a fake dependency).
 * `parentCommentId` is always `null` here for the same reason: an adapter
 * cannot resolve a native parent id to our surrogate comment id, only the
 * comment service can (by looking up `platform_comment_id`). The native
 * parent, when one exists, travels in `metadata.nativeParentId` instead —
 * see `docs/assumptions.md` "Scope of comment: threading depth". The comment
 * service (TASK-5) attaches `id`/`postId` and resolves `parentCommentId`
 * before persisting.
 */
export type AdapterComment = Omit<Comment, 'id' | 'postId'>;

/**
 * Boundary between a social platform's native API and the domain model.
 * Implementations normalize platform-native shapes into `AdapterComment`
 * here — nothing platform-shaped should escape into services or routes.
 */
export interface PlatformAdapter {
  readonly platform: Platform;

  /**
   * Coarse, statically-checkable capability signal: lets a caller branch on
   * "does this platform's API expose this operation at all" without an
   * invoke-and-catch. `true` doesn't guarantee a given call succeeds — a
   * capability-true operation can still fail for a specific call for a
   * data-dependent reason (e.g. YouTube only accepts a top-level comment as
   * a reply target); that path throws `UnsupportedOperationError` too, same
   * taxonomy, finer grain than this flag.
   */
  readonly capabilities: Readonly<Record<AdapterOperation, boolean>>;

  /**
   * Lists comments for a post. `postExternalId` is the platform's native
   * post id (what the platform API needs); `accountId` is our internal
   * connected-account id (what resolves platform credentials). Throws
   * `UnsupportedOperationError` if `capabilities.getComments` is `false`.
   */
  getComments(
    postExternalId: string,
    accountId: string,
  ): Promise<AdapterComment[]>;

  /**
   * Posts a reply to `parentExternalId` (the platform's native id for the
   * comment or reply being replied to). Throws `UnsupportedOperationError`
   * if `capabilities.replyToComment` is `false`, or if this specific call is
   * structurally impossible on the platform (e.g. replying to a reply where
   * the platform only supports replying to top-level comments).
   */
  replyToComment(
    accountId: string,
    parentExternalId: string,
    text: string,
  ): Promise<AdapterComment>;
}
