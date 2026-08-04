import {
  type APIRequestContext,
  expect,
  request,
  test,
} from '@playwright/test';
import { requireEnv } from './shared.js';

/**
 * True end-to-end tier: real HTTP against the real Fastify server over real Postgres, not
 * `app.inject()`. Serial, one shared context: the reply/dedupe scenarios depend on a comment id the
 * list-comments scenario discovers via a real sync.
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
    // x.adapter.ts's stub fixtures two reply tweets under the seeded root tweet.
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
