---
name: wave-execution
description: Use when working through roadmap/tasks in parallel via subagents — grouping backlog tasks into dependency waves, dispatching one subagent per task, and the mandatory documentation gate before the next wave opens.
---

# Wave execution — dispatching the roadmap via subagents

This project skips the kit's per-task git clone isolation (`docs/reuse-from-claude-kit.md`: no git repo
yet, overkill for a scoped take-home) — every task shares **one working tree**. That single fact drives
every rule below: parallelism is only safe where files don't overlap, and nothing a subagent reasoned
about survives past its own turn unless it's written down before the next wave opens.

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

## Dispatching a wave

One `Agent` call per task in the wave, `subagent_type: "general-purpose"`, all in a **single message** so
they actually run in parallel (per the Agent tool's own rule: independent calls go in one batch). Each
prompt must be self-contained — a fresh subagent has none of this conversation's context:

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

Don't dispatch a `fork` for this — forks share this session's context and are for research you don't want
polluting your own window. Wave tasks are independent implementation work with no shared context to
inherit, so fresh `general-purpose` agents with explicit, self-contained prompts are the right tool.

## The mandatory documentation gate — after every wave, before the next one opens

This is the rule that actually matters here: **a subagent's reasoning dies with its turn.** If wave 3's
subagent decides not to generalize the adapter interface a certain way, and that reasoning isn't written
down before wave 4 starts, wave 7 (the design-decisions doc) has nothing to synthesize from except a diff —
exactly the "reconstruct the why after the fact" failure this whole roadmap is trying to avoid (root
`CLAUDE.md`: Sabrina grades reasoning, not just the result). So treat the gate as blocking, not optional:

1. **Run the shared gate once, for the whole wave**: `pnpm format && pnpm lint && pnpm typecheck && pnpm
   test`. One shared working tree means one wave's regression can compound into the next — catch it here,
   not two waves later.
2. **Flip every finished task's frontmatter**: `status: done`, bump `updated:` to today. There's no
   `roadmap-status.sh` writer usable yet (no git repo — `reuse-from-claude-kit.md`), so edit the file
   directly in the primary checkout; then re-read it and quote the updated frontmatter as proof
   (`roadmap-task` skill's write-proof discipline still applies even hand-edited).
3. **Write or refresh the doc deliverable each finished task owns, immediately** — don't defer it to
   TASK-7/8. Use the `documentation` skill's table (assumptions.md / schema.md / api.md / README) as the
   map from task to file.
4. **Record any non-obvious structural call as an ADR stub in `docs/decisions/`** the moment a subagent
   surfaces one — not just for TASK-2/3/4 where it's the whole point, but any wave. This is the running log
   TASK-7 later synthesizes from instead of reconstructing from a stale memory of what each subagent said.
5. Only after 1–4 are done for every task in the wave: recompute the next wave and dispatch it.

Skipping this gate to save a round-trip is the one shortcut that actually costs something later — the
whole reason to route work through disposable subagents is that nothing outside a written file survives
them.
