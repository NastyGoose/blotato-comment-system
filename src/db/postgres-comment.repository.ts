import type { Kysely, Selectable } from 'kysely';
import { sql } from 'kysely';
import { CommentOrigin, ReplyStatus } from '../domain/types.js';
import type { CommentRecord, PostRecord } from '../domain/types.js';
import type {
  CommentRepository,
  FindRecentReplyInput,
  InsertPendingReplyInput,
  ListCommentsForPostOptions,
  MarkReplyPostedInput,
  UpsertPlatformCommentInput,
} from './comment.repository.js';
import type { Database } from './database.js';

type CommentRow = Selectable<Database['comments']>;

function toCommentRecord(row: CommentRow): CommentRecord {
  return {
    id: row.id,
    postId: row.post_id,
    accountId: row.account_id,
    platform: row.platform,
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

/** Postgres-backed `CommentRepository`, built on Kysely — a type-safe query builder, not an ORM (no active-record models, no implicit loading). Emits plain, portable Postgres SQL. */
export function createPostgresCommentRepository(
  db: Kysely<Database>,
): CommentRepository {
  return {
    async findPostForTenant(postId, tenantId) {
      const row = await db
        .selectFrom('posts as p')
        .innerJoin('social_accounts as a', 'a.id', 'p.account_id')
        .select([
          'p.id',
          'p.account_id as accountId',
          'p.platform',
          'p.platform_post_id as platformPostId',
          'p.last_synced_at as lastSyncedAt',
        ])
        .where('p.id', '=', postId)
        .where('a.tenant_id', '=', tenantId)
        .where('p.deleted_at', 'is', null)
        .where('a.deleted_at', 'is', null)
        .executeTakeFirst();
      if (!row) return null;
      const record: PostRecord = {
        id: row.id,
        accountId: row.accountId,
        platform: row.platform,
        platformPostId: row.platformPostId,
        lastSyncedAt: row.lastSyncedAt,
      };
      return record;
    },

    async markPostSynced(postId: string, syncedAt: string) {
      await db
        .updateTable('posts')
        .set({ last_synced_at: syncedAt })
        .where('id', '=', postId)
        .execute();
    },

    async findCommentForTenant(commentId, tenantId) {
      const row = await db
        .selectFrom('comments as c')
        .innerJoin('social_accounts as a', 'a.id', 'c.account_id')
        .selectAll('c')
        .where('c.id', '=', commentId)
        .where('a.tenant_id', '=', tenantId)
        .where('c.deleted_at', 'is', null)
        .where('a.deleted_at', 'is', null)
        .where((eb) =>
          eb.or([
            eb('c.reply_status', 'is', null),
            eb('c.reply_status', '<>', ReplyStatus.Failed),
          ]),
        )
        .executeTakeFirst();
      return row ? toCommentRecord(row) : null;
    },

    async findByExternalId(platform, externalId) {
      const row = await db
        .selectFrom('comments')
        .selectAll()
        .where('platform', '=', platform)
        .where('platform_comment_id', '=', externalId)
        .where('deleted_at', 'is', null)
        .executeTakeFirst();
      return row ? toCommentRecord(row) : null;
    },

    async listCommentsForPost(
      postId: string,
      opts: ListCommentsForPostOptions,
    ) {
      const rows = await db
        .selectFrom('comments')
        .selectAll()
        .where('post_id', '=', postId)
        .where('deleted_at', 'is', null)
        .where((eb) =>
          eb.or([
            eb('reply_status', 'is', null),
            eb('reply_status', '=', ReplyStatus.Posted),
          ]),
        )
        .orderBy('platform_created_at', (ob) => ob.asc().nullsLast())
        .orderBy('id')
        .limit(opts.limit)
        .offset(opts.offset)
        .execute();
      return rows.map(toCommentRecord);
    },

    async upsertPlatformComment(input: UpsertPlatformCommentInput) {
      const row = await db
        .insertInto('comments')
        .values({
          post_id: input.postId,
          account_id: input.accountId,
          platform: input.platform,
          author_name: input.authorName,
          text: input.text,
          metadata: input.metadata,
          platform_comment_id: input.externalId,
          platform_created_at: input.platformCreatedAt,
          origin: CommentOrigin.Platform,
        })
        .onConflict((oc) =>
          oc.columns(['platform', 'platform_comment_id']).doUpdateSet((eb) => ({
            author_name: eb.ref('excluded.author_name'),
            text: eb.ref('excluded.text'),
            metadata: eb.ref('excluded.metadata'),
            platform_created_at: eb.ref('excluded.platform_created_at'),
            deleted_at: null,
          })),
        )
        .returningAll()
        .executeTakeFirst();
      if (!row) {
        throw new Error('upsertPlatformComment: insert returned no row');
      }
      return toCommentRecord(row);
    },

    async setParentCommentId(id, parentCommentId) {
      await db
        .updateTable('comments')
        .set({ parent_comment_id: parentCommentId })
        .where('id', '=', id)
        .execute();
    },

    async softDeleteMissingComments(postId, seenExternalIds) {
      await db
        .updateTable('comments')
        .set({ deleted_at: sql`now()` })
        .where('post_id', '=', postId)
        .where('origin', '=', CommentOrigin.Platform)
        .where('deleted_at', 'is', null)
        .where(
          sql<boolean>`not (platform_comment_id = any(${seenExternalIds}::text[]))`,
        )
        .execute();
    },

    async findRecentReply(input: FindRecentReplyInput) {
      const row = await db
        .selectFrom('comments')
        .selectAll()
        .where('origin', '=', CommentOrigin.Reply)
        .where('account_id', '=', input.accountId)
        .where('parent_comment_id', '=', input.parentCommentId)
        .where('text', '=', input.text)
        .where('reply_status', 'in', [ReplyStatus.Pending, ReplyStatus.Posted])
        .where('created_at', '>=', input.since)
        .where('deleted_at', 'is', null)
        .orderBy('created_at', 'desc')
        .limit(1)
        .executeTakeFirst();
      return row ? toCommentRecord(row) : null;
    },

    async insertPendingReply(input: InsertPendingReplyInput) {
      const row = await db
        .insertInto('comments')
        .values({
          post_id: input.postId,
          account_id: input.accountId,
          platform: input.platform,
          parent_comment_id: input.parentCommentId,
          author_name: '',
          text: input.text,
          origin: CommentOrigin.Reply,
          reply_status: ReplyStatus.Pending,
        })
        .returningAll()
        .executeTakeFirst();
      if (!row) {
        throw new Error('insertPendingReply: insert returned no row');
      }
      return toCommentRecord(row);
    },

    async markReplyPosted(id: string, input: MarkReplyPostedInput) {
      const row = await db
        .updateTable('comments')
        .set({
          reply_status: ReplyStatus.Posted,
          platform_comment_id: input.externalId,
          platform_created_at: input.platformCreatedAt,
          author_name: input.authorName,
          metadata: input.metadata,
        })
        .where('id', '=', id)
        .returningAll()
        .executeTakeFirst();
      if (!row) {
        throw new Error(`markReplyPosted: no comment with id "${id}"`);
      }
      return toCommentRecord(row);
    },

    async markReplyFailed(id: string) {
      await db
        .updateTable('comments')
        .set({ reply_status: ReplyStatus.Failed })
        .where('id', '=', id)
        .execute();
    },
  };
}
