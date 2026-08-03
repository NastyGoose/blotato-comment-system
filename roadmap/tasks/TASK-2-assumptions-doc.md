---
id: TASK-2
title: Write the assumptions and scope document
status: done
priority: high
depends_on: []
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

The requirements "intentionally leave some details unspecified" and ask us to document assumptions. Write
`docs/assumptions.md` capturing the decisions we make so the reviewer can judge our reasoning, not guess at
it. This doc is graded signal, not filler.

## Acceptance criteria

Document explicit positions on at least:

- **Scope of "comment":** top-level comments + replies (threading depth — flat vs. nested vs. platform-native).
- **Sync model:** are comments read live from each platform API on request, or ingested/cached in our DB
  and served from there? (Recommend: cache-in-DB with a sync boundary — justify it.)
- **Reply semantics:** does "reply to a comment" post to the platform immediately, or queue like Blotato's
  scheduled posts? Idempotency of a reply.
- **Multi-platform differences:** each platform's comment model differs (e.g. X threads vs. YouTube
  nested vs. Instagram). State how we normalize while preserving platform-native ids.
- **Auth/tenancy:** reuse `blotato-api-key` header; a comment belongs to a post → account → platform.
- **Out of scope:** moderation, likes/reactions, webhooks/real-time, editing/deleting comments (note as
  future extensions).

## Notes / pointers

- Anchor to real Blotato API conventions in `docs/research/blotato-and-role.md` (nested resources,
  `accountId`-centric model, `/v2` prefix, `blotato-api-key`).
- 9 platforms today, "more in future" — the assumption doc should make extensibility a first-class stance.

## Result

Wrote `docs/assumptions.md` covering all six required positions plus an extensibility stance. Aligned with the
`Comment`/`PlatformAdapter` shapes already scaffolded in TASK-1 (`src/domain/types.ts`,
`src/platforms/adapter.ts`): self-referencing `parentCommentId` for threading, cache-in-DB sync model,
synchronous-but-idempotent replies keyed on `(accountId, parentCommentId, text)`, `externalId` + `metadata` for
platform-native preservation, 404-on-cross-tenant-access, and a closed `Platform` union (code-change, not
config-change, extensibility) as the deliberate trade-off for this scope.
