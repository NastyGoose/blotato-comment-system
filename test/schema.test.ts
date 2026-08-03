import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { PGlite } from '@electric-sql/pglite';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';

/**
 * Schema-contract tests for migrations/0001_init.sql.
 *
 * Runs the real migration against an embedded (in-process, no network, no
 * external service) Postgres engine — this proves the actual DDL, not a
 * hand-rolled approximation of it. Per the `testing` skill's "no live DB
 * required for unit tier" rule, this intentionally avoids a real standalone
 * Postgres server: PGlite is a WASM-embedded Postgres that starts and tears
 * down in-process per test, same as an in-memory fixture would.
 */

const migrationPath = fileURLToPath(
  new URL('../migrations/0001_init.sql', import.meta.url),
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

interface Seeded {
  accountId: string;
  postId: string;
}

let seedCounter = 0;

async function seedAccountAndPost(
  db: PGlite,
  platform = 'instagram',
): Promise<Seeded> {
  const suffix = ++seedCounter;
  const tenantId = '11111111-1111-1111-1111-111111111111';
  const accountResult = await db.query<{ id: string }>(
    `insert into social_accounts (tenant_id, platform, external_account_id)
     values ($1, $2, $3) returning id`,
    [tenantId, platform, `ext-account-${suffix}`],
  );
  const accountId = accountResult.rows[0]?.id;
  if (!accountId) throw new Error('account seed failed');

  const postResult = await db.query<{ id: string }>(
    `insert into posts (account_id, platform, platform_post_id)
     values ($1, $2, $3) returning id`,
    [accountId, platform, `ext-post-${suffix}`],
  );
  const postId = postResult.rows[0]?.id;
  if (!postId) throw new Error('post seed failed');

  return { accountId, postId };
}

async function insertComment(
  db: PGlite,
  seed: Seeded,
  overrides: {
    platformCommentId?: string | null;
    parentCommentId?: string | null;
    platformCreatedAt?: string;
    authorName?: string;
    text?: string;
    platform?: string;
  } = {},
): Promise<string> {
  const result = await db.query<{ id: string }>(
    `insert into comments
       (post_id, account_id, platform, platform_comment_id, parent_comment_id,
        author_name, text, platform_created_at)
     values ($1, $2, $3, $4, $5, $6, $7, $8)
     returning id`,
    [
      seed.postId,
      seed.accountId,
      overrides.platform ?? 'instagram',
      overrides.platformCommentId ?? null,
      overrides.parentCommentId ?? null,
      overrides.authorName ?? 'author',
      overrides.text ?? 'text',
      overrides.platformCreatedAt ?? new Date().toISOString(),
    ],
  );
  const id = result.rows[0]?.id;
  if (!id) throw new Error('comment insert failed');
  return id;
}

describe('unique (platform, platform_comment_id) — sync idempotency', () => {
  it('should reject a duplicate platform_comment_id for the same platform', async () => {
    const seed = await seedAccountAndPost(db);
    await insertComment(db, seed, { platformCommentId: 'native-1' });

    await expect(
      insertComment(db, seed, { platformCommentId: 'native-1' }),
    ).rejects.toThrow(/unique/i);
  });

  it('should allow the same platform_comment_id value on a different platform', async () => {
    const igSeed = await seedAccountAndPost(db, 'instagram');
    const ytSeed = await seedAccountAndPost(db, 'youtube');
    await insertComment(db, igSeed, { platformCommentId: 'native-shared' });

    await expect(
      insertComment(db, ytSeed, {
        platformCommentId: 'native-shared',
        platform: 'youtube',
      }),
    ).resolves.toEqual(expect.any(String));
  });

  it('should allow multiple null platform_comment_id rows (pending replies) without colliding', async () => {
    const seed = await seedAccountAndPost(db);
    await insertComment(db, seed, { platformCommentId: null });

    await expect(
      insertComment(db, seed, { platformCommentId: null }),
    ).resolves.toEqual(expect.any(String));
  });
});

describe('comments-by-post — hot read ordering', () => {
  it('should return comments for a post ordered by platform_created_at ascending', async () => {
    const seed = await seedAccountAndPost(db);
    const first = await insertComment(db, seed, {
      platformCommentId: 'c1',
      platformCreatedAt: '2026-01-01T00:00:00Z',
    });
    const third = await insertComment(db, seed, {
      platformCommentId: 'c3',
      platformCreatedAt: '2026-01-03T00:00:00Z',
    });
    const second = await insertComment(db, seed, {
      platformCommentId: 'c2',
      platformCreatedAt: '2026-01-02T00:00:00Z',
    });

    const result = await db.query<{ id: string }>(
      `select id from comments where post_id = $1
       order by platform_created_at, id`,
      [seed.postId],
    );

    expect(result.rows.map((row) => row.id)).toEqual([first, second, third]);
  });

  it('should not return comments belonging to a different post', async () => {
    const seedA = await seedAccountAndPost(db);
    const seedB = await seedAccountAndPost(db);
    await insertComment(db, seedA, { platformCommentId: 'a1' });
    await insertComment(db, seedB, { platformCommentId: 'b1' });

    const result = await db.query(
      'select id from comments where post_id = $1',
      [seedA.postId],
    );

    expect(result.rows).toHaveLength(1);
  });
});

describe('replies-by-parent — hot read ordering', () => {
  it('should return replies for a comment ordered by platform_created_at ascending', async () => {
    const seed = await seedAccountAndPost(db);
    const parent = await insertComment(db, seed, {
      platformCommentId: 'parent',
    });
    const replyB = await insertComment(db, seed, {
      platformCommentId: 'reply-b',
      parentCommentId: parent,
      platformCreatedAt: '2026-01-02T00:00:00Z',
    });
    const replyA = await insertComment(db, seed, {
      platformCommentId: 'reply-a',
      parentCommentId: parent,
      platformCreatedAt: '2026-01-01T00:00:00Z',
    });

    const result = await db.query<{ id: string }>(
      `select id from comments where parent_comment_id = $1
       order by platform_created_at, id`,
      [parent],
    );

    expect(result.rows.map((row) => row.id)).toEqual([replyA, replyB]);
  });

  it('should set parent_comment_id to null (not cascade-delete) when a parent row is removed', async () => {
    const seed = await seedAccountAndPost(db);
    const parent = await insertComment(db, seed, {
      platformCommentId: 'parent',
    });
    const reply = await insertComment(db, seed, {
      platformCommentId: 'reply',
      parentCommentId: parent,
    });

    await db.query('delete from comments where id = $1', [parent]);

    const result = await db.query<{ parent_comment_id: string | null }>(
      'select parent_comment_id from comments where id = $1',
      [reply],
    );

    expect(result.rows[0]?.parent_comment_id).toBeNull();
  });
});

describe('reply lifecycle — origin / reply_status invariant', () => {
  it('should reject a platform-origin comment that carries a reply_status', async () => {
    const seed = await seedAccountAndPost(db);

    await expect(
      db.query(
        `insert into comments
           (post_id, account_id, platform, platform_comment_id, author_name, text,
            platform_created_at, origin, reply_status)
         values ($1, $2, 'instagram', 'native-x', 'a', 't', now(), 'platform', 'posted')`,
        [seed.postId, seed.accountId],
      ),
    ).rejects.toThrow();
  });

  it('should reject a reply-origin comment with no reply_status', async () => {
    const seed = await seedAccountAndPost(db);

    await expect(
      db.query(
        `insert into comments
           (post_id, account_id, platform, author_name, text, origin)
         values ($1, $2, 'instagram', 'a', 't', 'reply')`,
        [seed.postId, seed.accountId],
      ),
    ).rejects.toThrow();
  });

  it('should accept a pending reply with a null platform_comment_id and no platform_created_at', async () => {
    const seed = await seedAccountAndPost(db);

    const result = await db.query<{ id: string }>(
      `insert into comments
         (post_id, account_id, platform, author_name, text, origin, reply_status)
       values ($1, $2, 'instagram', 'a', 't', 'reply', 'pending')
       returning id`,
      [seed.postId, seed.accountId],
    );

    expect(result.rows[0]?.id).toEqual(expect.any(String));
  });
});

describe('denormalized account_id / platform integrity', () => {
  it('should reject a comment whose account_id does not belong to its post', async () => {
    const seedA = await seedAccountAndPost(db);
    const seedB = await seedAccountAndPost(db);

    await expect(
      db.query(
        `insert into comments
           (post_id, account_id, platform, author_name, text, origin, reply_status)
         values ($1, $2, 'instagram', 'a', 't', 'reply', 'pending')`,
        [seedA.postId, seedB.accountId],
      ),
    ).rejects.toThrow();
  });

  it('should reject a comment whose platform does not match its post platform', async () => {
    const seed = await seedAccountAndPost(db, 'instagram');

    await expect(
      db.query(
        `insert into comments
           (post_id, account_id, platform, author_name, text, origin, reply_status)
         values ($1, $2, 'youtube', 'a', 't', 'reply', 'pending')`,
        [seed.postId, seed.accountId],
      ),
    ).rejects.toThrow();
  });
});
