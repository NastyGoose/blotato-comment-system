import { randomUUID } from 'node:crypto';
import fastifySwagger from '@fastify/swagger';
import fastifySwaggerUi from '@fastify/swagger-ui';
import Fastify from 'fastify';
import { loadEnv } from './config/env.js';
import { createPool } from './db/pool.js';
import { createPostgresCommentRepository } from './db/postgres-comment.repository.js';
import { registerCommentRoutes } from './routes/comments.route.js';
import { registerErrorHandler } from './routes/error-response.js';
import { createCommentService } from './services/comment.service.js';

const REQUEST_ID_HEADER = 'x-request-id';
const SWAGGER_UI_PATH = '/docs';

/**
 * Redact paths use fast-redact syntax (bracket notation for the hyphenated
 * header key). Covers the header under both the plain request log object and
 * anything nested under `req`/`request`/`err.request*` shapes a serializer
 * might produce, plus `DATABASE_URL` in case env is ever logged wholesale.
 */
const REDACT_PATHS = [
  'req.headers["blotato-api-key"]',
  'request.headers["blotato-api-key"]',
  '*.req.headers["blotato-api-key"]',
  '*.headers["blotato-api-key"]',
  'DATABASE_URL',
  'env.DATABASE_URL',
  'err.config.DATABASE_URL',
];

async function main(): Promise<void> {
  const env = loadEnv();
  const isProduction = process.env.NODE_ENV === 'production';
  const logLevel = process.env.LOG_LEVEL ?? 'info';

  const baseLoggerOptions = {
    level: logLevel,
    redact: {
      paths: REDACT_PATHS,
      censor: '[REDACTED]',
    },
  };
  // Pretty-printed only in dev — production stays raw stdout JSON (no aggregator wired, per scope).
  const loggerOptions = isProduction
    ? baseLoggerOptions
    : {
        ...baseLoggerOptions,
        transport: {
          target: 'pino-pretty',
          options: {
            colorize: true,
            translateTime: 'HH:MM:ss.l',
            ignore: 'pid,hostname',
          },
        },
      };

  const app = Fastify({
    logger: loggerOptions,
    disableRequestLogging: true,
    requestIdHeader: REQUEST_ID_HEADER,
    genReqId: () => randomUUID(),
  });

  registerErrorHandler(app);

  app.addHook('onRequest', async (request) => {
    request.log.info(
      { method: request.method, path: request.url },
      'request started',
    );
  });

  app.addHook('onResponse', async (request, reply) => {
    request.log.info(
      {
        method: request.method,
        path: request.url,
        statusCode: reply.statusCode,
        durationMs: reply.elapsedTime,
      },
      'request completed',
    );
  });

  app.addHook('onSend', async (request, reply, payload) => {
    reply.header(REQUEST_ID_HEADER, request.id);
    return payload;
  });

  /**
   * Dev-only: `/docs` and `/docs/json` aren't behind the `blotato-api-key`
   * preHandler (that hook is scoped to the encapsulated context in
   * `registerCommentRoutes`, not the whole app), so exposing the UI in
   * production would publish the full request/response schema and error
   * taxonomy to anyone who can reach the host. Registered before
   * `registerCommentRoutes` — `@fastify/swagger` only picks up schemas from
   * routes registered after it.
   */
  if (!isProduction) {
    await app.register(fastifySwagger, {
      openapi: {
        info: {
          title: 'Blotato Comment System API',
          description:
            'Generated from the Fastify route schemas in src/routes/comments.route.ts. docs/api.md is authoritative for reasoning, reconciliations, and worked examples; this spec is the generated, always-current reference for exact request/response JSON Schema shapes.',
          version: '0.1.0',
        },
        components: {
          securitySchemes: {
            apiKey: {
              type: 'apiKey',
              name: 'blotato-api-key',
              in: 'header',
            },
          },
        },
      },
    });

    await app.register(fastifySwaggerUi, {
      routePrefix: SWAGGER_UI_PATH,
    });
  }

  const pool = createPool(env.databaseUrl);
  const repository = createPostgresCommentRepository(pool);
  const commentService = createCommentService({ repository, logger: app.log });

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
