import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { createPostgresCommentRepository } from './postgres-comment.repository.js';

/**
 * Light integration coverage for the real repository against PGlite (an
 * embedded, in-process Postgres — no network, no external service), mirroring
 * `test/schema.test.ts`'s approach. Secondary to the service's own fake-backed
 * unit tests (per TASK-5); this only proves the SQL itself is correct against
 * the real schema, not the service's branching logic.
 */

const migrationPath = fileURLToPath(
  new URL('../../migrations/0001_init.sql', import.meta.url),
);

let db: PGlite;

beforeEach(async () => {
  db = new PGlite();
  const migration = await readFile(migrationPath, 'utf8');
  await db.exec(migration);
});

afterEach(async () => {
  await db.close();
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
    const repository = createPostgresCommentRepository(db);

    const found = await repository.findPostForTenant(postId, tenantId);
    expect(found).toEqual({
      id: postId,
      accountId,
      platform: 'x',
      platformPostId: 'ext-post-1',
    });

    const wrongTenant = await repository.findPostForTenant(
      postId,
      '22222222-2222-2222-2222-222222222222',
    );
    expect(wrongTenant).toBeNull();
  });

  it('should upsert a platform comment idempotently on (platform, externalId)', async () => {
    const { accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(db);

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
    const repository = createPostgresCommentRepository(db);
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
    const repository = createPostgresCommentRepository(db);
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

  it('should resolve a native parent id via findByExternalId and set the surrogate parentCommentId', async () => {
    const { accountId, postId } = await seedAccountAndPost();
    const repository = createPostgresCommentRepository(db);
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

  describe('findCommentForTenant', () => {
    /**
     * Regression coverage for the join with `social_accounts` (`comments c
     * join social_accounts a`): both tables share `id`, `platform`,
     * `created_at`, and `deleted_at`, so a select list built from unqualified
     * column names is rejected by real Postgres as ambiguous (42702) even
     * though PGlite's schema round-trips fine either way — these tests exist
     * to run this exact query, not just to check its output shape.
     */
    it('should find a comment scoped to its tenant', async () => {
      const { tenantId, accountId, postId } = await seedAccountAndPost();
      const repository = createPostgresCommentRepository(db);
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
      const repository = createPostgresCommentRepository(db);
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
      const repository = createPostgresCommentRepository(db);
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
      const repository = createPostgresCommentRepository(db);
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
