# ADR 0002 — Denormalize `account_id`/`platform` onto child tables, pinned with composite foreign keys

**Status:** accepted
**Date:** 2026-08-03
**Task:** TASK-3 (database schema)

## Context

The canonical `Comment` domain type (`src/domain/types.ts`) carries `accountId` and `platform` as direct
fields, not values a consumer derives by joining through `posts`/`social_accounts`. Separately, the task's
acceptance criteria state the sync-idempotency constraint directly as `(platform, platform_comment_id)` on
the comment row itself, not `(account.platform, ...)`. Both requirements need `comments` (and, transitively,
`posts`) to carry `account_id`/`platform` directly rather than only via a foreign key one hop away — i.e.
some denormalization is required, not optional.

## Decision

Denormalize `platform` onto `posts` (from `social_accounts`) and `account_id` + `platform` onto `comments`
(from `posts`), but make the copy provably consistent at the database level: add `unique (id, platform)` /
`unique (id, account_id)` on the parent table and a **composite foreign key** from the child —
`foreign key (post_id, platform) references posts (id, platform)`, and similarly for `account_id` and for
`posts (account_id, platform) references social_accounts (id, platform)`.

## Alternatives considered

- **Trust application code to keep the denormalized copy consistent**, with only a plain (non-composite)
  foreign key on `post_id`/`account_id`. Rejected: this makes "the child's `platform` matches its parent's"
  an invariant enforced only by discipline in the service layer — a bug there would silently write a row
  whose `platform` disagrees with its own post, and nothing at the storage layer would ever catch it.
- **Fully normalized, no denormalization** (derive `platform`/`account_id` only via joins). Rejected: it
  directly contradicts the `Comment` domain type's shape (which already ships with these fields flat) and
  the acceptance criteria's constraint wording — this isn't a style preference, the two upstream commitments
  force the denormalization.

## Consequences

- A bad insert (mismatched `platform` or `account_id` between a child and its parent) is rejected by a
  constraint violation at write time, not caught later by a data-quality job or, worse, not caught at all.
  Verified directly in `test/schema.test.ts` ("denormalized account_id / platform integrity").
- The parent-table `unique (id, platform)` / `unique (id, account_id)` constraints exist solely to make the
  composite FK possible — they add no new invariant beyond what the primary key already guarantees on `id`
  alone, which is worth noting so a future reader doesn't mistake them for an independent business rule.
