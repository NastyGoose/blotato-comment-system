import Fastify, { type FastifyInstance } from 'fastify';
import { beforeEach, describe, expect, it } from 'vitest';
import { FakeCommentRepository } from '../db/fake-comment.repository.js';
import { RateLimitedError, UpstreamPlatformError } from '../domain/errors.js';
import { FakePlatformAdapter } from '../platforms/adapters/fake.adapter.js';
import { createCommentService } from '../services/comment.service.js';
import { registerCommentRoutes } from './comments.route.js';
import { registerErrorHandler } from './error-response.js';

const TENANT = 'tenant-1';
const API_KEY = 'test-api-key';

async function buildRegisteredApp(
  adapter: FakePlatformAdapter,
): Promise<FastifyInstance> {
  const repository = new FakeCommentRepository();
  repository.seedAccount({ id: 'account-1', tenantId: TENANT, platform: 'x' });
  repository.seedPost({
    id: 'post-1',
    accountId: 'account-1',
    platform: 'x',
    platformPostId: 'ext-post-1',
  });
  repository.seedComment({
    id: 'comment-1',
    postId: 'post-1',
    accountId: 'account-1',
    platform: 'x',
    externalId: 'ext-comment-1',
    text: 'original comment',
    platformCreatedAt: '2026-01-01T00:00:00.000Z',
  });

  const commentService = createCommentService({
    repository,
    resolvePlatformAdapter: () => adapter,
  });

  const app = Fastify();
  registerErrorHandler(app);
  await registerCommentRoutes(app, {
    commentService,
    apiKey: API_KEY,
    tenantId: TENANT,
  });
  return app;
}

describe('comment routes', () => {
  let adapter: FakePlatformAdapter;
  let app: FastifyInstance;

  beforeEach(async () => {
    adapter = new FakePlatformAdapter({
      platform: 'x',
      commentsByPost: {
        'ext-post-1': [
          {
            accountId: 'account-1',
            platform: 'x',
            parentCommentId: null,
            authorName: 'Alice',
            text: 'nice post',
            createdAt: '2026-01-01T00:00:00.000Z',
            externalId: 'ext-comment-1',
            metadata: {},
          },
        ],
      },
    });
    app = await buildRegisteredApp(adapter);
  });

  describe('GET /v2/posts/:postId/comments', () => {
    it('should return comments for a published post', async () => {
      const response = await app.inject({
        method: 'GET',
        url: '/v2/posts/post-1/comments',
        headers: { 'blotato-api-key': API_KEY },
      });

      expect(response.statusCode).toBe(200);
      const body = response.json();
      expect(body.comments).toHaveLength(1);
      expect(body.comments[0]).toMatchObject({
        postId: 'post-1',
        text: 'nice post',
      });
      expect(body.pagination).toEqual({ limit: 20, offset: 0, count: 1 });
    });

    it('should return 401 when the api key header is missing', async () => {
      const response = await app.inject({
        method: 'GET',
        url: '/v2/posts/post-1/comments',
      });

      expect(response.statusCode).toBe(401);
      expect(response.json().error.code).toBe('unauthorized');
    });

    it('should return 401 when the api key header is wrong', async () => {
      const response = await app.inject({
        method: 'GET',
        url: '/v2/posts/post-1/comments',
        headers: { 'blotato-api-key': 'wrong-key' },
      });

      expect(response.statusCode).toBe(401);
    });

    it('should return 404 for an unknown post', async () => {
      const response = await app.inject({
        method: 'GET',
        url: '/v2/posts/no-such-post/comments',
        headers: { 'blotato-api-key': API_KEY },
      });

      expect(response.statusCode).toBe(404);
      expect(response.json().error.code).toBe('not_found');
    });

    it('should return 422 for an out-of-range limit', async () => {
      const response = await app.inject({
        method: 'GET',
        url: '/v2/posts/post-1/comments?limit=0',
        headers: { 'blotato-api-key': API_KEY },
      });

      expect(response.statusCode).toBe(422);
      expect(response.json().error.code).toBe('validation_error');
    });

    it('should return 502 when the upstream platform errors during sync', async () => {
      const failingAdapter = new FakePlatformAdapter({
        platform: 'x',
        getCommentsError: new UpstreamPlatformError('platform is down'),
      });
      const failingApp = await buildRegisteredApp(failingAdapter);

      const response = await failingApp.inject({
        method: 'GET',
        url: '/v2/posts/post-1/comments',
        headers: { 'blotato-api-key': API_KEY },
      });

      expect(response.statusCode).toBe(502);
      expect(response.json().error.code).toBe('upstream_error');
    });

    it('should return 503 when the upstream platform rate-limits the sync', async () => {
      const rateLimitedAdapter = new FakePlatformAdapter({
        platform: 'x',
        getCommentsError: new RateLimitedError('rate limited'),
      });
      const rateLimitedApp = await buildRegisteredApp(rateLimitedAdapter);

      const response = await rateLimitedApp.inject({
        method: 'GET',
        url: '/v2/posts/post-1/comments',
        headers: { 'blotato-api-key': API_KEY },
      });

      expect(response.statusCode).toBe(503);
      expect(response.json().error.code).toBe('rate_limited');
    });
  });

  describe('POST /v2/comments/:commentId/replies', () => {
    it('should post a reply and return it', async () => {
      const response = await app.inject({
        method: 'POST',
        url: '/v2/comments/comment-1/replies',
        headers: { 'blotato-api-key': API_KEY },
        payload: { text: 'thanks for the comment!' },
      });

      expect(response.statusCode).toBe(201);
      const body = response.json();
      expect(body.reply).toMatchObject({
        parentCommentId: 'comment-1',
        text: 'thanks for the comment!',
      });
    });

    it('should return 401 when the api key header is missing', async () => {
      const response = await app.inject({
        method: 'POST',
        url: '/v2/comments/comment-1/replies',
        payload: { text: 'hi' },
      });

      expect(response.statusCode).toBe(401);
    });

    it('should return 404 for an unknown comment', async () => {
      const response = await app.inject({
        method: 'POST',
        url: '/v2/comments/no-such-comment/replies',
        headers: { 'blotato-api-key': API_KEY },
        payload: { text: 'hi' },
      });

      expect(response.statusCode).toBe(404);
      expect(response.json().error.code).toBe('not_found');
    });

    it('should return 422 for empty reply text', async () => {
      const response = await app.inject({
        method: 'POST',
        url: '/v2/comments/comment-1/replies',
        headers: { 'blotato-api-key': API_KEY },
        payload: { text: '' },
      });

      expect(response.statusCode).toBe(422);
      expect(response.json().error.code).toBe('validation_error');
    });

    it('should return 422 when the platform does not support replying', async () => {
      const unsupportedAdapter = new FakePlatformAdapter({
        platform: 'x',
        capabilities: { replyToComment: false },
      });
      const unsupportedApp = await buildRegisteredApp(unsupportedAdapter);

      const response = await unsupportedApp.inject({
        method: 'POST',
        url: '/v2/comments/comment-1/replies',
        headers: { 'blotato-api-key': API_KEY },
        payload: { text: 'hi' },
      });

      expect(response.statusCode).toBe(422);
      expect(response.json().error.code).toBe('unsupported_operation');
    });

    it('should return 502 when the upstream platform rejects the reply', async () => {
      const failingAdapter = new FakePlatformAdapter({
        platform: 'x',
        replyToCommentError: new UpstreamPlatformError('platform rejected it'),
      });
      const failingApp = await buildRegisteredApp(failingAdapter);

      const response = await failingApp.inject({
        method: 'POST',
        url: '/v2/comments/comment-1/replies',
        headers: { 'blotato-api-key': API_KEY },
        payload: { text: 'hi' },
      });

      expect(response.statusCode).toBe(502);
      expect(response.json().error.code).toBe('upstream_error');
    });

    it('should return the same reply on an idempotent retry, not a 409', async () => {
      const first = await app.inject({
        method: 'POST',
        url: '/v2/comments/comment-1/replies',
        headers: { 'blotato-api-key': API_KEY },
        payload: { text: 'same text' },
      });
      const second = await app.inject({
        method: 'POST',
        url: '/v2/comments/comment-1/replies',
        headers: { 'blotato-api-key': API_KEY },
        payload: { text: 'same text' },
      });

      expect(first.statusCode).toBe(201);
      expect(second.statusCode).toBe(201);
      expect(second.json().reply.id).toBe(first.json().reply.id);
      expect(adapter.getPostedReplies()).toHaveLength(1);
    });
  });
});
