---
name: roadmap-task
description: Use when creating a roadmap task file — id allocation, frontmatter template, dependency links, and a re-read write-proof.
---

# Creating a roadmap task

Tasks live in the repo as files under `roadmap/tasks/`, one file per task. Read
`roadmap/README.md` for the tracker contract (statuses, pick rules, single-writer rule). Roadmap
files are written ONLY in the primary checkout, never inside task clones.

## 1. Gather the fields
- **Title** — one imperative line.
- **Priority** — `high` / `medium` / `low` (default `medium`).
- **Origin** — `seed` / `followup` / `fix`; a followup also sets `parent:` to the task it was
  discovered under (see the `followups` skill), otherwise `parent: null`.
- **depends_on** — keys of tasks that must be `done` before this one can be picked. Only ever list
  a task that genuinely blocks this one.
- **Goal / Acceptance criteria** — a short scope; note any safety or product-invariant
  implications.

Ask only for what you genuinely can't infer from context.

## 2. Create the file
- **Do not scan for an id and do not invent one** — write `roadmap/tasks/NEW-<slug>.md` (the
  filename the id is allocated into, once the writer assigns it) with `id: NEW` in the frontmatter.
- Write the template (dates via `date +%F`):

```yaml
---
id: NEW
title: <one imperative line>
status: backlog
priority: medium
assignee: null
depends_on: []
parent: null
origin: seed
created: <YYYY-MM-DD>
updated: <YYYY-MM-DD>
---

## Goal
…one paragraph…

## Acceptance criteria
- …

## Notes / pointers
- …
```

`assignee` starts `null` and is stamped automatically by `roadmap-status.sh` when the task
becomes `in-dev` — never set it by hand.

`priority` is the **primary pick key** (`roadmap/README.md`, "Pick order"), so the value written
here decides when — or whether — the task gets worked. `medium` above is the template's placeholder,
not a default to leave in place: set it against the rubric in `roadmap/README.md` ("Field notes"),
and default to `low` when torn.

- One command allocates the id, renames the file, commits it straight to main from the primary
  checkout as a metadata-only commit, and pushes — code never goes straight to main (hard rule 1):
  `bash .claude/bin/roadmap-status.sh --create roadmap/tasks/NEW-<slug>.md`. It prints
  `→ allocated TASK-<N>` — that line, not anything guessed beforehand, is the task's key.
- Exception: `/fix` creates its task with `origin: fix` and `status: in-dev` directly —
  creation IS the claim:
  `bash .claude/bin/roadmap-status.sh --create roadmap/tasks/NEW-<slug>.md in-dev`
  with `status: in-dev` already written into the file; every other origin starts at
  `status: backlog`.

**Safety gate:** if the task touches a TDD-mandatory zone (canonical list: `WORKFLOW.md` → "Mandatory-TDD
zones"), say so in the body and note that TDD is mandatory. Never encode a weakened invariant in a task —
record a decision instead (an ADR in `docs/decisions/`, per WORKFLOW.md).

## 3. Prove the write
The proof is the script's re-read block **plus** the `→ allocated TASK-<N>` line — report both
verbatim rather than assuming the key. Re-reading the file it names is what guards the
phantom-write failure mode, where a create silently no-ops or lands half-written. Report the task
key (read from the output, never assumed) + path and that the dependency links are in place.

## Recording a dependency on an existing task later
Discovered after creation: add the blocker's key to the task's `depends_on` array and bump
`updated:` — one edit, then re-read to prove it.

## Gotchas
- **Only use values the tracker contract defines** (statuses, priorities, origins listed in
  `roadmap/README.md`) — the pick logic skips files it can't parse.
- **Status changes follow the flow** in `roadmap/README.md` (backlog/todo → in-dev → in-review →
  done / canceled) and always bump `updated:` — never jump a task straight to `done` (see the
  `roadmap-runner` agent for the mechanical flips).
- **Never delete a task file** — a dropped task is set to `status: canceled`; the file is the
  history.
- **A leftover `NEW-*.md` is a task with no id** — `--create` never ran, or ran and failed before it
  renamed the file. `.claude/bin/roadmap-audit.sh` reports it as a stray file awaiting allocation. A
  run that got further — renamed and stamped the file with a fresh id but crashed before pushing —
  strands an untracked `TASK-<N>-<slug>.md` instead, which looks like a normal task file, so audit
  won't flag it as stray; `git status` showing it untracked is the tell. Recover either shape the
  same way: re-run `--create` on the stranded path directly — it accepts an untracked
  `TASK-<N>-<slug>.md` too and re-allocates it a fresh id (a **tracked** file there is refused —
  that's `--rekey`'s job).
