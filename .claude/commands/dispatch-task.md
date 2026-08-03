---
description: Work ONE roadmap task end-to-end in an isolated clone, splitting stages across model tiers per WORKFLOW.md. Opens the PR, squash-merges it once the gate is fully green, then closes out; keeps the task in-dev/in-review until the merge lands.
---

Drive one roadmap task through the full multi-model pipeline. Read
`.claude/orchestration/WORKFLOW.md` (the binding contract, including the **two hard rules**)
and `roadmap/README.md` (the tracker contract) first.

**Tier-agnostic.** This command runs at whatever root model + effort the session was started
with. The tier is a per-task decision the human makes before dispatch — `/pick-task` recommends
it, the human sets it with `/model` + `/effort` (see "Choosing the tier" in WORKFLOW.md). Do not
re-validate it, do not propose switching, and never change it mid-run: the two commands don't
second-guess each other on tier. The stage dispatches below still carry their own tiers.

Argument: `$ARGUMENTS` = the task id to work (e.g. `TASK-3`) or "pick one". Followups are
ordinary roadmap tasks here (`origin: followup`) — same id scheme, same claim; when picking,
they outrank everything else only while their parent is still `in-dev` / `in-review`.

## Steps
1. **TASK (inline).** Survey the roadmap before doing anything — dispatch `roadmap-runner`
   DISCOVER (or read inline). Build the full open picture from `roadmap/tasks/*.md`
   frontmatter:
   - **all open tasks + their statuses** (everything not `done`/`canceled`),
   - **what's workable** — `status: backlog` or `todo` with every `depends_on` task `done`,
   - **what's blocked** — mark a candidate blocked if any `depends_on` task isn't `done`.
     Never propose a blocked task as workable.
   Then pick: if `$ARGUMENTS` names an id, validate it's open and unblocked; if it says
   "pick one", present the workable candidates in the `roadmap/README.md` pick order — hot
   followups (parent still in flight) first, then priority, then origin, then oldest, with the
   seed lane applied to the recommendation — and let me choose. **Do not auto-pick if I'm away.**
   Once chosen, confirm it isn't already **`in-dev` or `in-review`** (taken by another
   session), then claim it in the **primary checkout only** (single-writer rule) with
   `bash .claude/bin/roadmap-status.sh TASK-<N> in-dev` — one step for the frontmatter flip, the
   metadata-only commit (`TASK-<N>: in-dev`) and the push to `origin/main`. Quote its re-read
   frontmatter block as the proof of the write (hard rule 2 starts here).
2. **Isolate.** Create a clone + branch (parallel work must not race on HEAD):
   `bash .claude/clone-and-work.sh feature/TASK-<N>-<slug>` (or `fix/TASK-<N>-<slug>`)
   The script also allocates the clone's port block, writes its `apps/web/.env` (`WEB_PORT`,
   `EXTRA_PORT`) — `apps/web` being the conventional path for a browser app — and installs
   dependencies. Bring the app up inside the clone with `pnpm dev` only when a stage needs it
   (`dev-stack` skill). Then do all stage work inside the printed clone directory. Roadmap
   edits stay in the primary checkout — a clone's copy of `roadmap/` is stale by definition.
3. **UNDERSTAND · DESIGN · PLAN (you, inline, top tier + xhigh).** Read the task file + refs.
   Write the plan: numbered steps + file pointers + acceptance criteria. This plan is the
   contract handed to every dispatch below. For feature-scale work fan out with feature-dev
   code-explorer / code-architect; write the plan per superpowers writing-plans; scale
   intensity per the ultracode-orchestration skill.
4. **IMPLEMENT.** Dispatch `implementer` per step with the plan step + skills to load.
5. **REVIEW.** Two parallel dispatches, both fresh-context: `reviewer` with the plan + the
   diff, and the feature-dev plugin's `code-reviewer` agent with the diff and **no plan** —
   a plan-blind adversarial pass. Weigh its caveats (WORKFLOW.md REVIEW row): it suppresses
   findings below 80 confidence and has no Bash, so it can't execute anything — it pairs
   with `reviewer`, never replaces it.
6. **VERIFY.** Dispatch `verifier` with the exact proving commands
   (`pnpm format && pnpm lint && pnpm typecheck && pnpm test`, plus the plan's targeted
   tests).
7. **LIVE-VERIFY.** If there is a runtime surface, observe the change on the clone's own
   dev-server port (`web-verify` skill). Skip — and say why — for docs/types/tests-only changes.
8. **ENCODE.** Only when LIVE-VERIFY returned a path-library delta: dispatch `implementer`
   (low effort) to land the drafted path/journey under the web app's E2E dir (`apps/web/e2e/`)
   and run it green (`pnpm --filter @yourproject/web test:e2e`). Skip silently on "no delta".
9. **FINISH (inline).** Commit titled `TASK-<N>: <short description>` (engineering standards
   in WORKFLOW.md) using commit-commands commit, then push the branch and open the PR
   (commit-commands commit-push-pr) with a body per the `pr-description` skill (what changed,
   task id, testing notes). Then, in the primary checkout,
   `bash .claude/bin/roadmap-status.sh TASK-<N> in-review` — flip, commit, push, re-read proof in
   one step. Before closing ANY task: record newly-discovered out-of-scope work as followup task
   files (`followups` skill) instead of widening this branch.
   - **Leave the task `in-review`** (hard rule 2) — it does not move to `done` until the merge
     actually lands.
10. **MERGE (inline).** Check hard rule 1's gate before touching the PR: REVIEW findings
   resolved or explicitly accepted, VERIFY green, LIVE-VERIFY done or skipped-with-reason, and
   every required check green (`gh pr checks <n> --watch`). All green → `gh pr merge --squash`
   (no `--delete-branch`: `close-out.sh` deletes the branch and needs the ref), then confirm the
   squash is on `main` (`git -C <primary> fetch && git log origin/main --oneline -1`) and report
   the merge commit.
   - **Anything red, pending-forever, or ambiguous → stop and report.** Never `--admin`, never
     force past a check, never push code straight to `main`. Merging to escape a failing gate
     is the one thing this command must not do.
   - If I've said in this session that I want to review before merge, honour that and stop at
     PR-open instead.
11. **CLOSE-OUT (after the merge is confirmed on `main`).** In the primary checkout run
   `bash .claude/bin/roadmap-status.sh TASK-<N> done` (flip + `TASK-<N>: done` commit + push; show
   the re-read proof), then tear the branch down from the primary checkout:
   `bash .claude/bin/close-out.sh TASK-<N>` — it deletes the branch locally and on `origin`,
   removes the clone, and frees its port block. The script re-verifies the merge itself
   (squash merges included) and refuses if the branch isn't in `main`; if it refuses, the
   merge didn't land — report that instead of passing `--force`. Preview with `--dry-run`
   when anything looks off.
   Finally, ask before starting the next task.

Never dispatch two agents that share one mutable resource (port block, working tree) at once.
