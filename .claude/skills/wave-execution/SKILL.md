---
name: wave-execution
description: Use when working through roadmap/tasks via subagents — grouping backlog tasks into dependency waves for pick order, dispatching one subagent per task on its own branch, and the mandatory documentation + branch/PR gate before the next task opens.
---

# Wave execution — dispatching the roadmap via subagents

This project skips the kit's per-task git clone isolation (`docs/reuse-from-claude-kit.md`: no git repo
yet, overkill for a scoped take-home) — every task shares **one working tree**. That single fact drives
every file-ownership rule below: parallelism is only safe where files don't overlap, and nothing a
subagent reasoned about survives past its own turn unless it's written down before the next task opens.

**As of 2026-08-04, every task also lands through its own branch + PR** (human directive, and independently
enforced by `.claude/hooks/bash-guard.sh`, which blocks any direct `git push … main`). One shared working
tree plus one branch per task means **true parallel dispatch is retired for code-touching tasks** — a
second subagent can't check out its own branch in a working tree the first one is still mid-edit in. Read
"What a wave is" below as governing *pick order* (which task is eligible next, and by what priority), not
literal simultaneous dispatch — in practice, almost every wave is now a wave of one, and even a
dependency-satisfied pair (like the old TASK-1/TASK-2) is dispatched one after the other. Genuine
`docs/`-only busywork with zero file overlap could still theoretically parallelize, but the branch/PR
mechanics below make that not worth the coordination cost — default to sequential.

## What a wave is

A wave is the set of `backlog` tasks in `roadmap/tasks/*.md` whose `depends_on` are **all** `status: done`,
ordered by `priority` (`roadmap/README.md`, "Pick order"). Recompute it fresh each time — don't reuse a
stale grouping — by scanning frontmatter:

1. Collect tasks with `status: backlog` (or `in-dev` if resuming).
2. A task enters the current wave if every id in its `depends_on` is `done`.
3. Everything that qualifies simultaneously is the wave; it can dispatch in parallel.
4. Once every task in the wave is `done`, recompute — the next wave is whatever newly qualifies.

For this roadmap today that shape is:

| Wave | Tasks | Why grouped |
| --- | --- | --- |
| 1 | TASK-1, TASK-2 | Both `depends_on: []` — genuinely independent |
| 2 | TASK-3 | Needs TASK-2's assumptions decided first |
| 3 | TASK-4 | Needs TASK-1 (scaffold) + TASK-3 (schema) |
| 4 | TASK-5 | Needs TASK-3 + TASK-4 |
| 5 | TASK-6 | Needs TASK-5 |
| 6 | TASK-7 | Needs TASK-3, TASK-4, TASK-5, TASK-6 |
| 7 | TASK-8 | Needs TASK-6 + TASK-7 |

Only wave 1 has real fan-out (two tasks); everything after is a single-task wave — dispatch it alone
rather than forcing parallelism that isn't there. A followup recorded mid-wave (`followups` skill) joins
whichever future wave its own `depends_on` first qualifies it for — don't stall the current wave for it.

## Before dispatching a wave: check file ownership, not just the dependency graph

No clone means no filesystem isolation. Two tasks in the same wave are only safe to run **simultaneously**
if their expected files don't overlap — read each task's Goal/Acceptance-criteria for the paths it touches
before launching. Wave 1 is safe (TASK-1: `package.json`, `src/`, config; TASK-2: `docs/assumptions.md` —
disjoint). If a future wave ever pairs two tasks that touch the same file (e.g. both editing
`docs/schema.md`), dispatch them sequentially instead — never let two subagents race on one file.

## Before dispatching: create the task's branch

`git checkout -b feature/TASK-<N>-<slug> main` (branch off current `main`, not off another task's
in-flight branch) — do this in the primary checkout **before** the subagent starts, since the subagent
works in this same shared tree and needs to land its edits on the right branch from its first write.
`fix/TASK-<N>-<slug>` for a bug-fix task (matches `WORKFLOW.md`'s naming). This replaces the old "dispatch
straight on `main`" pattern from before 2026-08-04.

## Dispatching a task

One `Agent` call per task, `subagent_type: "general-purpose"`. Historically a wave's independent tasks
were dispatched together in one message for real parallelism — with per-task branches now mandatory, that
no longer applies (see above): dispatch one task, close it out completely (below), then dispatch the next.
Each prompt must be self-contained — a fresh subagent has none of this conversation's context:

- The task's Goal + Acceptance criteria, copied in, not paraphrased from memory.
- File pointers named in its Notes / pointers section.
- Which project skill to load first (table below) — tell it explicitly to invoke that skill via the
  `Skill` tool before writing anything.
- The local gate it must leave green: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.
- An instruction to report back any non-obvious design call it made and the alternative it rejected —
  this is what step 3 of the documentation gate below consumes.

| Task | Recommended skill(s) to hand the subagent |
| --- | --- |
| TASK-1 | `development` (layout/layering), `dev-stack` (run/debug) |
| TASK-2 | `documentation`, `architecture` |
| TASK-3 | `architecture`, `testing` (TDD zone), `documentation` |
| TASK-4 | `architecture`, `development`, `testing` (fake adapter) |
| TASK-5 | `testing` (mandatory-TDD zone), `development` |
| TASK-6 | `development`, `testing`, `documentation` |
| TASK-7 | `documentation`, `architecture`, `pr-description` |
| TASK-8 | `documentation` |

(Illustrative, not exhaustive — later tasks (TASK-9 onward) follow the same principle: match the
project skill to what the task actually touches, per its own Goal/Notes, rather than re-deriving this
table for every new task id.)

Don't dispatch a `fork` for this — forks share this session's context and are for research you don't want
polluting your own window. Wave tasks are independent implementation work with no shared context to
inherit, so fresh `general-purpose` agents with explicit, self-contained prompts are the right tool.

## The mandatory documentation + branch/PR gate — after every task, before the next one opens

This is the rule that actually matters here: **a subagent's reasoning dies with its turn.** If a
subagent decides not to generalize the adapter interface a certain way, and that reasoning isn't written
down before the next task starts, TASK-7-style synthesis work has nothing to draw from except a diff —
exactly the "reconstruct the why after the fact" failure this whole roadmap is trying to avoid (root
`CLAUDE.md`: Sabrina grades reasoning, not just the result). So treat the gate as blocking, not optional:

1. **Run the shared gate once, on the task's branch**: `pnpm format && pnpm lint && pnpm typecheck && pnpm
   test`. Don't trust the subagent's self-reported "green" — re-run it yourself and read the actual output.
2. **Read the actual diff, not just the subagent's summary** (`git diff main`) — verify the claims before
   accepting them, the same scrutiny as any other code review.
3. **Write or refresh the doc deliverable the task owns, immediately** — don't defer it to a later task.
   Use the `documentation` skill's table (assumptions.md / schema.md / api.md / README) as the map from
   task to file.
4. **Record any non-obvious structural call as an ADR** in `docs/decisions/` the moment a subagent surfaces
   one. This is the running log later synthesis work draws from instead of reconstructing from a stale
   memory of what each subagent said.
5. **Flip the task's frontmatter**: `status: done`, bump `updated:` to today, add a `## Result` section
   summarizing what shipped + which ADRs it produced. Re-read the file and quote the updated frontmatter as
   write-proof.
6. **Commit on the task's branch**, title `TASK-<N>: <description>` (`WORKFLOW.md` convention). Push it:
   `git push -u origin <branch>`.
7. **Open a PR** (`gh pr create --base main --head <branch>`), then **wait for CI to go green** —
   `gh pr checks <n> --watch` or equivalent; this repo's CI has a blocking gate job and a non-blocking e2e
   job (ADR 0015) — only the blocking one needs to pass. Never merge on red or pending; if CI is red, that's
   a real signal — fix it (new commit on the same branch) rather than merging around it.
8. **Squash-merge**: `gh pr merge <n> --squash`. Never a merge commit, never rebase-merge.
9. **Sync and clean up**: `git checkout main && git fetch origin && git reset --hard origin/main`, then
   delete the branch locally and on `origin` (`git branch -d <branch>`, `git push origin --delete <branch>`).
10. Only after 1–9 are done: recompute the next eligible task (by priority + satisfied `depends_on`) and
    dispatch it.

Skipping this gate to save a round-trip is the one shortcut that actually costs something later — the
whole reason to route work through disposable subagents is that nothing outside a written file (or a
merged PR) survives them.
