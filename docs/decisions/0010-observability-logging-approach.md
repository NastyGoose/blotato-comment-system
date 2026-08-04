# ADR 0010 — Observability: explicit pino config, redaction, request-id, and an injected `Logger` port

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-9 (structured logging)

## Context

The scaffold shipped with Fastify's bare `logger: true`, which gives an unconfigured pino instance: no
request-id strategy beyond Fastify's own non-unique incrementing counter, no redaction, and no visibility
into the domain-level decision points later ADRs already flagged as worth watching (on-demand sync
succeeding/failing, the reply `pending → posted | failed` transition, and idempotent-dedupe hits). None of
those app-level events were logged at all before this task.

## Decision

1. **Explicit pino config in `src/index.ts`**, not bare `logger: true`: level from `LOG_LEVEL` (default
   `info`), `pino-pretty` transport only when `NODE_ENV !== 'production'` (raw JSON otherwise, zero transport
   cost), and `disableRequestLogging: true` with the app's own `onRequest`/`onResponse` hooks replacing
   Fastify's terse default access log with a consistent field shape.
2. **Request id via `genReqId: () => randomUUID()`**, not Fastify's default counter (which resets per
   process and isn't globally unique once logs leave a single machine) — with `requestIdHeader: 'x-request-id'`
   honoring an inbound caller's own id first, and an `onSend` hook echoing it back as a response header.
3. **Pino's own `redact` option**, configured once on the logger (`blotato-api-key` header paths,
   `DATABASE_URL` paths), replacing matched values with `[REDACTED]` rather than stripping them — a
   logger-level guarantee that applies uniformly, including the unhandled-5xx log path, rather than
   per-call-site discipline that a future log call could forget.
4. **A minimal `Logger` interface** (`info`/`warn`/`error(fields, msg)`) injected into `CommentServiceDeps`,
   not a pino/Fastify type imported directly into `comment.service.ts` — `src/index.ts` wires in the real
   `app.log` (which satisfies the interface structurally); a no-op default keeps existing/未-supplying callers
   and tests unaffected. This preserves the existing layering rule (no Fastify import in the service) the
   same way `repository` and `resolvePlatformAdapter` are already injected rather than imported.

## Alternatives considered

- **Leave `logger: true` and add logging ad hoc at call sites.** Rejected: redaction and request-id strategy
  need to be logger-level guarantees, not something every future `console.log`/`app.log.info` call site has
  to remember correctly — a single misses-it call site would leak a secret.
- **Import Fastify's `FastifyBaseLogger` type directly into `comment.service.ts`.** Rejected: it would
  reintroduce exactly the "no Fastify import in the service" violation the architecture skill's layering rule
  forbids, for a dependency (logging) that has nothing to do with HTTP.
- **A distributed tracing / span-based approach** instead of a single-hop request id. Rejected as premature:
  there is exactly one service in this system — a trace propagates context *across* services, and there's
  nothing to propagate to yet (see `docs/observability.md` "Out of scope").

## Consequences

- Every log line for a request — including an unhandled-error log — carries the request id and passes
  through the same redaction, with no per-call-site risk of forgetting either.
- Adding a second service later is the natural point to revisit request-id-only correlation in favor of real
  distributed tracing; nothing here blocks that, but nothing here builds it prematurely either.
- Full mechanism, the exact redaction paths, and the four ADR-tied log points are documented in
  `docs/observability.md` — this ADR intentionally doesn't duplicate that table, only the decision and its
  rejected alternatives.
