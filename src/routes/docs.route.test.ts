import fastifySwagger from '@fastify/swagger';
import fastifySwaggerUi from '@fastify/swagger-ui';
import Fastify, { type FastifyInstance } from 'fastify';
import { beforeEach, describe, expect, it } from 'vitest';
import { FakeCommentRepository } from '../db/fake-comment.repository.js';
import { FakePlatformAdapter } from '../platforms/adapters/fake.adapter.js';
import { createCommentService } from '../services/comment.service.js';
import { registerCommentRoutes } from './comments.route.js';
import { registerErrorHandler } from './error-response.js';

const TENANT = 'tenant-1';
const API_KEY = 'test-api-key';

/**
 * Mirrors `src/index.ts`'s registration order (swagger plugins before
 * `registerCommentRoutes`) since `@fastify/swagger` only picks up schemas
 * from routes registered after it.
 */
async function buildAppWithDocs(): Promise<FastifyInstance> {
  const app = Fastify();
  registerErrorHandler(app);

  await app.register(fastifySwagger, {
    openapi: {
      info: { title: 'Blotato Comment System API', version: '0.1.0' },
      components: {
        securitySchemes: {
          apiKey: { type: 'apiKey', name: 'blotato-api-key', in: 'header' },
        },
      },
    },
  });
  await app.register(fastifySwaggerUi, { routePrefix: '/docs' });

  const repository = new FakeCommentRepository();
  const adapter = new FakePlatformAdapter({ platform: 'x' });
  const commentService = createCommentService({
    repository,
    resolvePlatformAdapter: () => adapter,
  });

  await registerCommentRoutes(app, {
    commentService,
    apiKey: API_KEY,
    tenantId: TENANT,
  });

  return app;
}

describe('swagger docs endpoint', () => {
  let app: FastifyInstance;

  beforeEach(async () => {
    app = await buildAppWithDocs();
  });

  it('should serve the Swagger UI at /docs', async () => {
    const response = await app.inject({ method: 'GET', url: '/docs' });

    expect(response.statusCode).toBe(200);
    expect(response.headers['content-type']).toContain('text/html');
  });

  it('should serve the generated OpenAPI spec at /docs/json', async () => {
    const response = await app.inject({ method: 'GET', url: '/docs/json' });

    expect(response.statusCode).toBe(200);
    const spec = response.json();
    expect(spec.paths).toHaveProperty('/v2/posts/{postId}/comments');
    expect(spec.paths).toHaveProperty('/v2/comments/{commentId}/replies');
    expect(
      spec.paths['/v2/posts/{postId}/comments'].get.responses,
    ).toHaveProperty('404');
    expect(spec.components.securitySchemes.apiKey).toMatchObject({
      type: 'apiKey',
      name: 'blotato-api-key',
      in: 'header',
    });
  });

  it('should not require the blotato-api-key header for the docs endpoints', async () => {
    const response = await app.inject({ method: 'GET', url: '/docs/json' });

    expect(response.statusCode).toBe(200);
  });
});
