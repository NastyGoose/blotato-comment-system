---
id: TASK-6
title: Expose the REST API (Fastify routes, validation, errors)
status: backlog
priority: high
depends_on: [TASK-5]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Expose the comment service over a REST API that reads like a natural extension of Blotato's existing `/v2`
surface. Design the endpoints, request/response schemas, validation, auth, and error mapping; implement
them in Fastify.

## Acceptance criteria

- Endpoints (mirror Blotato conventions — `/v2` prefix, `blotato-api-key` auth, nested resources):
  - `GET  /v2/posts/:postId/comments` — list comments for a published post (paginated, ordered).
  - `POST /v2/comments/:commentId/replies` — reply to a comment.
  - (Consider `GET /v2/comments/:commentId/replies` for a thread.)
- Request validation via schema (Fastify JSON schema or zod) with typed handlers.
- Consistent error envelope + status codes: `401` (missing/invalid key), `404` (unknown post/comment),
  `422` (validation), `409` (idempotency conflict), `502`/`503` (upstream platform error / rate limit).
- API documented in `docs/api.md` with example requests/responses per endpoint.
- Integration test hitting the routes with the fake adapter wired in.

## Notes / pointers

- Keep controllers thin — parse/validate → call the TASK-5 service → serialize. No domain logic in routes.
- Pagination style consistent with a cursor or `limit`/`offset`; state which and why in `docs/api.md`.
