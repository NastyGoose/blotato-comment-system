---
id: TASK-4
title: Define the multi-platform adapter abstraction
status: backlog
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
