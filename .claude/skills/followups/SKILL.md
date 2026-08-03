---
name: followups
description: Use when recording, listing, claiming, completing, or dropping a followup task — out-of-scope work found mid-task becomes a new roadmap task file (parent + origin followup), worked later in its own branch.
---

# Followups — part of the roadmap

A followup is out-of-scope work discovered while working a task. It becomes a NEW task file in
`roadmap/tasks/` with `origin: followup` and `parent: <the task you were working>` — recorded
immediately, worked later in its own clone/branch. The queue and the roadmap are one system: there
is no separate followup store, and no ticketless class of work — the tracker is a local file, so
even scaffold/infra followups get a task file. **Never widen the current branch** — record instead
of growing its scope.

Roadmap files are edited ONLY in the primary checkout, never inside task clones — a clone's copy is
stale by definition (single-writer rule, `roadmap/README.md`).

## File format — a normal roadmap task file

Create it with the `roadmap-task` skill — it owns the id allocation and the frontmatter template
(one copy, no restating it here). The two followup-specific fields: `origin: followup` and
`parent: <the task being worked when this was discovered>`. Body: Goal / Acceptance criteria /
Notes — written for a session with zero context (file pointers, why it matters).

## Record

Write the file as `roadmap/tasks/NEW-<slug>.md` with `id: NEW` and `status: backlog` (dates via
`date +%F`) in the primary checkout, then let the writer allocate the id, commit and push it:
`bash .claude/bin/roadmap-status.sh --create roadmap/tasks/NEW-<slug>.md`. It prints
`→ allocated TASK-<N>` — that is the followup's key. Then return to the task at hand — the current
branch's scope does not grow.

## List (what /pick-task runs)

Scan `roadmap/tasks/*.md` frontmatter. Only `backlog`/`todo` tasks whose `depends_on` are all
`done` are eligible; order them per "Pick order" in `roadmap/README.md` — a followup outranks
everything **only while its parent is still `in-dev` / `in-review`**, then priority, then origin as
a tiebreak, then oldest. A file whose frontmatter doesn't parse: report the filename as unparseable
and skip it — never guess its state.

Two consequences worth holding onto when recording one:

- **`priority` is what schedules a followup** once its parent has merged, so the value you write at
  record time decides whether it is ever worked. Use the rubric in `roadmap/README.md` ("Field
  notes") and default to `low` when torn — most followups are internal hygiene, and `low` is how
  they stay out of the way of product work rather than a way of losing them.
- **One concurrent slot is reserved for `origin: seed` work** (the seed lane). Recording a followup
  never competes with that slot, which is why recording freely is safe: the queue can grow without
  stalling the product.

## Claim (the file is the lock)

BEFORE any code edit, in the primary checkout: `bash .claude/bin/roadmap-status.sh TASK-<N> in-dev` —
it sets `status:` + `updated:`, prints the re-read proof, commits and pushes. A file already
`in-dev` that you didn't set is TAKEN — pick another. The parent task's status is untouched — a
followup has its own lifecycle.

Then isolate as usual: `bash .claude/clone-and-work.sh <branch>` (branch `feature/TASK-<N>-<slug>` or
`fix/TASK-<N>-<slug>`) — own port block, separate branch. Commit titles reference the followup's own
key (`TASK-12: ...`), never the parent's. Your OWN interrupted followup (status you set, work
stopped) is resumable: re-read the file and carry on — the lock guards against OTHER sessions, not
resumption.

## Hand over

When the PR is open and the gate is green: set `status: in-review` + bump `updated:`, with re-read
proof. Then hard rule 1 applies as for any task — squash-merge on a fully green gate, stop and
report otherwise.

## Close-out (only after the merge is confirmed on `main`)

Set `status: done` + bump `updated:`, with re-read proof. The file stays `in-review` until the
merge is confirmed (hard rule 2 applies to followups too).

## Drop

Set `status: canceled` + a one-line reason in the body. Never delete the file — it is the history.
