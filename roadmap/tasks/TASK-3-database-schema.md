---
id: TASK-3
title: Design the database schema (posts, accounts, comments, threading)
status: done
priority: high
depends_on: [TASK-2]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Design the Postgres schema that backs the comment system. This is a **shared-contract / TDD-worthy zone**
(per `.claude/orchestration/WORKFLOW.md` "Mandatory-TDD zones") — more than one layer trusts these shapes,
and threading/ordering is a "decides what a human is shown, and in what order" surface. Deliver as
`docs/schema.md` + a SQL migration under `migrations/`.

## Acceptance criteria

- Core tables: `platforms` (or an enum), `social_accounts`, `posts` (published posts), `comments`,
  and a `comment_replies` path (self-referential `parent_comment_id` for threading).
- Every platform-sourced row keeps the **native platform id** (`platform_comment_id`, `platform_post_id`)
  plus our own surrogate PK — so we can dedupe on sync and reference back to the platform.
- Model the "reply not yet confirmed by the platform" state (a reply we created that is pending/failed/posted).
- Indexes for the two hot reads: comments-by-post (ordered) and replies-by-parent.
- Timestamps (`created_at`, `updated_at`, `platform_created_at`), soft-delete stance stated.
- A short ERD (text/mermaid) and a paragraph justifying normalization vs. a JSON blob per platform.

## Notes / pointers

- Keep platform-specific extras in a typed `metadata jsonb` column rather than sprawling nullable columns.
- Unique constraint on `(platform, platform_comment_id)` to make sync idempotent.
- Portable SQL (Supabase = managed Postgres); avoid vendor-only features.

## Result

Delivered `migrations/0001_init.sql` (`social_accounts`, `posts`, `comments`, shared `set_updated_at()`
trigger) and `docs/schema.md` (Mermaid ERD, per-table rationale, normalization-vs-blob paragraph). Schema
round-trips `src/domain/types.ts`'s `Comment` exactly, mapping `externalId` ↔ `comments.platform_comment_id`.
Five structural calls recorded as ADRs in `docs/decisions/`: `CHECK` constraint (not `ENUM`/lookup table) for
`platform` extensibility (0001); denormalized `account_id`/`platform` onto children, pinned with composite
foreign keys (0002); reply lifecycle `pending → posted | failed` reconciled with the assumptions doc's
synchronous-reply stance (0003); threading as a self-join, not a second `comment_replies` table (0004);
soft-delete via `deleted_at`, no hard deletes (0005). Schema-contract tests in `test/schema.test.ts` run the
real migration against an embedded Postgres (PGlite) — 12 tests covering the sync-idempotency unique
constraint, both hot-read orderings, the reply origin/status invariant, and composite-FK integrity. Gate
green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (13 tests passing).
