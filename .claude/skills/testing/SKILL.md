---
name: testing
description: Use when writing tests for the comment system — the TDD zones (schema contracts, comment service), tier choice, and the fake-adapter strategy. Reuses the kit `test-authoring` skill for tier mechanics.
---

# Testing — the comment system

What to test and how hard, for this project. Tier selection mechanics and file naming come from the kit's
**`test-authoring`** skill — read it for the tier router; this skill adds the project-specific zones and
the fake-adapter strategy. Unit-spec implementation rules auto-load from
`.claude/rules/shared/unit-test-implementation.md`. Runner: **vitest**; `pnpm test` must pass on a fresh
`pnpm install` with **no external services** (no real platform APIs, no live DB required for unit tier).

## Mandatory-TDD zones (write the test first)

Per root `CLAUDE.md`, these are where wrong answers are silent and expensive — the test comes before the code:

- **The comment service** (`src/services/comment.service.ts`) — shared contract both routes and DB trust;
  ordering/threading decides what a human is shown.
- **Schema contracts / domain types** (`src/domain/*`) — more than one layer trusts these shapes; drift is
  invisible until a consumer breaks.

Elsewhere (routes wiring, config): test-after is fine, but the gate still requires green.

## The fake adapter is the testing backbone

Do **not** hit real platform APIs in tests. The `platforms/` in-memory fake adapter (from TASK-4) is the
seam: it lets the service and routes be tested deterministically. Unit-test the service against the fake;
integration-test the routes with the fake wired in. A real adapter's own mapping (native shape → domain
type) gets its own focused unit test with a captured sample payload as the fixture.

## Coverage the service must have (from TASK-5)

- Happy path: retrieve comments (ordered, paginated, threaded) and reply.
- Unknown post / unknown comment → `NotFound`.
- Operation unsupported on a platform → `UnsupportedOperation` (not a generic throw).
- Adapter/upstream error propagates as the right taxonomy error.
- Pagination + ordering correctness (this is the "what a human sees, in what order" rule).
- **Idempotent retry**: replying twice with the same key posts once — the single most important test here.

## Method

1. Read the code under test + 1–2 sibling tests; match their style (`test-authoring`).
2. Pick the tier via `test-authoring`'s router; place the file per its naming convention
   (`*.unit-spec.ts` colocated for units).
3. Name tests `should <behavior> when <condition>`; each test owns its preconditions and runs in any order.
4. Build test data with the project's own domain types/schemas — not hand-rolled shapes that skip validation.
5. Run `pnpm test`; report scenarios covered and what was intentionally excluded.
