import Fastify from 'fastify';
import { loadEnv } from './config/env.js';
import { createPool } from './db/pool.js';
import { createPostgresCommentRepository } from './db/postgres-comment.repository.js';
import { registerCommentRoutes } from './routes/comments.route.js';
import { registerErrorHandler } from './routes/error-response.js';
import { createCommentService } from './services/comment.service.js';

async function main(): Promise<void> {
  const env = loadEnv();
  const app = Fastify({ logger: true });

  registerErrorHandler(app);

  const pool = createPool(env.databaseUrl);
  const repository = createPostgresCommentRepository(pool);
  const commentService = createCommentService({ repository });

  await registerCommentRoutes(app, {
    commentService,
    apiKey: env.blotatoApiKey,
    tenantId: env.tenantId,
  });

  await app.listen({ port: env.port });
}

main().catch((error: unknown) => {
  console.error(error);
  process.exit(1);
});
