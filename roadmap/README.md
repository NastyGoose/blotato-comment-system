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
