---
name: test-authoring
description: Use when writing or adding tests — picks the right tier (unit / integration / UI component+E2E), names the file locations, and routes to the auto-loading rules and the fixture inputs.
---

# Test authoring — tier router

Tier decisions live here; implementation mechanics auto-load per file path. **Track which tiers this repo has
actually wired** — the workflow below tells you to say so when the tier you need does not exist yet. Entry-point
behavior specs in `apps/cli/test/*.int-spec.ts` run the app's entry point in-process against its real
dependencies over ephemeral temp directories — no process spawn, no mocked plumbing. (`apps/cli` and `apps/web`
are the scaffold's conventional names for the non-browser entry-point app and the browser-facing app —
substitute your own.) The core golden runner (`packages/<pkg>/test/integration`) drives sample inputs from
`fixtures/` through a golden-file harness. The UI component tier is `apps/web/src/*.unit-spec.tsx` (colocated,
jsdom); `*.e2e-spec.ts` is local-only Playwright journeys under `apps/web/e2e/journeys/`, excluded from
`pnpm test`. **Integration is the primary tier** for core behavior: what a user actually observes — output
that crosses a real boundary — must be proven against a real fixture, not mocks. Unit stays the tier for pure
computation with many permutations — and the codebase is best shaped so most core logic is exactly that.

Before writing any test: read the code under test; check existing test files in the same tier
and match their patterns; extend existing files over creating new ones.

## Pick the tier

| Belongs at | Examples |
| --- | --- |
| UNIT (colocated with the source under test: `<src dir>/<name>.unit-spec.ts(x)`) | Pure utilities/formatters; schema validation; rule predicates and ranking permutations; traversal over in-memory data structures; determinism guards (two calls, deep-equal results) |
| INTEGRATION — entry-point contract (`apps/cli/test/*.int-spec.ts`) | The non-browser app's entry point end-to-end against its real dependencies over ephemeral temp directories: argument and error mapping, output writing, any locally served endpoint. |
| INTEGRATION — core golden (`packages/<pkg>/test/integration/<feature>/<name>.int-spec.ts`) | The core pipeline run end-to-end against sample inputs under `fixtures/`, asserted via golden output files — see the golden-file harness in that directory and `fixtures/README.md`. |
| UI COMPONENT (`apps/web/src/<name>.unit-spec.tsx`, colocated — unit tier + jsdom, RTL) | Component rendering and interaction. E2E journeys → `apps/web/e2e/journeys/<name>.e2e-spec.ts` composing `apps/web/e2e/paths/` (local-only, Playwright; grown lazily via the LIVE-VERIFY delta → ENCODE handoff — don't pre-build paths; see `apps/web/e2e/README.md`). |

**STOP rule:** mocking the filesystem or another real dependency to test the core pipeline means
you're writing the wrong tier — write a fixture-backed golden test. Mocked-input unit tests prove
nothing about real files or real on-disk state. Only exception: pure computation extracted into a
standalone I/O-free function.

**Never unit-test** (integration territory): behavior that depends on a real input tree — reading
actual files, path resolution against the filesystem. **Never integration-test** what a pure unit
already pins (rule predicates, sort tiebreaks) — feed the integration tier real fixtures and the
unit tier crafted in-memory structures.

## Mechanics load themselves

- Unit implementation rules: `.claude/rules/shared/unit-test-implementation.md` (auto-loads in
  `*.unit-spec.*`).
- Product invariants under test: the standing rules under `.claude/rules/core/` (they auto-load in
  the package paths they scope to) — e.g. determinism guards are standing requirements, not
  extras.

## Test data — one source

**Before writing any test against a sample input, Read `fixtures/README.md`** — fixtures are
plain, non-workspace sample inputs, excluded from lint/format/typecheck. For units, build
in-memory data that parses with the project's own schemas — a hand-rolled shape that skips the
schema is not valid test data.

## Cross-cutting

- Fully self-contained tests: own preconditions, any order/parallelization; tiers minimally
  overlap (don't re-assert in unit what a golden test covers).
- Naming: file mirrors the unit under test (`parser.unit-spec.ts`, `pipeline.int-spec.ts`);
  names `should <behavior> when <condition>`. Group by feature, not by test type.
- Stack: Vitest for every wired tier; no external services anywhere — `pnpm test` must pass on a
  fresh checkout with nothing but `pnpm install`.

## Workflow

1. Pick the tier (above) — ask if genuinely ambiguous; if the tier is not yet wired, say so and either cover the
   pure core at unit level or record a followup.
2. Locate/create the file in the tier's location.
3. Read 1–2 sibling tests, match style.
4. Write per the auto-loaded rules.
5. Run `pnpm test` (or `pnpm --filter <pkg> test`) and confirm green.
6. Report scenarios covered + what was intentionally excluded.
