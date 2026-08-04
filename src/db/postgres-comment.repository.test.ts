import { randomBytes } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';
import { Kysely, PGliteDialect } from 'kysely';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import type { Database } from './database.js';
import { createPostgresCommentRepository } from './postgres-comment.repository.js';

/** Integration coverage for the real repository against PGlite — proves the SQL against the real schema, not branching logic (covered by the service's fake-backed unit tests). */

const migrationPaths = [
  fileURLToPath(new URL('../../migrations/0001_init.sql', import.meta.url)),
  fileURLToPath(
    new URL('../../migrations/0002_posts_last_synced_at.sql', import.meta.url),
  ),
  fileURLToPath(
    new URL(
      '../../migrations/0003_reply_dedupe_index_drop_text.sql',
      import.meta.url,
    ),
  ),
];

let db: PGlite;
let kyselyDb: Kysely<Database>;

beforeEach(async () => {
  db = new PGlite();
  for (const migrationPath of migrationPaths) {
    const migration = await readFile(migrationPath, 'utf8');
    await db.exec(migration);
  }
  kyselyDb = new Kysely<Database>({
    dialect: new PGliteDialect({ pglite: db }),
  });
});

afterEach(async () => {
  await kyselyDb.destroy();
});

async function seedAccountAndPost() {
  const tenantId = '11111111-1111-1111-1111-111111111111';
  const accountResult = await db.query<{ id: string }>(
    `insert into social_accounts (tenant_id, platform, external_account_id)
     values ($1, 'x', 'ext-account-1') returning id`,
    [tenantId],
  );
  const accountId = accountResult.rows[0]?.id;
  if (!accountId) throw new Error('account seed failed');

  const postResult = await db.query<{ id: string }>(
    `insert into posts (account_id, platform, platform_post_id)
     values ($1, 'x', 'ext-post-1') returning id`,
    [accountId],
  );
  const postId = postResult.rows[0]?.id;
  if (!postId) throw new Error('post seed failed');

  return { tenantId, accountId, postId };
}

describe('createPostgresCommentRepository', () => {
  it('should resolve a post scoped to its tenant, and reject a different tenant', async () => {
    const { tenantId, accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(kyselyDb);

    const found = await repository.findPostForTenant(postId, tenantId);
    expect(found).toEqual({
      id: postId,
      accountId,
      platform: 'x',
      platformPostId: 'ext-post-1',
      lastSyncedAt: null,
    });

    const wrongTenant = await repository.findPostForTenant(
      postId,
      '22222222-2222-2222-2222-222222222222',
    );
    expect(wrongTenant).toBeNull();
  });

  it('should stamp and surface a post’s last-synced-at via markPostSynced', async () => {
    const { tenantId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(kyselyDb);

    await repository.markPostSynced(postId, '2026-01-01T00:05:00.000Z');

    const found = await repository.findPostForTenant(postId, tenantId);
    expect(new Date(found?.lastSyncedAt ?? '').toISOString()).toBe(
      '2026-01-01T00:05:00.000Z',
    );
  });

  it('should upsert a platform comment idempotently on (platform, externalId)', async () => {
    const { accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(kyselyDb);

    const first = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform: 'x',
      externalId: 'native-1',
      authorName: 'Alice',
      text: 'hello',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
      metadata: {},
    });
    const second = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform: 'x',
      externalId: 'native-1',
      authorName: 'Alice',
      text: 'hello (edited)',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
      metadata: {},
    });

    expect(second.id).toBe(first.id);
    expect(second.text).toBe('hello (edited)');

    const listed = await repository.listCommentsForPost(postId, {
      limit: 10,
      offset: 0,
    });
    expect(listed).toHaveLength(1);
  });

  it('should run the pending → posted reply lifecycle and support the dedupe lookup', async () => {
    const { accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(kyselyDb);
    const parent = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform: 'x',
      externalId: 'native-parent',
      authorName: 'Alice',
      text: 'root comment',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
      metadata: {},
    });

    const pending = await repository.insertPendingReply({
      postId,
      accountId,
      platform: 'x',
      parentCommentId: parent.id,
      text: 'thanks!',
    });
    expect(pending.replyStatus).toBe('pending');
    expect(pending.externalId).toBeNull();

    const posted = await repository.markReplyPosted(pending.id, {
      externalId: 'native-reply-1',
      authorName: 'connected-account',
      platformCreatedAt: '2026-01-01T00:05:00.000Z',
      metadata: {},
    });
    expect(posted.replyStatus).toBe('posted');
    expect(posted.externalId).toBe('native-reply-1');

    const recent = await repository.findRecentReply({
      accountId,
      parentCommentId: parent.id,
      text: 'thanks!',
      since: '2026-01-01T00:00:00.000Z',
    });
    expect(recent?.id).toBe(pending.id);
  });

  it('should exclude a failed reply from the dedupe lookup and from listCommentsForPost', async () => {
    const { accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(kyselyDb);
    const parent = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform: 'x',
      externalId: 'native-parent',
      authorName: 'Alice',
      text: 'root comment',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
      metadata: {},
    });
    const pending = await repository.insertPendingReply({
      postId,
      accountId,
      platform: 'x',
      parentCommentId: parent.id,
      text: 'failed reply',
    });
    await repository.markReplyFailed(pending.id);

    const recent = await repository.findRecentReply({
      accountId,
      parentCommentId: parent.id,
      text: 'failed reply',
      since: '2026-01-01T00:00:00.000Z',
    });
    expect(recent).toBeNull();

    const listed = await repository.listCommentsForPost(postId, {
      limit: 10,
      offset: 0,
    });
    expect(listed.some((c) => c.id === pending.id)).toBe(false);
  });

  it('should exclude a still-pending reply from listCommentsForPost', async () => {
    const { accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(kyselyDb);
    const parent = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform: 'x',
      externalId: 'native-parent',
      authorName: 'Alice',
      text: 'root comment',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
      metadata: {},
    });
    const pending = await repository.insertPendingReply({
      postId,
      accountId,
      platform: 'x',
      parentCommentId: parent.id,
      text: 'still posting',
    });

    const listed = await repository.listCommentsForPost(postId, {
      limit: 10,
      offset: 0,
    });
    expect(listed.some((c) => c.id === pending.id)).toBe(false);
    expect(listed.map((c) => c.id)).toEqual([parent.id]);
  });

  it('should resolve a native parent id via findByExternalId and set the surrogate parentCommentId', async () => {
    const { accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(kyselyDb);
    const parent = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform: 'x',
      externalId: 'native-parent',
      authorName: 'Alice',
      text: 'root comment',
      platformCreatedAt: '2026-01-01T00:00:00.000Z',
      metadata: {},
    });
    const child = await repository.upsertPlatformComment({
      postId,
      accountId,
      platform: 'x',
      externalId: 'native-child',
      authorName: 'Bob',
      text: 'reply comment',
      platformCreatedAt: '2026-01-01T00:05:00.000Z',
      metadata: {},
    });

    const resolvedParent = await repository.findByExternalId(
      'x',
      'native-parent',
    );
    expect(resolvedParent?.id).toBe(parent.id);

    await repository.setParentCommentId(child.id, parent.id);
    const listed = await repository.listCommentsForPost(postId, {
      limit: 10,
      offset: 0,
    });
    const updatedChild = listed.find((c) => c.id === child.id);
    expect(updatedChild?.parentCommentId).toBe(parent.id);
  });

  describe('softDeleteMissingComments', () => {
    it('should soft-delete a platform comment whose externalId is absent from the seen batch', async () => {
      const { accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-1',
        authorName: 'Alice',
        text: 'stays',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });
      const gone = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-2',
        authorName: 'Bob',
        text: 'removed upstream',
        platformCreatedAt: '2026-01-01T00:01:00.000Z',
        metadata: {},
      });

      await repository.softDeleteMissingComments(postId, ['native-1']);

      const { rows } = await db.query<{ deleted_at: string | null }>(
        'select deleted_at from comments where id = $1',
        [gone.id],
      );
      expect(rows[0]?.deleted_at).not.toBeNull();

      const listed = await repository.listCommentsForPost(postId, {
        limit: 10,
        offset: 0,
      });
      expect(listed.map((c) => c.id)).toEqual([
        (await repository.findByExternalId('x', 'native-1'))?.id,
      ]);
    });

    it('should never soft-delete a reply-origin row even when its externalId is absent from the seen batch', async () => {
      const { accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const parent = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-parent',
        authorName: 'Alice',
        text: 'root comment',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });
      const pending = await repository.insertPendingReply({
        postId,
        accountId,
        platform: 'x',
        parentCommentId: parent.id,
        text: 'thanks!',
      });
      const reply = await repository.markReplyPosted(pending.id, {
        externalId: 'native-reply-1',
        authorName: 'connected-account',
        platformCreatedAt: '2026-01-01T00:05:00.000Z',
        metadata: {},
      });

      // Sync only re-confirms the parent; the reply is never independently "seen" by the adapter's fetch.
      await repository.softDeleteMissingComments(postId, ['native-parent']);

      const { rows } = await db.query<{ deleted_at: string | null }>(
        'select deleted_at from comments where id = $1',
        [reply.id],
      );
      expect(rows[0]?.deleted_at).toBeNull();

      const listed = await repository.listCommentsForPost(postId, {
        limit: 10,
        offset: 0,
      });
      expect(listed.some((c) => c.id === reply.id)).toBe(true);
    });

    it('should un-delete a comment that reappears in a later sync after being soft-deleted', async () => {
      const { accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const comment = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-1',
        authorName: 'Alice',
        text: 'hello',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });

      await repository.softDeleteMissingComments(postId, []);
      const deleted = await db.query<{ deleted_at: string | null }>(
        'select deleted_at from comments where id = $1',
        [comment.id],
      );
      expect(deleted.rows[0]?.deleted_at).not.toBeNull();

      const reappeared = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-1',
        authorName: 'Alice',
        text: 'hello again',
        platformCreatedAt: '2026-01-02T00:00:00.000Z',
        metadata: {},
      });
      expect(reappeared.id).toBe(comment.id);
      expect(reappeared.deletedAt).toBeNull();

      const listed = await repository.listCommentsForPost(postId, {
        limit: 10,
        offset: 0,
      });
      expect(listed.some((c) => c.id === comment.id)).toBe(true);
    });
  });

  describe('findRecentReply', () => {
    it('should insert and dedupe-match a reply with several KB of random incompressible text', async () => {
      // Regression for idx_comments_reply_dedupe once including `text` in its key: a btree index entry
      // caps at ~2704 bytes, so any reply text past that (base64-random, not a repeated/compressible
      // character) made the INSERT fail outright with "index row size ... exceeds btree version 4
      // maximum 2704" (migrations/0003_reply_dedupe_index_drop_text.sql).
      const { accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const parent = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-parent',
        authorName: 'Alice',
        text: 'root comment',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });
      const longText = randomBytes(5000).toString('base64');

      const pending = await repository.insertPendingReply({
        postId,
        accountId,
        platform: 'x',
        parentCommentId: parent.id,
        text: longText,
      });
      expect(pending.text).toBe(longText);

      const matched = await repository.findRecentReply({
        accountId,
        parentCommentId: parent.id,
        text: longText,
        since: '2026-01-01T00:00:00.000Z',
      });
      expect(matched?.id).toBe(pending.id);

      const mismatched = await repository.findRecentReply({
        accountId,
        parentCommentId: parent.id,
        text: `${longText}x`,
        since: '2026-01-01T00:00:00.000Z',
      });
      expect(mismatched).toBeNull();
    });

    it('should exclude a soft-deleted reply from the dedupe lookup', async () => {
      const { accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const parent = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-parent',
        authorName: 'Alice',
        text: 'root comment',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });
      const pending = await repository.insertPendingReply({
        postId,
        accountId,
        platform: 'x',
        parentCommentId: parent.id,
        text: 'thanks!',
      });
      await repository.markReplyPosted(pending.id, {
        externalId: 'native-reply-1',
        authorName: 'connected-account',
        platformCreatedAt: '2026-01-01T00:05:00.000Z',
        metadata: {},
      });
      await db.query('update comments set deleted_at = now() where id = $1', [
        pending.id,
      ]);

      const recent = await repository.findRecentReply({
        accountId,
        parentCommentId: parent.id,
        text: 'thanks!',
        since: '2026-01-01T00:00:00.000Z',
      });
      expect(recent).toBeNull();
    });
  });

  describe('findCommentForTenant', () => {
    /**
     * Regression coverage for the comments/social_accounts join: an unqualified select list is
     * ambiguous (42702) on real Postgres, though PGlite round-trips it fine either way.
     */
    it('should find a comment scoped to its tenant', async () => {
      const { tenantId, accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const comment = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-1',
        authorName: 'Alice',
        text: 'hello',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });

      const found = await repository.findCommentForTenant(comment.id, tenantId);
      expect(found?.id).toBe(comment.id);
    });

    it('should return null for a comment scoped to a different tenant', async () => {
      const { accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const comment = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-1',
        authorName: 'Alice',
        text: 'hello',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });

      const found = await repository.findCommentForTenant(
        comment.id,
        '22222222-2222-2222-2222-222222222222',
      );
      expect(found).toBeNull();
    });

    it('should return null for a soft-deleted comment', async () => {
      const { tenantId, accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const comment = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-1',
        authorName: 'Alice',
        text: 'hello',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });
      await db.query('update comments set deleted_at = now() where id = $1', [
        comment.id,
      ]);

      const found = await repository.findCommentForTenant(comment.id, tenantId);
      expect(found).toBeNull();
    });

    it('should return null for a reply with reply_status = failed', async () => {
      const { tenantId, accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(kyselyDb);
      const parent = await repository.upsertPlatformComment({
        postId,
        accountId,
        platform: 'x',
        externalId: 'native-parent',
        authorName: 'Alice',
        text: 'root comment',
        platformCreatedAt: '2026-01-01T00:00:00.000Z',
        metadata: {},
      });
      const pending = await repository.insertPendingReply({
        postId,
        accountId,
        platform: 'x',
        parentCommentId: parent.id,
        text: 'failed reply',
      });
      await repository.markReplyFailed(pending.id);

      const found = await repository.findCommentForTenant(pending.id, tenantId);
      expect(found).toBeNull();
    });
  });
});
