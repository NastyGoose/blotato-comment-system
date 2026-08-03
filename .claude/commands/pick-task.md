---
description: Scan the roadmap for open tasks and return a table of what is dispatchable, each row carrying the root model + effort to dispatch it at — without claiming anything.
---

Find open work in the roadmap and help me choose. Read `roadmap/README.md` for the
statuses, the frontmatter schema, and the exact pick rules.

## Steps
0. **Hot followups first.** A followup whose **parent is still `in-dev` or `in-review`** outranks
   everything (`followups` skill): present those ABOVE the other candidates, as
   `[followup] TASK-<N> — <title> (parent TASK-<M>, <parent's status>)`. Report unparseable
   task files by name and skip them — never guess their state. A followup whose parent has
   **merged** gets no such boost — it sorts on its own `priority` in step 2 like any other task.
   The step-3 "taken" flag does NOT apply to a followup's parent — a parent sitting in
   `in-review` is exactly the normal case for an open followup; only the followup's own
   `depends_on` can block it.
1. List `roadmap/tasks/TASK-*.md` and parse each file's frontmatter.
2. Filter and order with the pick rules from `roadmap/README.md`:

```
status in (backlog, todo) AND every depends_on is done
ORDER BY hot followup first, priority DESC, origin = followup first, created ASC
```

Priority is the primary key on purpose: followups refill faster than they drain, so an
origin-first order starves every `seed` permanently. Do not restore it.

3. Present 3–6 candidates as the table below. Flag any that are already **`in-dev` or
   `in-review`** (taken — do not offer to start) or blocked by a `depends_on` task that isn't
   `done`.
4. **Apply the seed lane before recommending.** Run `bash .claude/bin/roadmap-claims.sh` to see
   what is claimed right now. If **no `origin: seed` task is `in-dev` or `in-review`**, the
   recommended row MUST be the highest-ranked eligible `seed` — one concurrent slot is reserved
   for product work at all times, so a second agent broadens coverage instead of deepening the
   followup queue (`roadmap/README.md`, "The seed lane"). If a seed is already in flight, or no
   seed is eligible, recommend the top row normally and say which case applied.
5. Mark that row as the recommended pick with a one-line reason underneath, but let me choose.
   **Do not claim anything yet** — claiming (`status: in-dev`) happens in `/dispatch-task`
   right before the first edit.
6. **Give every listed row its own tier** — the root model + effort that task's dispatch
   session should run at. Model and effort are **independent axes**: pick one value on each,
   never a bundled pair. Read the tier map and "Choosing the tier" in
   `.claude/orchestration/WORKFLOW.md` first.

   **Axis A — model, from _capability_ demand.** Ask what the orchestrator must *reason* about.
   Never how many files change:
   - `sonnet` — the change's shape is already settled; the work is executing a specified edit.
     No design space to search.
   - `opus` — **the baseline.** Real design decisions inside a subsystem, or coordinating a
     known plan across several packages. Most rows land here.
   - `fable` — only genuinely open-ended or long-horizon work: the acceptance criteria say
     "decide whether/how", the design space is wide AND unresolved, or the task is a multi-hour
     autonomous run. It costs twice Opus — name the reason in the Note cell.

   **Axis B — effort, from _exploration_ demand.** Start at the model's default (`high`), then move:
   - `xhigh` — wide repo survey, repeated tool calling, many parallel readers, or a long-horizon
     agentic loop.
   - `high` — the default: complex reasoning over a bounded surface.
   - `medium` — scoped work whose file pointers the task file already names.
   - `low` — one genuinely mechanical edit; the task file already supplies the checklist.
   - `max` — not a root tier. If correctness dominates that far, spend it in the REVIEW fan-out
     instead (`ultracode-orchestration`), where it buys independent verification rather than a
     deeper single reasoner.

   **A change's breadth is an effort signal, not a capability one** — more packages means more
   files to read and more tool calls, which is Axis B. A mechanical rename across four packages
   is `sonnet` / `xhigh`, not a `fable` row.

   **Escalate one axis at a time, and prefer raising effort over switching model.** Both axes
   above baseline in a single step needs its reason written in the Note cell — it is the most
   expensive cell in the matrix and should never be reached by a checkbox.

   Judge from the task file, its acceptance criteria, and its `depends_on` alone. **Keep this
   cheap**: do not open the codebase, fan out explorers, or start planning the work to decide
   the tier — that spend belongs to the dispatch session. One paragraph of reading per task,
   two cells of output.

   **The tiers are advice; I am the final decider.** If I name a different model or effort for
   a row, use mine in the hand-off and don't argue the point.

If I'm away, do NOT auto-pick — print the table and wait for an explicit choice.

## Closing output

One table, every dispatchable row tier-tagged and ready to paste — never a single-task hand-off
and never an inline dispatch. Order the rows exactly as step 2 orders them; the recommended row is
whichever step 4 selects, which is not always the top row.

| Task | Title | Status | Pri | Origin | Model | Effort | Note |
| ---- | ----- | ------ | --- | ------ | ----- | ------ | ---- |
| TASK-12 | … | todo | high | seed | `opus` | `high` | ← recommended (seed lane: none in flight) |
| TASK-53 | [followup] … | backlog | medium | followup | `sonnet` | `medium` | parent TASK-41 (done) |
| TASK-9 | … | backlog | medium | seed | `opus` | `xhigh` | design settled, cost is the repo-wide survey |
| TASK-7 | … | todo | low | seed | `sonnet` | `high` | blocked by TASK-4 (in-dev) |

Prefix followup rows with `[followup]` in the Title cell and name the parent plus its status in
Note. Use Note for the one thing that decides the row: the recommendation marker (naming which
seed-lane case applied), an unmet dependency, or `taken`. Add the one-line reason for the
recommended pick directly under the table, not inside it.

Then the paste-ready hand-off, with `<n>` / `<model>` / `<effort>` taken from whichever row I
pick:

```
/clear
/model <model from that row>
/effort <effort from that row>
/dispatch-task TASK-<N>
```

`/clear` comes first because the dispatch session should start on clean context, and the tier is
a session-level setting — it has to be chosen before `/dispatch-task` runs, never inside it.
`/dispatch-task` is tier-agnostic and will run at whatever it is handed. A command cannot set
`/model` or `/effort` itself, which is why these four lines are mine to paste.
