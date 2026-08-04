# ADR 0012 — Swagger UI/spec registered dev-only, not gated behind `blotato-api-key`

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-10 (Swagger/OpenAPI)

## Context

`@fastify/swagger` + `@fastify/swagger-ui` generate the OpenAPI spec and an interactive UI from the same
route schemas `comments.route.ts` already defines. The `blotato-api-key` preHandler hook, however, is
registered inside the encapsulated Fastify context `registerCommentRoutes` creates (`src/routes/comments.route.ts`
— `app.register(async (instance) => { instance.addHook('preHandler', ...) ... })`), not on the app instance
as a whole. Registering `/docs` outside that context (which is how `@fastify/swagger-ui` naturally attaches —
at the app root, not nested inside another plugin's encapsulation) means it would not inherit that auth check
for free.

## Decision

Register both the OpenAPI spec (`/docs/json`) and the Swagger UI (`/docs`) only when
`process.env.NODE_ENV !== 'production'` — the same `isProduction` flag ADR 0010's logging config already
introduced. No route-level auth was added to `/docs` itself; instead, the whole surface is absent in a
production build.

## Alternatives considered

- **Gate `/docs` behind the same `blotato-api-key` check.** Considered but not chosen for this pass: it would
  require either moving the auth preHandler to the app root (a larger structural change touching
  `comments.route.ts`'s existing encapsulation, out of scope for an additive task) or duplicating the
  timing-safe key-comparison logic onto a second, separate hook for the docs routes — both real options, but
  more invasive than the task's own "additive, don't restructure" scope called for. Left as a named
  candidate for a follow-up if Swagger needs to stay available in a production-like environment later.
- **Expose `/docs` unconditionally, in every environment.** Rejected outright: it would publish the full
  request/response schema and the complete error taxonomy to anyone who can reach the host, with no auth
  gate — a real information-disclosure surface for a take-home that otherwise takes auth seriously (the
  timing-safe api-key comparison in `comments.route.ts` already shows that intent).

## Consequences

- There is no live, browsable Swagger UI in a hypothetical production deployment — anyone needing the spec
  there would currently have to read `docs/api.md` or run the app locally in dev mode.
- If Swagger needs to stay available past dev, the auth-gating alternative above is the concrete next step —
  worth carrying into `docs/design-decisions.md`'s "what we'd do next" list (TASK-12's review is a good point
  to re-surface this).
- Verified: `src/routes/docs.route.test.ts` confirms `/docs`/`/docs/json` respond without the api-key header
  in the test environment (which runs unconditionally in test mode, matching dev's `isProduction === false`
  branch) — this is expected and intentional given the decision above, not a gap the test missed.
