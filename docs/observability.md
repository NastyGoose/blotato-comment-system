# Observability

Structured logging for the comment system: request-level visibility plus logs at the operational decision
points the ADRs already flagged. Implemented in [`src/index.ts`](../src/index.ts) (Fastify/pino wiring, request
lifecycle hooks) and [`src/services/comment.service.ts`](../src/services/comment.service.ts) (the injected
`Logger`). This document covers what is logged, the redaction stance, the request-id mechanism, and what is
explicitly out of scope.

## Mechanism: Fastify's built-in pino, configured explicitly

`src/index.ts` no longer passes bare `logger: true`. It builds an explicit pino options object:

- **Level:** `process.env.LOG_LEVEL`, defaulting to `info`. Standard pino level names (`trace`, `debug`, `info`,
  `warn`, `error`, `fatal`).
- **Pretty-printing:** only when `process.env.NODE_ENV !== 'production'`, via a `pino-pretty` transport
  (colorized, human-readable timestamps). In production (or any environment where `NODE_ENV=production`), pino
  emits raw single-line JSON to stdout — no transport, no formatting cost.
- **Redaction:** see below.
- **Request id:** see below.

`disableRequestLogging: true` turns off Fastify's default terse access log so the app can own request start/end
logging itself (below) with a consistent shape and field names, rather than mixing Fastify's built-in format with
custom fields.

## Request id / correlation id

Every request gets an id that appears on every log line for that request and is echoed back to the client:

- `requestIdHeader: 'x-request-id'` — if the caller supplies an `x-request-id` header, Fastify uses that value as
  the request id (so an upstream caller's own correlation id is preserved end-to-end).
- `genReqId: () => randomUUID()` — otherwise a fresh UUID is generated per request (not Fastify's default
  incrementing counter, which is not globally unique and useless once logs are aggregated).
- An `onSend` hook sets the same id back on the response as the `x-request-id` header, so a client (or a human
  looking at network tab / curl -v) can pull matching log lines after the fact.
- Fastify attaches the request id to `request.log`'s bindings automatically, so it appears on *every* log line
  produced through `request.log` for that request — including the unhandled-error log in
  [`src/routes/error-response.ts`](../src/routes/error-response.ts) — with no extra plumbing per call site.

## Redaction

Pino's own `redact` option (fast-redact paths) is configured on the logger, not left to per-call-site discipline:

```
req.headers["blotato-api-key"]
request.headers["blotato-api-key"]
*.req.headers["blotato-api-key"]
*.headers["blotato-api-key"]
DATABASE_URL
env.DATABASE_URL
err.config.DATABASE_URL
```

Redacted paths are replaced with the literal string `[REDACTED]` rather than removed — so a scan for a missing
field doesn't misread "not present" for "value withheld." This is a logger-level guarantee: it applies uniformly
to every log line, including the 5xx/unhandled-error path (`error-response.ts`'s `request.log.error({ err:
error }, ...)`), so a thrown error that happens to carry request/header data in its shape still can't leak the
API key. `DATABASE_URL` is redacted defensively — nothing in this codebase currently logs the raw env object —
so that pattern stays safe if it ever does.

## What's logged, and where

Beyond the request-level lines, four decision points called out by the ADRs get a structured log each, emitted
via a small `Logger` interface (`info`/`warn`/`error`, each `(fields, msg)`) injected into `CommentServiceDeps` —
kept as the service's own minimal interface (not a pino/Fastify type import) so `comment.service.ts` stays
framework-agnostic per the project's layering rule. `src/index.ts` wires in the real `app.log`; a no-op default
means existing callers/tests that don't supply a logger are unaffected.

| Point | Where | Level | Fields |
| --- | --- | --- | --- |
| Request start | `src/index.ts` `onRequest` hook | `info` | `method`, `path` |
| Request end | `src/index.ts` `onResponse` hook | `info` | `method`, `path`, `statusCode`, `durationMs` |
| On-demand sync succeeded (ADR 0007) | `getCommentsForPost` | `info` | `postId`, `platform`, `synced` (count) |
| On-demand sync failed (ADR 0007) | `getCommentsForPost` | `error` | `postId`, `platform`, `err` |
| Reply posted (ADR 0003) | `replyToComment` | `info` | `commentId`, `parentCommentId`, `platform` |
| Reply failed (ADR 0003) | `replyToComment` | `error` | `commentId`, `parentCommentId`, `platform`, `err` |
| Idempotent dedupe hit (ADR 0008) | `replyToComment` | `info` | `commentId`, `parentCommentId`, `accountId`, `platform` |

`durationMs` comes from Fastify's own `reply.elapsedTime`, not a hand-rolled timer, so it matches whatever
Fastify itself considers the request's lifetime.

## Out of scope

Deliberately not built, consistent with "no deploy target yet" and the take-home's scope:

- **Log aggregation / shipping.** Logs are stdout JSON only — no Datadog, ELK, Loki, or similar sink wired up.
  Aggregation is an infra-layer concern for whatever actually deploys this.
- **Alerting.** No thresholds, no paging, no dashboards. A human or a future ops layer would read these logs
  directly or through whatever aggregator ingests stdout.
- **Distributed tracing.** No span propagation, no OpenTelemetry SDK, no trace/span ids — the request id here is
  a single-hop correlation id (this request's logs, in this process), not a trace across services. There is
  exactly one service in this system today, so a tracing system would add machinery with nothing to trace across
  yet.
- **Metrics.** No counters/histograms (e.g. request-rate, p99 latency) beyond what can be derived by grepping the
  structured request-end logs after the fact.

If this went past a take-home, the natural next steps are: ship stdout to whatever the deploy target's log
platform ingests (no code change needed — that's the point of JSON-to-stdout), add a trace id once a second
service exists, and derive metrics from the same structured fields already being logged rather than adding a
separate metrics pipeline up front.
