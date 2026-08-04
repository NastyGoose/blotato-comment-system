---
id: TASK-22
title: Move origin, reply_status, and other repeated string-literal unions to a single named source
status: done
priority: medium
depends_on: [TASK-21]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

Several fixed sets of string values are currently expressed as ad hoc TypeScript literal unions, repeated
independently in multiple places rather than defined once: comment `origin` (`'platform' | 'reply'`),
`reply_status` (`'pending' | 'posted' | 'failed'`), `Platform` (9 platform names, duplicated as a TS union
in `src/domain/types.ts` **and** as three separate `CHECK` constraint literal lists in
`migrations/0001_init.sql` — already self-flagged as a drift risk in ADR 0001), and
`AdapterOperation` (`'getComments' | 'replyToComment'`). Human-requested: consolidate these into named,
reusable constructs instead of scattered inline unions.

## Acceptance criteria

- For each of `origin`, `reply_status`, `AdapterOperation`, and any other repeated literal set found during
  the audit: define it **once**, in a single location, and have every consumer (domain types, repository
  input/record types, route schemas) reference that single definition rather than re-typing the literal
  union.
- Decide the concrete mechanism deliberately, don't default to TypeScript's `enum` keyword without
  considering the trade-off: a real `enum` adds runtime-generated code and has known friction with
  structural typing and with Fastify's JSON-schema `enum: [...]` validation (which wants plain string
  values, not an enum wrapper); a `const` object + `as const` + a derived union type (e.g. `export const
  ReplyStatus = { Pending: 'pending', Posted: 'posted', Failed: 'failed' } as const; export type
  ReplyStatus = (typeof ReplyStatus)[keyof typeof ReplyStatus];`) gets the single-source-of-truth benefit
  without that friction, and the literal string values stay directly usable in SQL, JSON schema, and JS
  equality checks with no unwrapping. State which mechanism you chose and why in your report — this is a
  genuine call, not a rubber-stamp of "use `enum` because it was named that way."
- `Platform`'s duplication between `src/domain/types.ts` and the three `CHECK` constraints in
  `migrations/0001_init.sql` is a **cross-language** duplication (TypeScript vs. SQL) that a single
  TypeScript-side construct can't fully eliminate — a migration can't import from `src/`. Don't try to force
  this one into the same mechanism as the others; instead, either add a small test/lint check that fails if
  the TS union and the SQL `CHECK` lists diverge (closing the gap ADR 0001 already named), or document
  explicitly why that's out of scope for this pass. State your call.
- No behavior change — the local gate proves it: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`
  green before and after, identical test count.
- Update any ADR whose prose references the old inline-union framing if the new construct changes how a
  future reader should describe it (a short addendum, not a rewrite — matching the ADR 0003/0005/0007
  precedent).

## Notes / pointers

- Depends on TASK-21 landing first so this consolidation reflects the corrected DB layer, not the
  pre-fix one.
- This is a refactor, not a redesign — the *values* and *meaning* of `origin`/`reply_status`/etc. don't
  change, only where they're defined and how consumers reference them.
- Per the new branch/PR convention, lands as its own `feature/TASK-22-*` branch and PR.

## Result

Chose `const` object + `as const` + derived union type over TS `enum` for `CommentOrigin`/`ReplyStatus`
(`src/db/comment.repository.ts`) and `AdapterOperation` (`src/platforms/adapter.ts`) — a real `enum`
generates runtime code and needs unwrapping to satisfy Fastify's JSON-schema `enum: [...]` (wants plain
strings) and hand-written SQL; the `const`-object members are plain strings usable directly in both.
`Platform` converted to `export const PLATFORMS = [...] as const` + derived type in `src/domain/types.ts`.

The `Platform` TS-vs-SQL cross-language duplication was **closed, not left out of scope**: a new
`src/scripts/check-platform-drift.ts`, wired into `pnpm lint`, parses the three `CHECK (platform in (...))`
lists out of `migrations/0001_init.sql` and fails the gate if any diverges from `PLATFORMS` — run as a
script (not a vitest test) so it doesn't perturb the test count. Verified live in this gate run:
`platform drift check passed: all 3 SQL CHECK lists match PLATFORMS (9 platforms)`. ADR 0001 got a status
addendum closing the gap it had self-flagged (formatting fixed by the orchestrator — a missing blank line
before `**Date:**`).

Also reached the Swagger response schema's inline platform enum list (`comments.route.ts`) — now references
`PLATFORMS` directly, one fewer place to drift. `error-response.ts`'s `ErrorCode` union was deliberately
left untouched — already single-sourced as a type, and outside this task's named scope; flagged for a future
task rather than scope-creeping into it. No new ADR beyond the 0001 addendum — an implementation-pattern
choice, not a structural fork. Gate green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (102
tests passing, identical count to before).
