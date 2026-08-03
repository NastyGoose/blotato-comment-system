import {
  type APIRequestContext,
  expect,
  request,
  test,
} from '@playwright/test';
import { requireEnv } from './shared.js';

/**
 * True end-to-end tier (see `docs/e2e-testing.md`): real HTTP against the
 * actual Fastify server, bound to a real port, over a real Postgres
 * connection — not `app.inject()`. `global-setup.ts` brings up the compose
 * Postgres (on a non-conflicting port), seeds a tenant/account/post, and
 * spawns the real `src/index.ts` process; env vars it populates
 * (`E2E_BASE_URL`, `E2E_API_KEY`, `E2E_POST_ID`) are read here rather than
 * hardcoded, since the bound port is only known after the app actually
 * starts.
 *
 * Serial + one shared `APIRequestContext`: the reply and dedupe scenarios
 * depend on a comment id the list-comments scenario discovers by actually
 * syncing the seeded post through the real (stubbed) `x` adapter — there is
 * deliberately no separate manual comment insert.
 */
test.describe.configure({ mode: 'serial' });

test.describe('comment system — real HTTP e2e', () => {
  let apiContext: APIRequestContext;
  let baseURL: string;
  let apiKey: string;
  let postId: string;
  let replyTargetCommentId: string;
  let firstReplyId: string;

  test.beforeAll(async () => {
    baseURL = requireEnv('E2E_BASE_URL');
    apiKey = requireEnv('E2E_API_KEY');
    postId = requireEnv('E2E_POST_ID');
    apiContext = await request.newContext({ baseURL });
  });

  test.afterAll(async () => {
    await apiContext.dispose();
  });

  test('should return 401 when blotato-api-key is missing', async () => {
    const res = await apiContext.get(`/v2/posts/${postId}/comments`);
    expect(res.status()).toBe(401);
    const body = await res.json();
    expect(body.error.code).toBe('unauthorized');
  });

  test('should list synced comments for the seeded post with the documented shape', async () => {
    const res = await apiContext.get(`/v2/posts/${postId}/comments`, {
      headers: { 'blotato-api-key': apiKey },
    });
    expect(res.status()).toBe(200);

    const body = await res.json();
    // The x adapter stub (src/platforms/adapters/x.adapter.ts) fixtures two
    // reply tweets under the seeded root tweet — this is what "real sync
    // through the real stack" actually produces, not a hand-inserted row.
    expect(body.comments).toHaveLength(2);
    expect(body.pagination).toEqual({
      limit: 20,
      offset: 0,
      count: 2,
    });

    const [first] = body.comments;
    expect(first).toMatchObject({
      postId,
      platform: 'x',
      authorName: 'Alice',
      text: 'This looks great!',
      parentCommentId: null,
    });
    replyTargetCommentId = first.id;
  });

  test('should reply to a comment and return 201 with the created reply', async () => {
    const res = await apiContext.post(
      `/v2/comments/${replyTargetCommentId}/replies`,
      {
        headers: { 'blotato-api-key': apiKey },
        data: { text: 'e2e reply — thanks for the kind words!' },
      },
    );
    expect(res.status()).toBe(201);

    const body = await res.json();
    expect(body.reply.parentCommentId).toBe(replyTargetCommentId);
    expect(body.reply.text).toBe('e2e reply — thanks for the kind words!');
    expect(typeof body.reply.externalId).toBe('string');
    expect(body.reply.externalId.length).toBeGreaterThan(0);
    firstReplyId = body.reply.id;
  });

  test('should dedupe an identical repeated reply within the window (ADR 0008) instead of posting again', async () => {
    const res = await apiContext.post(
      `/v2/comments/${replyTargetCommentId}/replies`,
      {
        headers: { 'blotato-api-key': apiKey },
        data: { text: 'e2e reply — thanks for the kind words!' },
      },
    );
    expect(res.status()).toBe(201);

    const body = await res.json();
    expect(body.reply.id).toBe(firstReplyId);
  });
});
