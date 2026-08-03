---
description: Fix a bug you describe — reproduce + root-cause it (systematic-debugging), fix it end-to-end in an isolated clone/branch, squash-merge the PR once the gate is fully green, and record it in the roadmap as a fix-origin task at claim time.
argument-hint: [the bug, e.g. "the CLI exits 0 after failing to write its output file"]
---

Fix **one** bug, described by you, end-to-end in THIS session but inside an **isolated git
clone** (its own branch + its own port block) so it never collides with the primary checkout
or other terminals — same isolation as `/dispatch-task`, but the input is a **bug you
describe**, not a roadmap pick. Run from the primary checkout (repo root). Obey the **two
hard rules** in `.claude/orchestration/WORKFLOW.md` (merge only on a fully green gate; a task
stays `in-dev`/`in-review` until its branch is actually merged).

The bug is: **$ARGUMENTS** — if empty, infer it from our conversation (an error we just saw,
a failing check); if still unclear, ask me for the symptom + where it shows up before doing
anything.

This is a **fix**, so lead with diagnosis, not code: use `superpowers:systematic-debugging`
to find the real root cause before touching anything. Guessing at a fix is the failure mode.

**Model roles.** DIAGNOSE is this command's PLAN — the orchestrator (top tier) keeps the
**reasoning** (root cause + fix approach are never dispatched). Everything else is an
explicit dispatch: `implementer` (sonnet; `[critical]` → `model: fable`) → `reviewer` (opus)
→ `verifier` (haiku) → `live-verifier` (sonnet, for the surface observation).

1. **FRAME** — Restate the bug in one line: **symptom**, **where observed** (which package or
   app, and which surface — a CLI invocation, a library API, an emitted artifact, or the UI),
   and any **repro** you gave me. Flag the bug `[critical]` if it touches a TDD-mandatory zone
   (canonical list: WORKFLOW.md → "Mandatory-TDD zones") — that means top tier + TDD.

2. **CLAIM** — Record the fix in the roadmap FIRST so it stays the single history: write
   `roadmap/tasks/NEW-<slug>.md` per the `roadmap-task` skill with `id: NEW`, `origin: fix` and
   `status: in-dev` — in the **primary checkout only** (single-writer rule), then let the writer
   allocate the id, commit and push it:
   `bash .claude/bin/roadmap-status.sh --create roadmap/tasks/NEW-<slug>.md in-dev`,
   proven by its `→ allocated TASK-<N>` line plus the re-read block (hard rule 2 starts here).
   Allocation happens **before** `clone-and-work.sh`, since the branch/clone name uses the id the
   script reports: `bash .claude/clone-and-work.sh fix/TASK-<N>-<slug>`; `cd` into the printed clone
   dir and do ALL code work there (read / edit / run / commit), never the primary checkout. The
   script also allocates the clone's port block, writes its `apps/web/.env` (`WEB_PORT`,
   `EXTRA_PORT`) — `apps/web` being the conventional path for a browser app — and installs
   dependencies.

3. **DIAGNOSE** — Run `superpowers:systematic-debugging`. **In the clone**: reproduce the
   bug (a failing test where TDD applies — the repro test IS that failing test — or drive
   the real surface: run the CLI against a fixture, or exercise the affected screen in the
   app), trace to the **root cause**, don't stop at the first plausible culprit. When
   the clone fights you, suspect a known clone gotcha over the bug (`dev-stack` skill). Then
   **show me the confirmed root cause + a one-line fix approach and pause for a yes** before
   editing. If diagnosis proves the bug isn't real (works as intended / already fixed), say
   so and ask me to confirm cancellation — `canceled` is a human decision, never the
   pipeline's (`roadmap/README.md`). Only on my explicit go-ahead set the task file to
   `status: canceled` with a one-line reason (re-read proof), then stop — don't invent a
   change.

4. **FIX** — On go-ahead: `implementer` (root cause + fix plan + clone path + skills to
   load; `[critical]` → `model: fable`, TDD) → `reviewer` on the diff → `verifier` with the
   proving commands (`pnpm format && pnpm lint && pnpm typecheck && pnpm test`, plus the
   plan's targeted tests) → `live-verifier` for the surface observation proving the original
   symptom is gone. Skip live-verify **only** when there's no runtime surface (types /
   tests-only) — and say so.

5. **RECORD (only if it matters)** — Most fixes need nothing. Write only if the fix rested
   on a **non-obvious call** (record per WORKFLOW.md's working agreements: project-level
   architecture → ADR in `docs/decisions/` inside this branch; task-local → a note in the
   task file's body) or is **partial** (file a follow-up task via `roadmap-task`, recording
   the `depends_on` link). Otherwise say "nothing to record."
   Record any discovered out-of-scope work as followup task files (`followups` skill)
   instead of widening this fix's branch.

6. **FINISH** — First, when LIVE-VERIFY returned a path-library delta, dispatch the same
   low-effort ENCODE step as `/dispatch-task` (`implementer`, land the drafted path/journey
   under the app's E2E dir, run it green) before finishing, so the regression journey lands in
   the same PR as the fix. In the clone: `fix/TASK-<N>-<slug>` branch, commit titled
   `TASK-<N>: <short description>`, push the branch and open the PR with a body per the
   `pr-description` skill. Then in the primary checkout:
   `bash .claude/bin/roadmap-status.sh TASK-<N> in-review` (flip + commit + push, re-read proof).
   Then **MERGE on a fully green gate only** (hard rule 1): review findings resolved, the
   proving commands green, the original symptom observed gone, every required check green →
   `gh pr merge --squash` (branch teardown comes later, not via `--delete-branch`), then confirm
   the squash landed on `main`. Anything red, pending, or ambiguous → stop and report; never
   `--admin`, never force past a check, never commit code straight to `main`.
   After the merge is confirmed: `bash .claude/bin/roadmap-status.sh TASK-<N> done` (re-read
   proof), then tear the branch down from the primary checkout:
   `bash .claude/bin/close-out.sh TASK-<N>` — it deletes the branch locally and on `origin`,
   removes the clone, and frees the port block. The script re-verifies the merge itself
   (squash merges included) and refuses if the branch isn't in `main`; if it refuses, the
   merge didn't land — report that instead of passing `--force`. Preview with `--dry-run`
   when anything looks off. When you stop mid-fix, leave the clone in place (it's the
   resume marker); resume by naming the bug.

## Notes
- **`/fix` vs `/dispatch-task`:** dispatch-task picks planned roadmap work; `/fix` takes a
  bug you hand it — no roadmap discovery, diagnosis-led, recording is conditional. Both
  isolate in a clone; both leave a `TASK-<N>` task file so the roadmap stays the single
  history.
- **One bug per terminal.** For another bug, open a new terminal and run `/fix` again.
