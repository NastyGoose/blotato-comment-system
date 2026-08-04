# ADR 0001 — Platform extensibility mechanism: `CHECK` constraint, not `ENUM`, not a lookup table

**Status:** accepted — drift-guard gap noted in Consequences closed 2026-08-04 (TASK-22): `PLATFORMS`
(`src/domain/types.ts`) is now the single TS-side source for the 9-value list, and `pnpm lint` runs
`src/scripts/check-platform-drift.ts` (`check:platform-drift`), which parses the three `CHECK` lists out of
`migrations/0001_init.sql` and fails the gate if any diverges from `PLATFORMS` — chosen over a vitest test so
it doesn't perturb the suite's test count. The decision to keep the list literal-duplicated in SQL rather
than an `ENUM`/lookup table was never in question.

**Date:** 2026-08-03
**Task:** TASK-3 (database schema)

## Context

`docs/assumptions.md` ("Multi-platform normalization") already decided `Platform` is a **closed TypeScript
union** (9 members today), widened by a code change plus a migration rather than a runtime-only config
change — the take-home's "more platforms in future" is treated as an architectural axis to prove out (the
adapter interface), not a requirement that platforms be addable without a deploy. TASK-3 needed the DB-side
mirror of that same closed set on every table with a `platform` column (`social_accounts`, `posts`,
`comments`).

## Decision

Every `platform` column carries a `CHECK (platform IN ('instagram', 'tiktok', ..., 'youtube'))` constraint,
with the 9-value list repeated identically across all three tables' constraints in `migrations/0001_init.sql`.

## Alternatives considered

- **Native Postgres `ENUM` type.** Rejected: widening an `ENUM` (`ALTER TYPE ... ADD VALUE`) has historically
  had transactional restrictions — the new value can't be used in the same transaction that adds it, on
  older Postgres versions — and Supabase's managed Postgres version shouldn't be assumed to be the newest
  release. A `CHECK` constraint has no such restriction and is dropped/recreated in a single, ordinary DDL
  statement.
- **A `platforms` lookup table with a foreign key.** The more classically "normalized" option, and it would
  remove the duplicated literal list. Rejected because it's exactly the "DB-driven lookup table" the
  assumptions doc already ruled out: the point there was that adding platform #10 must be a deliberate,
  visible code change (new adapter implementation, new union member), not a config-only `INSERT` into a
  table that the application code doesn't otherwise need to change for.

## Consequences

- Widening to platform #10 touches the `CHECK` constraint on all three tables in the same migration — an
  explicit, visible diff, which is the property being optimized for over DRY-ness.
- The 9-value list is duplicated three times in the migration; a mismatch between the three (or between any
  of them and the TypeScript `Platform` union) is a correctness bug this schema does not itself prevent —
  worth a lint/test if this scope grows.
