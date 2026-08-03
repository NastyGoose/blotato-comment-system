import { timingSafeEqual } from 'node:crypto';
import type { FastifyInstance, FastifyRequest } from 'fastify';
import { UnauthorizedError } from '../domain/errors.js';
import type { Comment } from '../domain/types.js';
import {
  type CommentService,
  DEFAULT_LIMIT,
  DEFAULT_OFFSET,
} from '../services/comment.service.js';

const API_KEY_HEADER = 'blotato-api-key';

export interface CommentRoutesDeps {
  commentService: CommentService;
  /** The single `blotato-api-key` this deployment accepts (see `docs/api.md` "Auth"). */
  apiKey: string;
  /** The tenant this deployment's api key resolves to — see `docs/api.md` "Auth". */
  tenantId: string;
}

interface ListCommentsParams {
  postId: string;
}

interface ListCommentsQuery {
  limit?: number;
  offset?: number;
}

interface ReplyParams {
  commentId: string;
}

interface ReplyBody {
  text: string;
}

const listCommentsSchema = {
  params: {
    type: 'object',
    required: ['postId'],
    properties: {
      postId: { type: 'string', minLength: 1 },
    },
  },
  querystring: {
    type: 'object',
    properties: {
      // Mirrors comment.service.ts's MAX_LIMIT; the service remains the authority.
      limit: { type: 'integer', minimum: 1, maximum: 100 },
      offset: { type: 'integer', minimum: 0 },
    },
  },
} as const;

const replySchema = {
  params: {
    type: 'object',
    required: ['commentId'],
    properties: {
      commentId: { type: 'string', minLength: 1 },
    },
  },
  body: {
    type: 'object',
    required: ['text'],
    additionalProperties: false,
    properties: {
      text: { type: 'string', minLength: 1 },
    },
  },
} as const;

function serializeComment(comment: Comment) {
  return {
    id: comment.id,
    postId: comment.postId,
    accountId: comment.accountId,
    platform: comment.platform,
    parentCommentId: comment.parentCommentId,
    authorName: comment.authorName,
    text: comment.text,
    createdAt: comment.createdAt,
    externalId: comment.externalId,
    metadata: comment.metadata,
  };
}

function isValidApiKey(
  provided: string | undefined,
  expected: string,
): boolean {
  if (!provided) return false;
  const providedBuffer = Buffer.from(provided);
  const expectedBuffer = Buffer.from(expected);
  if (providedBuffer.length !== expectedBuffer.length) return false;
  return timingSafeEqual(providedBuffer, expectedBuffer);
}

function requireApiKey(request: FastifyRequest, apiKey: string): void {
  const rawKey = request.headers[API_KEY_HEADER];
  const providedKey = typeof rawKey === 'string' ? rawKey : undefined;
  if (!isValidApiKey(providedKey, apiKey)) {
    throw new UnauthorizedError('missing or invalid blotato-api-key header');
  }
}

/**
 * Registers the comment endpoints on their own encapsulated Fastify context
 * so the `blotato-api-key` preHandler only ever applies to these routes, not
 * the whole app instance. Controllers stay thin: validate (Fastify JSON
 * schema) -> call the comment service -> serialize; every thrown error is
 * left to bubble to the app-wide handler in `error-response.ts`.
 */
export async function registerCommentRoutes(
  app: FastifyInstance,
  deps: CommentRoutesDeps,
): Promise<void> {
  await app.register(async (instance) => {
    instance.addHook('preHandler', async (request) => {
      requireApiKey(request, deps.apiKey);
    });

    instance.get<{
      Params: ListCommentsParams;
      Querystring: ListCommentsQuery;
    }>(
      '/v2/posts/:postId/comments',
      { schema: listCommentsSchema },
      async (request, reply) => {
        const { postId } = request.params;
        const { limit, offset } = request.query;

        const comments = await deps.commentService.getCommentsForPost(postId, {
          tenantId: deps.tenantId,
          ...(limit !== undefined ? { limit } : {}),
          ...(offset !== undefined ? { offset } : {}),
        });

        return reply.status(200).send({
          comments: comments.map(serializeComment),
          pagination: {
            limit: limit ?? DEFAULT_LIMIT,
            offset: offset ?? DEFAULT_OFFSET,
            count: comments.length,
          },
        });
      },
    );

    instance.post<{ Params: ReplyParams; Body: ReplyBody }>(
      '/v2/comments/:commentId/replies',
      { schema: replySchema },
      async (request, reply) => {
        const { commentId } = request.params;
        const { text } = request.body;

        const reply_ = await deps.commentService.replyToComment(
          commentId,
          text,
          { tenantId: deps.tenantId },
        );

        return reply.status(201).send({ reply: serializeComment(reply_) });
      },
    );
  });
}
