---
id: TASK-24
title: Move shared types/interfaces into a dedicated, reusable layer
status: done
priority: medium
depends_on: [TASK-22, TASK-23]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

Types and interfaces are currently defined next to where they're first used rather than in a consistent,
reusable location: `src/domain/types.ts` holds `Platform`/`Comment`, but `CommentRecord`/`PostRecord`/every
repository input type live in `src/db/comment.repository.ts`; `AdapterComment`/`PlatformAdapter`/
`AdapterOperation` live in `src/platforms/adapter.ts`; `GetCommentsForPostOptions`/`ReplyToCommentOptions`/
`CommentServiceDeps`/`CommentService` live in `src/services/comment.service.ts`; route-local shapes live in
`src/routes/comments.route.ts`. Human-requested: consolidate what's genuinely shared for reuse.

## Acceptance criteria

- Audit every `interface`/`type` export across `src/` and sort each into one of two buckets:
  - **Genuinely cross-layer/shared** (used by more than one of: domain, adapters, repository, service,
    routes) — e.g. `Comment`, `Platform`, `CommentRecord`, `PostRecord` — these move to a dedicated shared
    location.
  - **Genuinely local to one file/layer** — e.g. `ListCommentsParams`/`ListCommentsQuery` in the route file
    (Fastify-request-shape-specific, not consumed anywhere else), or a repository's own input-object types
    that only that repository's methods construct. These **stay where they are** — don't move something
    just to hit a "one types file" target; a local type moved into a shared file for no reuse benefit is a
    regression (an unnecessary indirection), not an improvement. State your bucket decision per type in
    your report, not just the end result.
- Land the shared bucket in a clear, layered location — e.g. expand `src/domain/` (already the home for
  `Comment`/`Platform`) to be the actual canonical home for every cross-layer type, or a new `src/types/` —
  your call, but be consistent and explain the choice. Whichever you pick, ports (`PlatformAdapter`,
  `CommentRepository`) can still live next to their own implementations if that's the more natural home —
  the ask is ending scattered *duplication/inconsistency*, not necessarily collapsing every interface into
  one giant file regardless of cohesion.
- Every import site updated to the new locations — no dead re-export shims left behind "for compatibility"
  (this is a solo-authored take-home repo with one consumer of its own internals; a stale compatibility
  shim is real debt with zero payoff here).
- Reconcile with TASK-23's query-builder `Database` type shape: if that task introduced its own
  column-type description, make sure it's derived from (or kept manifestly consistent with) this task's
  consolidated domain types, not a third parallel definition.
- No behavior change — the local gate proves it: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`
  green before and after, identical test count. `pnpm test:e2e` still passes too.

## Notes / pointers

- Deliberately last of the four (TASK-21→22→23→24): consolidates the *final* state of everything the other
  three changed, so it isn't redone after each of them.
- This is purely a "where does this live" reorganization — no field renamed, no shape changed, unless
  TASK-22/23 already required that change (in which case this task just relocates the already-changed type,
  it doesn't re-change it).
- Per the new branch/PR convention, lands as its own `chore/TASK-24-*` branch and PR.

## Result

Expanded `src/domain/types.ts` as the shared-types home (not a new `src/types/`) — already canonical for
`Comment`/`Platform`, and the newly-shared types (`CommentRecord`, `PostRecord`, `CommentOrigin`,
`ReplyStatus`, `AdapterComment`) are all direct siblings/derivatives of `Comment`, one cohesive concept.
Moved: those five, each used by 2+ layers. Stayed local, each with a stated reason: repository method
input/option types and the `CommentRepository` port (db-layer-only); `AdapterOperation` and the
`PlatformAdapter` port (platforms-layer-only); service option/deps types and `CommentService` itself (routes
consuming it treated as the expected "one layer up" relationship, by symmetry with how the service already
consumes `CommentRepository`/`PlatformAdapter` as ports); route-local Fastify shapes; `Env`; the Kysely
`Database` interface; every test-fake's seeding/config shapes. `src/db/database.ts`'s
`CommentOrigin`/`ReplyStatus` import updated to the new location — no third parallel type definition. No
dead re-export shims anywhere (verified: no remaining imports of the moved types from their old location).

No new ADR — purely "where does this live," not a structural or behavioral decision (same call as TASK-20).
**Orchestrator independently verified both gates**: local gate green (102 tests, identical count) and
`pnpm test:e2e` green (4/4, real dockerized Postgres) — also grepped for stray old-location imports directly
rather than trusting the subagent's "no dead shims" claim.
