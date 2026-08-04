# API design

The REST surface for the comment system: retrieving comments for a published post and replying to a comment,
built to read like a natural extension of Blotato's real `/v2` API (see
[`docs/research/blotato-and-role.md`](research/blotato-and-role.md)). Implemented in
[`src/routes/comments.route.ts`](../src/routes/comments.route.ts) and wired up in [`src/index.ts`](../src/index.ts);
error mapping lives in [`src/routes/error-response.ts`](../src/routes/error-response.ts). Builds directly on the
positions already taken in [`docs/assumptions.md`](assumptions.md) and [`docs/schema.md`](schema.md) — this
document does not re-litigate those, only exposes them over HTTP.

**This doc vs. Swagger.** Running the server in dev also serves an interactive Swagger UI at **`/docs`**
(raw OpenAPI JSON at `/docs/json`), generated straight from the Fastify JSON schemas in `comments.route.ts` — no
hand-maintained spec file to drift from the real routes. Split of authority: **this document** is authoritative
for *reasoning* — the auth/tenancy model, the error-status rationale, worked request/response examples, and the
endpoint considered-but-not-built; **Swagger** is authoritative for the *exact*, always-current request/response
JSON Schema shapes (including the full per-status-code error envelopes), because it's generated from the same
schema objects Fastify validates and serializes against, so it can't drift the way hand-copied examples can.
`/docs` is dev-only — see the comment above its registration in `src/index.ts` for why (it isn't behind the
`blotato-api-key` preHandler, so it publishes the schema/error taxonomy to anyone who can reach the host).

## Conventions

- **Base path:** `/v2`, matching the real Blotato surface.
- **Auth:** header `blotato-api-key: <key>` on every request. Missing or wrong key → `401`.
- **Content type:** `application/json` in and out.
- **Resource shape:** responses nest the resource under a named key (`comments`, `reply`) rather than a generic
  `data` envelope, matching the nested-object style the real API uses for `POST /v2/posts`.
- **Pagination:** `limit`/`offset` query parameters, not a cursor. Chosen because `docs/assumptions.md` already
  puts cursor-based pagination out of scope for this pass ("offset is sufficient to prove out the read path
  here") — a stable keyset cursor is the natural upgrade once result sets get large enough for offset drift
  (rows inserted/deleted between pages) to matter, but that is a future extension, not a gap in this submission.
  Defaults: `limit=20`, `offset=0`; `limit` is capped at `100`.

## Auth / tenancy resolution (reconciling `opts.tenantId` with the assumptions doc)

The comment service (TASK-5) requires a `tenantId` on every call, but `docs/assumptions.md` ("Auth / tenancy")
deliberately puts *how* a `blotato-api-key` resolves to a tenant out of scope — it only assumes that resolution
exists somewhere in Blotato's real system and gates ownership.

**Resolution for this scope:** one deployment, one tenant. `Env`/`loadEnv` (`src/config/env.ts`) gains a required
`TENANT_ID` environment variable, exposed as `Env.tenantId` — "the one tenant this deployment's `blotato-api-key`
resolves to." The `blotato-api-key` preHandler hook in `comments.route.ts` only checks the key against the
configured value; the request's `tenantId` is then simply the deployment's configured `tenantId`, passed straight
through to the service. There is no multi-tenant lookup table and no second auth system here — building one would
be solving a problem the assumptions doc explicitly declined to redesign. If Blotato's real system later resolves
many tenants from many keys, that resolution slots in ahead of this preHandler (e.g. a key → tenant lookup
producing `request.tenantId`) without changing anything downstream of it.

## Endpoints

### `GET /v2/posts/:postId/comments`

Lists comments for a published post, ordered oldest-first (platform-chronological), paginated. Internally this
also runs an on-demand sync against the post's platform before reading (ADR 0007) — the caller only ever
observes a DB-backed, paginated read; sync is an implementation detail, not a param.

**Auth:** `blotato-api-key` header, required.

**Path params:**

| Name | Type | Description |
| --- | --- | --- |
| `postId` | string | Our internal post id (not the platform's native post id). |

**Query params:**

| Name | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `limit` | integer, 1–100 | no | `20` | Max comments to return. |
| `offset` | integer, ≥ 0 | no | `0` | Rows to skip, oldest-first. |

**Responses:**

| Status | When |
| --- | --- |
| `200` | Comments returned (possibly an empty list). |
| `401` | Missing or invalid `blotato-api-key`. |
| `404` | `postId` doesn't exist, or exists but belongs to a different tenant (see assumptions doc: same status either way). |
| `422` | `limit`/`offset` out of range or non-integer. |
| `502` | The platform's API errored during the on-demand sync (`UpstreamPlatformError`). |
| `503` | The platform rate-limited the on-demand sync (`RateLimitedError`). |

Example request:

```http
GET /v2/posts/post-123/comments?limit=2&offset=0 HTTP/1.1
blotato-api-key: dev-local-key
```

Example response (`200`):

```json
{
  "comments": [
    {
      "id": "comment-abc",
      "postId": "post-123",
      "accountId": "account-9",
      "platform": "x",
      "parentCommentId": null,
      "authorName": "Alice",
      "text": "Love this!",
      "createdAt": "2026-01-01T00:00:00.000Z",
      "externalId": "1234567890",
      "metadata": {}
    },
    {
      "id": "comment-def",
      "postId": "post-123",
      "accountId": "account-9",
      "platform": "x",
      "parentCommentId": "comment-abc",
      "authorName": "our-brand",
      "text": "Thank you!",
      "createdAt": "2026-01-01T00:05:00.000Z",
      "externalId": "1234567891",
      "metadata": {}
    }
  ],
  "pagination": { "limit": 2, "offset": 0, "count": 2 }
}
```

`pagination.count` is this page's row count, not a total — a total would need a separate `count(*)` query; out
of scope for the same reason cursor pagination is (see "Pagination" above).

### `POST /v2/comments/:commentId/replies`

Replies to an existing comment. Posts synchronously to the platform within the request (`docs/assumptions.md`
"Reply semantics") and returns the resulting comment.

**Auth:** `blotato-api-key` header, required.

**Path params:**

| Name | Type | Description |
| --- | --- | --- |
| `commentId` | string | Our internal id of the comment being replied to. |

**Request body:**

```json
{ "text": "string, non-empty" }
```

**Responses:**

| Status | When |
| --- | --- |
| `201` | Reply posted (or an identical retry deduped — see "Idempotency" below); the reply is returned either way. |
| `401` | Missing or invalid `blotato-api-key`. |
| `404` | `commentId` doesn't exist, or belongs to a different tenant. |
| `422` | Empty/whitespace-only `text`, the target comment has no confirmed platform id yet (still a pending reply), or the platform doesn't support replying to this comment (`UnsupportedOperationError`). |
| `502` | The platform's API rejected the reply (`UpstreamPlatformError`). |
| `503` | The platform rate-limited the reply (`RateLimitedError`). |

Example request:

```http
POST /v2/comments/comment-abc/replies HTTP/1.1
blotato-api-key: dev-local-key
Content-Type: application/json

{ "text": "Thanks for the kind words!" }
```

Example response (`201`):

```json
{
  "reply": {
    "id": "comment-xyz",
    "postId": "post-123",
    "accountId": "account-9",
    "platform": "x",
    "parentCommentId": "comment-abc",
    "authorName": "our-brand",
    "text": "Thanks for the kind words!",
    "createdAt": "2026-01-01T00:10:00.000Z",
    "externalId": "1234567892",
    "metadata": {}
  }
}
```

### `GET /v2/comments/:commentId/replies` — considered, not added

The task notes suggest this endpoint "for a thread." We did not add it: the comment service (TASK-5) exposes
exactly two operations, `getCommentsForPost` and `replyToComment` — there is no service method that answers
"replies to comment X" directly, only "comments for post Y." Building this endpoint properly would mean adding
new service/repository surface (resolve a comment's post, then filter its descendants by `parentCommentId`) —
that's new domain logic, not a thin route, and the task's own instructions are explicit that routes stay thin
and that TASK-1–5's already-`done` files shouldn't gain new business logic for this task. A route-level
composition that queried the fake/real repository directly to fake this would put domain logic in the route
layer, which is exactly what "keep controllers thin" rules out. A caller can already reconstruct a comment's
replies client-side from `GET /v2/posts/:postId/comments` by filtering on `parentCommentId`, so nothing is lost
functionally — just not exposed as its own endpoint in this pass.

## Errors

All errors share one envelope:

```json
{ "error": { "code": "not_found", "message": "no post with id \"post-999\"" } }
```

`code` is a stable machine-readable string; `message` is human-readable and not guaranteed stable across
releases. Every error funnels through one Fastify `setErrorHandler` (`src/routes/error-response.ts`) — no
per-route try/catch — so this mapping is enforced uniformly:

| Domain error | HTTP status | `code` |
| --- | --- | --- |
| `UnauthorizedError` | `401` | `unauthorized` |
| `NotFoundError` | `404` | `not_found` |
| `ValidationError` (ours, or a Fastify JSON-schema validation failure) | `422` | `validation_error` |
| `UnsupportedOperationError` | `422` | `unsupported_operation` |
| `RateLimitedError` | `503` | `rate_limited` |
| `UpstreamPlatformError` | `502` | `upstream_error` |
| anything unmapped | `500` | `internal_error` |

Two mappings the task's acceptance criteria left for us to decide, and how we resolved them:

- **`UnsupportedOperationError` → `422`, not `501`.** The request itself is well-formed and addressed at a real
  resource — it's the specific operation-on-this-platform combination that's impossible (e.g. YouTube can't
  accept a reply to a reply). That reads closer to "the request is semantically invalid for this resource" than
  "the server doesn't implement this route at all," which is what `501 Not Implemented` conventionally signals.
  We reserve `422` for exactly this: syntactically valid, semantically rejected.
- **`RateLimitedError` → `503`, `UpstreamPlatformError` → `502`.** `502 Bad Gateway` is "the upstream platform,
  acting as our origin for this data, returned something we couldn't honor" — a platform-side failure.
  `503 Service Unavailable` is reserved for the narrower, more actionable case of rate-limiting, since `503`
  conventionally pairs with `Retry-After` semantics a client can act on (retry later) in a way a generic `502`
  doesn't imply.

**Why there is no `409`.** The task's original acceptance criteria lists `409` for "idempotency conflict," but
TASK-5's actual reply-idempotency model (`docs/assumptions.md` "Reply semantics", ADR 0008) doesn't produce a
conflict: an identical retry within the dedupe window silently returns the **same `201` and the same reply
body** as the original call — indistinguishable from a first-time success. There is no natural place left for a
`409` in this design; inventing one (e.g. flagging "this was a dedupe hit" some other way) would mean surfacing
an internal implementation detail the assumptions doc deliberately chose not to expose. So: **`409` is not used
by this API.**

## Request validation

Fastify's built-in JSON-schema validation (ajv), not zod — this stack already ships Fastify's schema compiler at
zero extra dependency cost, and the validation surface here is small (path params, two query integers, one
string body field) with no cross-field or effectful validation that would justify zod's extra expressiveness.
Schemas live inline in `comments.route.ts` next to the routes they validate, and route handlers are typed via
Fastify's own `Params`/`Querystring`/`Body` generics. A schema failure (e.g. `limit=0`, an empty `text`) is
caught by the same app-wide error handler and folded into the same `422` envelope as a domain `ValidationError`
— a client cannot tell which layer rejected the request, and doesn't need to.
