import { CommentOrigin, ReplyStatus } from './comment.repository.js';
import type {
  CommentRecord,
  CommentRepository,
  FindRecentReplyInput,
  InsertPendingReplyInput,
  ListCommentsForPostOptions,
  MarkReplyPostedInput,
  PostRecord,
  UpsertPlatformCommentInput,
} from './comment.repository.js';

/** Minimal subset of `pg.Pool` — lets this implementation run against PGlite in tests and a real `Pool` in production. */
export interface Queryable {
  query<T extends object = Record<string, unknown>>(
    text: string,
    params?: unknown[],
  ): Promise<{ rows: T[] }>;
}

interface CommentRow {
  id: string;
  post_id: string;
  account_id: string;
  platform: string;
  parent_comment_id: string | null;
  author_name: string;
  text: string;
  platform_comment_id: string | null;
  platform_created_at: string | null;
  created_at: string;
  metadata: Record<string, unknown>;
  origin: CommentOrigin;
  reply_status: ReplyStatus | null;
  deleted_at: string | null;
}

const COMMENT_COLUMNS = `
  id, post_id, account_id, platform, parent_comment_id, author_name, text,
  platform_comment_id, platform_created_at, created_at, metadata, origin,
  reply_status, deleted_at
`;

// `COMMENT_COLUMNS`, `c.`-qualified — comments and social_accounts share 4 column names; an unqualified
// join select is rejected by Postgres as ambiguous (42702).
const QUALIFIED_COMMENT_COLUMNS = COMMENT_COLUMNS.split(',')
  .map((column) => `c.${column.trim()}`)
  .join(', ');

function toCommentRecord(row: CommentRow): CommentRecord {
  return {
    id: row.id,
    postId: row.post_id,
    accountId: row.account_id,
    platform: row.platform as CommentRecord['platform'],
    parentCommentId: row.parent_comment_id,
    authorName: row.author_name,
    text: row.text,
    externalId: row.platform_comment_id,
    platformCreatedAt: row.platform_created_at,
    createdAt: row.created_at,
    metadata: row.metadata,
    origin: row.origin,
    replyStatus: row.reply_status,
    deletedAt: row.deleted_at,
  };
}

/** Postgres-backed `CommentRepository` — hand-written SQL kept portable across Postgres/Supabase/PGlite. */
export function createPostgresCommentRepository(
  db: Queryable,
): CommentRepository {
  return {
    async findPostForTenant(postId, tenantId) {
      const result = await db.query<{
        id: string;
        account_id: string;
        platform: string;
        platform_post_id: string;
        last_synced_at: string | null;
      }>(
        `select p.id, p.account_id, p.platform, p.platform_post_id, p.last_synced_at
         from posts p
         join social_accounts a on a.id = p.account_id
         where p.id = $1 and a.tenant_id = $2
           and p.deleted_at is null and a.deleted_at is null`,
        [postId, tenantId],
      );
      const row = result.rows[0];
      if (!row) return null;
      const record: PostRecord = {
        id: row.id,
        accountId: row.account_id,
        platform: row.platform as PostRecord['platform'],
        platformPostId: row.platform_post_id,
        lastSyncedAt: row.last_synced_at,
      };
      return record;
    },

    async markPostSynced(postId: string, syncedAt: string) {
      await db.query('update posts set last_synced_at = $2 where id = $1', [
        postId,
        syncedAt,
      ]);
    },

    async findCommentForTenant(commentId, tenantId) {
      const result = await db.query<CommentRow>(
        `select ${QUALIFIED_COMMENT_COLUMNS}
         from comments c
         join social_accounts a on a.id = c.account_id
         where c.id = $1 and a.tenant_id = $2
           and c.deleted_at is null and a.deleted_at is null
           and (c.reply_status is null or c.reply_status <> '${ReplyStatus.Failed}')`,
        [commentId, tenantId],
      );
      const row = result.rows[0];
      return row ? toCommentRecord(row) : null;
    },

    async findByExternalId(platform, externalId) {
      const result = await db.query<CommentRow>(
        `select ${COMMENT_COLUMNS}
         from comments
         where platform = $1 and platform_comment_id = $2 and deleted_at is null`,
        [platform, externalId],
      );
      const row = result.rows[0];
      return row ? toCommentRecord(row) : null;
    },

    async listCommentsForPost(
      postId: string,
      opts: ListCommentsForPostOptions,
    ) {
      const result = await db.query<CommentRow>(
        `select ${COMMENT_COLUMNS}
         from comments
         where post_id = $1 and deleted_at is null
           and (reply_status is null or reply_status = '${ReplyStatus.Posted}')
         order by platform_created_at nulls last, id
         limit $2 offset $3`,
        [postId, opts.limit, opts.offset],
      );
      return result.rows.map(toCommentRecord);
    },

    async upsertPlatformComment(input: UpsertPlatformCommentInput) {
      const result = await db.query<CommentRow>(
        `insert into comments
           (post_id, account_id, platform, author_name, text, metadata,
            platform_comment_id, platform_created_at, origin)
         values ($1, $2, $3, $4, $5, $6, $7, $8, '${CommentOrigin.Platform}')
         on conflict (platform, platform_comment_id) do update set
           author_name = excluded.author_name,
           text = excluded.text,
           metadata = excluded.metadata,
           platform_created_at = excluded.platform_created_at,
           deleted_at = null
         returning ${COMMENT_COLUMNS}`,
        [
          input.postId,
          input.accountId,
          input.platform,
          input.authorName,
          input.text,
          input.metadata,
          input.externalId,
          input.platformCreatedAt,
        ],
      );
      const row = result.rows[0];
      if (!row) {
        throw new Error('upsertPlatformComment: insert returned no row');
      }
      return toCommentRecord(row);
    },

    async setParentCommentId(id, parentCommentId) {
      await db.query(
        'update comments set parent_comment_id = $2 where id = $1',
        [id, parentCommentId],
      );
    },

    async softDeleteMissingComments(postId, seenExternalIds) {
      await db.query(
        `update comments
         set deleted_at = now()
         where post_id = $1 and origin = '${CommentOrigin.Platform}' and deleted_at is null
           and not (platform_comment_id = any($2::text[]))`,
        [postId, seenExternalIds],
      );
    },

    async findRecentReply(input: FindRecentReplyInput) {
      const result = await db.query<CommentRow>(
        `select ${COMMENT_COLUMNS}
         from comments
         where origin = '${CommentOrigin.Reply}' and account_id = $1 and parent_comment_id = $2
           and text = $3 and reply_status in ('${ReplyStatus.Pending}', '${ReplyStatus.Posted}')
           and created_at >= $4 and deleted_at is null
         order by created_at desc
         limit 1`,
        [input.accountId, input.parentCommentId, input.text, input.since],
      );
      const row = result.rows[0];
      return row ? toCommentRecord(row) : null;
    },

    async insertPendingReply(input: InsertPendingReplyInput) {
      const result = await db.query<CommentRow>(
        `insert into comments
           (post_id, account_id, platform, parent_comment_id, author_name, text,
            origin, reply_status)
         values ($1, $2, $3, $4, '', $5, '${CommentOrigin.Reply}', '${ReplyStatus.Pending}')
         returning ${COMMENT_COLUMNS}`,
        [
          input.postId,
          input.accountId,
          input.platform,
          input.parentCommentId,
          input.text,
        ],
      );
      const row = result.rows[0];
      if (!row) {
        throw new Error('insertPendingReply: insert returned no row');
      }
      return toCommentRecord(row);
    },

    async markReplyPosted(id: string, input: MarkReplyPostedInput) {
      const result = await db.query<CommentRow>(
        `update comments
         set reply_status = '${ReplyStatus.Posted}',
             platform_comment_id = $2,
             platform_created_at = $3,
             author_name = $4,
             metadata = $5
         where id = $1
         returning ${COMMENT_COLUMNS}`,
        [
          id,
          input.externalId,
          input.platformCreatedAt,
          input.authorName,
          input.metadata,
        ],
      );
      const row = result.rows[0];
      if (!row) {
        throw new Error(`markReplyPosted: no comment with id "${id}"`);
      }
      return toCommentRecord(row);
    },

    async markReplyFailed(id: string) {
      await db.query(
        `update comments set reply_status = '${ReplyStatus.Failed}' where id = $1`,
        [id],
      );
    },
  };
}
