---
id: TASK-10
title: Add OpenAPI/Swagger documentation generated from the existing route schemas
status: done
priority: medium
depends_on: [TASK-6]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Generate an OpenAPI spec and interactive Swagger UI directly from the Fastify JSON schemas already defined in
`src/routes/comments.route.ts`, so the API is browsable/testable without reading `docs/api.md` by hand.
`docs/api.md` stays the authoritative, hand-written reference (reasoning, reconciliations, worked examples);
Swagger is a generated, always-in-sync companion, not a replacement.

## Acceptance criteria

- `@fastify/swagger` + `@fastify/swagger-ui` (or equivalent) wired into `src/index.ts`, generating the spec
  from the existing route schemas — no hand-maintained duplicate spec file that can drift from the real routes.
- Swagger UI served at a documented path (e.g. `/docs`) in dev; state explicitly whether it should stay
  exposed in a hypothetical production build or be dev-only, and why.
- The generated spec reflects both endpoints, the `blotato-api-key` auth header, and the documented status
  codes from `docs/api.md`'s error table — this likely needs a small addition to the route schemas (response
  schemas per status code), since only request schemas exist today; add those, don't change response
  *behavior*.
- `docs/api.md` cross-links to the live Swagger UI path, stating which is authoritative for narrative
  reasoning (still `docs/api.md`) vs. interactive/always-in-sync request shapes (Swagger).
- Local gate stays green; a route test confirms the docs/swagger endpoint responds.

## Notes / pointers

- Additive to TASK-6, not a redesign — don't change existing route handler behavior, only add the schema
  annotations needed for response documentation and register the swagger plugin.
- Zero hand-maintained spec to keep in sync is the point — if the addition requires manually duplicating
  anything the route schemas already express, that's a sign to fix the schema instead.

## Result

`@fastify/swagger` + `@fastify/swagger-ui` registered in `src/index.ts` (additive to TASK-9's logging wiring,
verified via diff — untouched), serving the UI at `/docs` and the raw spec at `/docs/json`, **dev-only**
(gated on `NODE_ENV !== 'production'`) since `/docs` sits outside the `blotato-api-key` preHandler's
encapsulated context and would otherwise publish the schema/error taxonomy unauthenticated — recorded as ADR
0012. Response schemas (`commentResponseSchema`/`errorResponseSchema`) added to both routes in
`comments.route.ts` for every status code ADR 0009 already specifies; a security scheme documents the
`blotato-api-key` header requirement in the generated spec. `docs/api.md` cross-links the live UI, stating
`docs/api.md` stays authoritative for reasoning/examples while Swagger is the generated, always-current
request/response shape reference. 3 new tests (`docs.route.test.ts`). Gate green: `pnpm format && pnpm lint
&& pnpm typecheck && pnpm test` (82 tests passing across 10 files).
