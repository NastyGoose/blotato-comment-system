import type {
  FastifyError,
  FastifyInstance,
  FastifyReply,
  FastifyRequest,
} from 'fastify';
import {
  NotFoundError,
  RateLimitedError,
  UnauthorizedError,
  UnsupportedOperationError,
  UpstreamPlatformError,
  ValidationError,
} from '../domain/errors.js';

type ErrorCode =
  | 'unauthorized'
  | 'not_found'
  | 'validation_error'
  | 'unsupported_operation'
  | 'rate_limited'
  | 'upstream_error'
  | 'internal_error';

interface MappedError {
  status: number;
  code: ErrorCode;
  message: string;
}

/**
 * `RateLimitedError` -> 503, `UpstreamPlatformError` -> 502 (see `docs/api.md` "Errors"). No `409` —
 * a deduped reply retry silently returns 200/201 (ADR 0008).
 */
function mapDomainError(error: Error): MappedError {
  if (error instanceof UnauthorizedError) {
    return { status: 401, code: 'unauthorized', message: error.message };
  }
  if (error instanceof NotFoundError) {
    return { status: 404, code: 'not_found', message: error.message };
  }
  if (error instanceof ValidationError) {
    return { status: 422, code: 'validation_error', message: error.message };
  }
  if (error instanceof UnsupportedOperationError) {
    return {
      status: 422,
      code: 'unsupported_operation',
      message: error.message,
    };
  }
  if (error instanceof RateLimitedError) {
    return { status: 503, code: 'rate_limited', message: error.message };
  }
  if (error instanceof UpstreamPlatformError) {
    return { status: 502, code: 'upstream_error', message: error.message };
  }
  return {
    status: 500,
    code: 'internal_error',
    message: 'internal server error',
  };
}

function isFastifySchemaValidationError(
  error: FastifyError | Error,
): error is FastifyError {
  return (
    'validation' in error && (error as FastifyError).validation !== undefined
  );
}

/**
 * Single place every route error funnels through — also catches a Fastify JSON-schema validation failure
 * and folds it into the same 422 envelope as a domain `ValidationError`.
 */
export function registerErrorHandler(app: FastifyInstance): void {
  app.setErrorHandler(
    (
      error: FastifyError | Error,
      request: FastifyRequest,
      reply: FastifyReply,
    ) => {
      if (isFastifySchemaValidationError(error)) {
        reply.status(422).send({
          error: { code: 'validation_error', message: error.message },
        });
        return;
      }

      const mapped = mapDomainError(error);
      if (mapped.status >= 500) {
        request.log.error({ err: error }, 'unhandled error');
      }
      reply.status(mapped.status).send({
        error: { code: mapped.code, message: mapped.message },
      });
    },
  );
}
