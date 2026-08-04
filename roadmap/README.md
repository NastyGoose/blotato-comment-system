# Roadmap — Blotato comment-system take-home

One markdown file per task under `tasks/`; the **frontmatter is the state**. This is a lightweight
adaptation of the `.claude/` kit's roadmap contract (`.claude/skills/roadmap-task/SKILL.md`), scoped down
for a single-author take-home: **task ids are allocated by hand** here (`TASK-<N>`) because the repo is not
a git repo yet, so the kit's `roadmap-status.sh --create` allocator is not wired up. Everything else
follows the kit's conventions.

## Frontmatter schema

```yaml
id: TASK-<N>
title: <one imperative line>
status: backlog        # backlog → in-progress → review → done  (or: canceled)
priority: high|medium|low
depends_on: []         # ids that must be `done` before this can start
parent: null           # set for followups discovered mid-task
origin: seed           # seed | followup | fix
created: YYYY-MM-DD
updated: YYYY-MM-DD
```

## Status flow

`backlog → in-progress → review → done`. A dropped task becomes `canceled` — **never delete a task file**;
the file is the history. Always bump `updated:` on a status change.

## Pick order

Priority-first (`high` → `medium` → `low`), then respect `depends_on` (never start a task whose blockers
aren't `done`). A followup outranks its siblings only while its parent is still open.

## Task map (dependency order)

| Id | Title | Depends on |
| --- | --- | --- |
| TASK-1 | Scaffold the workspace + toolchain (pnpm, Fastify, TS, Biome, vitest) | — |
| TASK-2 | Write the assumptions + scope document | — |
| TASK-3 | Design the database schema (posts, accounts, comments, threading) | TASK-2 |
| TASK-4 | Define the multi-platform adapter abstraction | TASK-1, TASK-3 |
| TASK-5 | Implement the comment domain service (retrieve + reply) | TASK-3, TASK-4 |
| TASK-6 | Expose the REST API (Fastify routes, validation, errors) | TASK-5 |
| TASK-7 | Write the design-decisions doc + AI-usage note | TASK-3, TASK-4, TASK-5, TASK-6 |
| TASK-8 | README, run instructions, and GitHub submission | TASK-6, TASK-7 |
| TASK-9 | Add a structured logging mechanism (request logs, correlation ids, redaction) | TASK-5, TASK-6 |
| TASK-10 | Add OpenAPI/Swagger documentation generated from the existing route schemas | TASK-6 |
| TASK-11 | Add a few Playwright end-to-end tests against the real HTTP server | TASK-6, TASK-13 |
| TASK-13 | Wrap the stack in Docker Compose with a real Postgres service | TASK-3, TASK-6 |
| TASK-14 | Add Husky git hooks enforcing the local gate | TASK-1 |
| TASK-15 | Add a minimum CI/CD GitHub Actions pipeline | TASK-1 |
| TASK-12 | Global review pass — highlight areas of improvement across the whole system | TASK-9, TASK-10, TASK-11, TASK-13, TASK-14, TASK-15 |
| TASK-16 | Fix ambiguous "id" column reference in `findCommentForTenant` against real Postgres | TASK-11 |
| TASK-17 | Implement sync-detected soft-delete (`deleted_at` on comments no longer seen upstream) | TASK-5 |
| TASK-18 | Exclude pending replies from `GET .../comments` (or explicitly document their visibility) | TASK-5, TASK-6 |
| TASK-19 | Gate on-demand sync behind a staleness check instead of running on every `GET` | TASK-5 |
| TASK-20 | Minify code comments — cut narration, compress what's load-bearing | TASK-17, TASK-18, TASK-19 |
| TASK-21 | Scan for performance/correctness issues in the DB layer and fix what's found | TASK-20 |
| TASK-22 | Move `origin`/`reply_status`/etc. string-literal unions to a single named source | TASK-21 |
| TASK-23 | Replace raw SQL strings in the repository layer with a functional query builder | TASK-21, TASK-22 |
| TASK-24 | Move shared types/interfaces into a dedicated, reusable layer | TASK-22, TASK-23 |
| TASK-26 | Fix non-unique stub-adapter reply ids and the unguarded `markReplyPosted` write | TASK-24 |
| TASK-27 | Fix `.env.example`'s non-UUID `TENANT_ID` default and validate it at boot | TASK-26 |
| TASK-28 | Fix missing `.env` loading — the documented run path never actually worked | TASK-27 |
| TASK-25 | Batch `syncComments`' per-comment DB writes instead of one round-trip per comment | TASK-21 |

TASK-9–15 are follow-on scope beyond the take-home brief's required four operations (added post-submission-prep,
not part of the original seed); they don't block TASK-8's remaining GitHub-submission steps unless the human
decides to fold them into the submission first. TASK-12 (kept last, numbered before its dependencies for
readability but gated behind all of them) is the closing review pass over everything. TASK-16 is a `followup`
(`parent: TASK-11`) recorded, not fixed, mid-TASK-11 — a real bug the e2e tier surfaced on first contact with
real Postgres; see its task file for the root cause. TASK-17, TASK-18, and TASK-19 are `followup`s
(`parent: TASK-12`) recorded by the global review pass — a documented-but-unimplemented soft-delete behavior, a
pending-reply visibility gap, and an unconditional (non-stale-gated) on-demand sync, respectively; see their
task files and `docs/review-notes.md`. TASK-20 is a `seed` task (human-requested, not a followup) sequenced
after TASK-17–19 so it also covers the code those add — a comment-density pass over `src/`/config only, never
the docs/ADR/roadmap prose. TASK-21–24 are `seed` tasks (human-requested during Q&A on the reply-idempotency
index) forming a deliberately sequential chain — a real bug fix + broader perf/style scan, then literal-union
consolidation, then a query-builder migration, then a types-layer reorganization — each building on the
previous one's final state rather than being redone twice. **As of TASK-21 onward, every task lands via its
own branch + PR** (see the `wave-execution` skill), not a direct commit to `main`. TASK-25 is a `followup`
(`parent: TASK-21`) recorded by TASK-21's DB-layer scan — `syncComments`' per-comment sequential DB
round-trips don't scale to a large sync batch; see the task file.
