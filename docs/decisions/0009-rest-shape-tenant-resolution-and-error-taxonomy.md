# ADR 0009 — REST shape: single-tenant resolution, error status taxonomy, no 409, no replies-thread endpoint

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-6 (REST API)

## Context

TASK-6 had to close four gaps between the task file's original wording and what TASK-2–5 had already
committed to: (1) the comment service requires a `tenantId` per call, but no multi-tenant resolution system
exists in this scope; (2) the task file's acceptance criteria list a `409` for "idempotency conflict," but
ADR 0008's dedupe model produces no conflict at all; (3) `UnsupportedOperationError`, `RateLimitedError`, and
`UpstreamPlatformError` had no assigned HTTP status in the acceptance criteria; (4) the task's own notes
suggest an optional `GET /v2/comments/:commentId/replies` endpoint "for a thread." Full reasoning for all
four lives in `docs/api.md` ("Auth / tenancy resolution", "Errors", "considered, not added"); this ADR is the
short, cross-linked record for `docs/design-decisions.md` (TASK-7) to draw from.

## Decision

1. **Tenant resolution:** one deployment, one tenant. A new required `TENANT_ID` env var
   (`src/config/env.ts`) is the tenant every request under this deployment's `blotato-api-key` resolves to —
   no lookup table, no second auth system.
2. **No `409` anywhere in this API.** A deduped reply retry (ADR 0008) returns the same `201` and the same
   body as the original call — indistinguishable from a first success. Inventing a conflict signal would
   surface an internal implementation detail the assumptions doc deliberately keeps hidden.
3. **Error status mapping:** `UnsupportedOperationError → 422` (well-formed request, operation impossible on
   this platform — not "route doesn't exist," which `501` would imply); `RateLimitedError → 503` (pairs with
   actionable retry-later semantics); `UpstreamPlatformError → 502` (the platform, as our origin for this
   data, misbehaved). Enforced once, in a single Fastify `setErrorHandler` — never a per-route try/catch.
4. **`GET /v2/comments/:commentId/replies` — considered, not built.** The comment service exposes only
   `getCommentsForPost`/`replyToComment`; a "replies to X" endpoint needs new service/repository surface
   (resolve a comment → its post → filter descendants), which is domain logic, not a thin route. A client can
   already reconstruct a thread from `GET /v2/posts/:postId/comments` by filtering `parentCommentId`
   client-side.

## Alternatives considered

- **A multi-tenant lookup keyed by api key**, or a second auth layer. Rejected: `docs/assumptions.md`
  explicitly puts tenant resolution out of scope to redesign; building one here would solve a problem the
  brief never asked for and add a second, unrequested extensibility axis.
- **Inventing a dedupe-conflict signal** (a `409`, or a response field flagging "this was a repeat"). Rejected
  for the same reason as (2) above — it exposes internal state the design intentionally keeps invisible to
  the caller.
- **`501 Not Implemented` for `UnsupportedOperationError`.** Rejected: `501` conventionally means the server
  doesn't implement the route/method at all, which is false here — the route exists and works for other
  platforms; only this specific platform/operation/target combination is impossible.
- **Building the replies-thread endpoint anyway**, accepting new service/repository surface as part of TASK-6.
  Rejected: it would violate "keep controllers thin" and pull new domain logic into a task explicitly scoped
  to exposing the existing service, not extending it.

## Consequences

- Swapping in a real multi-tenant resolution later is additive: it slots in ahead of the `blotato-api-key`
  preHandler (producing a per-request `tenantId`) without changing anything downstream.
- A client that wants "replies to comment X" pays an extra client-side filter over the post's full comment
  list rather than a dedicated call — acceptable at this scope's data volumes, worth revisiting if a post's
  comment count grows large enough that this is wasteful (a candidate for TASK-7's "what we'd do next").
- Full endpoint-by-endpoint detail, request/response examples, and the complete status-code table are in
  `docs/api.md` — this ADR intentionally doesn't duplicate that, only the decisions and their rejected
  alternatives.
