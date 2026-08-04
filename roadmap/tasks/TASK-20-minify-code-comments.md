---
id: TASK-20
title: Minify code comments — cut narration, compress what's load-bearing, for a tech audience
status: done
priority: medium
depends_on: [TASK-17, TASK-18, TASK-19]
parent: null
origin: seed
created: 2026-08-04
updated: 2026-08-04
---

## Goal

The codebase has accumulated verbose, multi-sentence comment blocks across many task dispatches — each
subagent independently explaining its own reasoning inline, on top of the same reasoning already living in
the matching ADR. The result reads as over-explained for a technical audience: `.claude/rules/shared/comments.md`
already sets the bar ("default to NO comments; add one only for a reason the code cannot reveal") but that
bar has drifted in practice toward justification prose. This task re-applies that rule as an actual pass, not
a policy statement: delete what a competent engineer can recover from the code itself, and compress what's
genuinely load-bearing to the shortest sentence that preserves it.

## Scope — code and config only, not the graded documentation deliverables

In scope: every comment under `src/`, `test/`, `e2e/`, `migrations/*.sql`, `docker-compose.yml`,
`.husky/pre-commit`, `.husky/pre-push`, `.github/workflows/*.yml`, `playwright.config.ts`, `vitest.config.ts`,
`biome.json`.

**Out of scope — do not touch:** anything under `docs/` (including all ADRs in `docs/decisions/`), any
`roadmap/**/*.md`, root `README.md`, `CLAUDE.md`, or any `.claude/**` file. Those are prose deliverables
graded on their own reasoning (`docs/design-decisions.md`'s AI-usage note, the ADR log, etc.) — this task is
about code comment density, not documentation content. Cutting a code comment because the same fact lives in
an ADR is fine and expected; cutting the ADR itself is not this task's job.

## Acceptance criteria

- For every existing code comment, apply `.claude/rules/shared/comments.md` literally: if a competent reader
  can recover the same fact from the code around it (naming, types, structure), delete the comment entirely
  — don't soften it, remove it.
- For a comment that survives (a genuine hidden constraint, invariant, workaround, or non-obvious behavior),
  compress it to the shortest single sentence that still carries the load-bearing fact. Multi-sentence
  justification blocks ("we chose X because Y, and considered Z but rejected it since...") get cut down to
  the fact itself — the *why*-in-depth already lives in the matching ADR; a short cross-reference
  (`// see ADR 0007`) is preferable to re-deriving the reasoning inline.
- JSDoc on public API surfaces stays (per the existing rule — this isn't "remove all comments"), but trim any
  JSDoc block that currently sprawls past what the signature + one line already conveys.
- Do not change behavior. This is a comment-only pass — no logic, formatting-beyond-comments, or test
  assertion changes. The local gate proves this: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`
  must be green before and after with identical test results (same pass count), since nothing but comments
  should differ.
- Report a concrete before/after metric (e.g. total comment lines removed, or a file-by-file line-count delta
  via `git diff --stat` scoped to the touched files) — not just an assertion that it's "more minimal now."

## Notes / pointers

- Sequenced after TASK-17/18/19 (`depends_on`) deliberately — those three add new code (and, per the
  session's established pattern, new inline comments) to `comment.service.ts` and the repository layer;
  running this pass before they land would just mean re-doing it for their additions.
- This is a mechanical/simplification pass, not a redesign — if a comment reveals a genuine gap in the code
  itself (not just verbosity) while you're reading it, don't fix it here: record it as a followup task
  instead, per this project's own followups convention, and move on.
- A comment that legitimately needs its full explanation to be understood (an unusual regex, a non-obvious
  ordering dependency, a platform-specific quirk) should stay — the goal is deleting narration and compressing
  justification prose, not stripping every comment unconditionally. State any judgment call where you kept a
  longer comment and why.

## Result

25 files touched across `src/`, `e2e/`, `migrations/`, `docker-compose.yml`, `.github/workflows/ci.yml`,
`playwright.config.ts` — ~200 net comment lines removed (23 files with a clean comment-only diff:
200 insertions/387 deletions; 2 test files had pre-existing TASK-17/18/19 diffs mixed in, isolated to −2 and
−11 net lines respectively for this task's own edits). Multi-sentence justification blocks compressed to
single-line facts with ADR cross-references in place of re-derived reasoning; several fully-recoverable
narration comments deleted outright (e.g. a fixture comment restating what the line below it already shows).
`vitest.config.ts`/`biome.json` had no comments to begin with; `.husky/*` had none either — correctly left
untouched. Zero comments were judged to need their full original length — every load-bearing fact survived
compression. No non-comment issues found, so no followup task was needed. Verified as truly comment-only by
an identical test count before and after (101 tests, 10 files) alongside green format/lint/typecheck — a
count mismatch would have meant an accidental logic change. `docs/`, ADRs, roadmap files, README.md, and
CLAUDE.md correctly untouched, per scope. Gate green: `pnpm format && pnpm lint && pnpm typecheck && pnpm
test` (101 tests passing).
