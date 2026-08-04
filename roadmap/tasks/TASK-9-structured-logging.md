---
id: TASK-9
title: Add a structured logging mechanism (request logs, correlation ids, redaction)
status: done
priority: medium
depends_on: [TASK-5, TASK-6]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Replace Fastify's bare `logger: true` default with a proper structured logging setup: request/response
logging with a correlation id, consistent log levels, redaction of secrets, and logging at the meaningful
failure/decision points the ADRs already flagged (on-demand sync, reply lifecycle transitions, idempotency
dedupe hits) — so there's real operational visibility before this goes further than a take-home.

## Acceptance criteria

- Structured (JSON) logs via Fastify's built-in pino, configured explicitly rather than left as bare
  `logger: true` — log level configurable via env, pretty-printed only in dev.
- A request-id / correlation-id on every request (Fastify's `requestIdHeader`/`genReqId`, or a generated
  uuid), present in every log line for that request and echoed back in a response header for client-side
  correlation.
- Redact the `blotato-api-key` header value and `DATABASE_URL` from any log output (pino redaction paths) —
  secrets must never be logged, including in an error/500 log line.
- A structured log at each of: request start/end (method, path, status, duration); the on-demand sync path
  (ADR 0007) succeeding/failing; a reply's adapter call succeeding/failing (ADR 0003's lifecycle
  transitions); and an idempotent-dedupe hit (ADR 0008) — not just the framework's default access log.
- No new external logging vendor (no Datadog/Sentry/etc. wiring) — stdout JSON logs only, consistent with
  "no deploy target yet."
- Document the approach (what's covered, what's explicitly out of scope — log aggregation, alerting,
  distributed tracing) in a short section of `docs/api.md` or a new `docs/observability.md` — your call.

## Notes / pointers

- Builds on TASK-5's service (the natural place to log sync/reply lifecycle events) and TASK-6's routes/error
  handler (the natural place for request-level + error logging).
- Keep the service layer framework-agnostic: inject a logger interface into `CommentServiceDeps` rather than
  importing Fastify's logger directly into `comment.service.ts` — matches the existing DI pattern (`repository`,
  `resolvePlatformAdapter`, `now` are all injected the same way).

## Result

Explicit pino config in `src/index.ts` (env-driven level, dev-only `pino-pretty`, `disableRequestLogging` +
custom `onRequest`/`onResponse` hooks, `randomUUID`-based request id honoring an inbound `x-request-id`,
redaction of the api-key header and `DATABASE_URL`). A minimal `Logger` interface injected into
`CommentServiceDeps` (defaulting to a no-op, so no existing test needed changes) with log calls at all three
ADR-cited points (on-demand sync, reply lifecycle, dedupe hits). Documented in full in the new
`docs/observability.md`. Recorded as ADR 0010. Ran in parallel with TASK-13 this wave on genuinely disjoint
files (confirmed via diff review — no collision). Gate green: `pnpm format && pnpm lint && pnpm typecheck &&
pnpm test` (79 tests passing).
