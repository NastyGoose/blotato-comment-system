---
id: TASK-4
title: Define the multi-platform adapter abstraction
status: done
priority: high
depends_on: [TASK-1, TASK-3]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Design the abstraction that lets the system "support multiple social platforms" and "support more in the
future" without touching core logic. This is the crux of what the take-home is testing. Define a
`PlatformAdapter` interface + a registry, with 1–2 concrete adapters (e.g. X/Twitter and YouTube — pick
two with genuinely different comment models) and a fake/in-memory adapter for tests.

## Acceptance criteria

- A single `PlatformAdapter` interface covering the two operations: `listComments(post)` and
  `replyToComment(comment, text)`, returning **normalized** domain types.
- A registry/factory that resolves an adapter by platform id — adding a platform = add one adapter + one
  registration, zero changes to the service or API layers (demonstrate the open/closed boundary).
- Normalization layer: map each platform's native shape → our canonical `Comment` domain type, preserving
  `platform_comment_id` and stashing platform extras in `metadata`.
- Adapters are **stubbed/faked** (no real OAuth to 9 platforms) but the seams are real — document where
  live API calls + per-platform auth would plug in.
- Errors normalized to a common taxonomy (not-found, rate-limited, auth, unsupported-operation).

## Notes / pointers

- Not all platforms support every operation (e.g. threading depth). The interface must express
  "unsupported" cleanly rather than throwing generic errors.
- This is the file where "senior reasoning" shows most — favor a small, honest interface over a
  speculative god-abstraction. Call out what you deliberately did NOT generalize.

## Result

Extended `src/platforms/adapter.ts`: adapters now return `AdapterComment` (`Omit<Comment, 'id' | 'postId'>`),
not `Comment` — the TASK-1 scaffold's original return type was subtly wrong, since an adapter can't honestly
produce our surrogate `id`/`postId` (see ADR 0006). Added a two-tier "unsupported" signal: a coarse
`capabilities` flag per operation plus a finer per-call `UnsupportedOperationError` for data-dependent cases
(e.g. YouTube rejects replying to a reply). Delivered `src/platforms/registry.ts` (static
`Partial<Record<Platform, AdapterFactory>>` map — code-side mirror of ADR 0001's closed-union stance),
concrete stubbed adapters for `x` (deep reply chains) and `youtube` (one-level nesting), and
`FakePlatformAdapter` for TASK-5/6's tests. Full reasoning + rejected alternatives + what was deliberately
not generalized (moderation, likes, edit/delete, dynamic registry, per-platform custom-fields schema, a
`maxThreadDepth`-style capability) recorded in `docs/decisions/0006-platform-adapter-boundary.md`. 43 new
tests (registry resolution, per-adapter native→canonical mapping, fake adapter behavior). Gate green:
`pnpm format && pnpm lint && pnpm typecheck && pnpm test` (43 tests passing across 6 files).
