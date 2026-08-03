---
name: architecture
description: Use when making a structural/design decision for the comment system — schema shape, the platform-adapter boundary, sync model, reply lifecycle, or layering. Routes to the decisions and records them as ADRs.
---

# Architecture — comment system for a multi-platform scheduling API

Use this when a decision changes the **shape** of the system, not just an implementation detail. The
goal Sabrina grades is **reasoning** (see root `CLAUDE.md`), so every structural choice here must end as a
recorded, defensible decision — not an unexplained line of code.

## The layers (keep these boundaries hard)

```
REST (Fastify routes)      ── parse · validate · auth · serialize · map errors
        │  domain types only, no platform/db leakage
Comment service (domain)   ── orchestration: resolve post→account→platform, order, paginate, reply lifecycle
        │                         (framework-agnostic — reusable from MCP / n8n later)
   ┌────┴─────┐
PlatformAdapter   Repository (Postgres)
(per platform)    (persistence, dedupe on native ids)
```

Rule: dependencies point **inward**. Routes know the service; the service knows adapters + repository;
adapters and repository know neither each other nor the routes. No Fastify import in the service, no SQL
in a route.

## The decisions that must be made deliberately

For each, pick a position, name the rejected alternative, and record it (see "Record it" below):

1. **Sync model — cache-in-DB vs. live passthrough.** Recommended: **ingest into our DB and serve from
   there**, with an explicit sync boundary in the adapter. Why: platform rate limits, offline
   queryability, stable pagination. Live passthrough couples every read to a third-party API's latency
   and quota. This is the single most consequential decision — justify it first.
2. **Platform-adapter boundary.** One narrow `PlatformAdapter` interface (`listComments`,
   `replyToComment`) returning **normalized domain types**; a registry resolves by platform id. Adding a
   platform = one adapter + one registration, zero changes inward. Express "operation unsupported on this
   platform" in the type, don't throw a generic error. **Do not** over-generalize to operations the
   take-home doesn't need (likes, edits, delete) — name what you deliberately left out.
3. **Normalization vs. fidelity.** Canonical `Comment` domain type for the shared fields; a typed
   `metadata jsonb` for platform-specific extras. Always keep the **native platform id** alongside our
   surrogate PK so sync is idempotent and we can call back to the platform.
4. **Reply lifecycle + idempotency.** A reply we create has states `pending → posted | failed`. A retried
   reply must not double-post — dedupe on a client idempotency key or a stable natural key.
5. **Threading model.** Flat vs. nested (self-referential `parent_comment_id`). Platforms differ (X
   threads vs. YouTube nested vs. IG); decide how deep we model and how we reconcile the differences.

## Method

1. Read the relevant source of truth first (never from memory): `docs/research/blotato-and-role.md` for
   API conventions, `docs/assumptions.md` for scope, the roadmap task file for the slice in hand.
2. Prefer the **smallest honest design** over a speculative one — the kit's WORKFLOW says call out
   overengineering instead of building it. A senior signal is what you *chose not to* abstract.
3. Diagrams as **Mermaid text**, never screenshots (matches the `docs` skill).
4. Match the decided stack (Fastify + TS + Postgres). No new framework/storage/transport without a
   recorded reason.

## Record it — ADR

A structural decision becomes an ADR under `docs/decisions/` (`NNNN-title.md`): context → decision →
alternatives considered → consequences. The consolidated narrative for the reviewer lives in
`docs/design-decisions.md` (TASK-7) — the ADRs are the granular log it summarizes. Task-local, non-structural
choices go in the task file's Notes section instead. Never encode a weakened invariant silently — record it.
