# Multi-model per-task workflow — yourproject

> The binding contract every dispatch follows. **Tracked in git** — only runtime state
> (`.claude/local/`, `.claude/settings.local.json`) stays untracked.

## Two hard rules (never relax these)

1. **Merge only on a fully green gate — never to work around a red one.** The pipeline MAY merge
   its own PR (squash), but only when ALL of these hold: REVIEW findings resolved or explicitly
   accepted, VERIFY green (`pnpm format && pnpm lint && pnpm typecheck && pnpm test` + the plan's
   targeted tests), LIVE-VERIFY done or skipped with a stated reason, PR open with every required
   check green, and the diff matching the plan. Then `gh pr merge --squash` (no `--delete-branch` —
   branch teardown is `close-out.sh`'s job, and it needs the ref) and continue to CLOSE-OUT. If
   anything is red, missing, or ambiguous — **stop and report**. Never push code straight to
   `main`, never bypass a failing or pending check (`--admin`, force-merge, re-running a check
   until it flakes green), and never merge someone else's branch.
2. **A task stays `in-dev` / `in-review` in the roadmap until its branch is actually merged.**
   Set `status: in-dev` before the first edit; `status: in-review` when the PR is open and the gate
   is green; `status: done` ONLY after the merge is confirmed on `main` (the pipeline's own merge
   counts as confirmation once verified). Every tracker write is proven by re-reading the file and
   quoting the updated frontmatter.

## What this project is

Product, workspace layout, and architecture live in root `CLAUDE.md` (always loaded — not restated
here). Fill in what this contract adds for your repo, and keep it to the facts the pipeline needs:

- **What it builds** — `<PRODUCT_ONE_LINER>`: one line saying what this project is and who it is for.
- **Where it lives** — GitHub at `<GITHUB_OWNER>/<REPO_NAME>`, visibility `<REPO_VISIBILITY>` (public
  or private); task branches become PRs and `.github/workflows/gate.yml` runs the gate on each one.
- **Deploy target** — `<DEPLOY_TARGET>`: where and how it ships, or `NONE` while nothing ships yet.
- **Decisions that shape the pipeline** — recorded as ADRs in `docs/decisions/`; cite the relevant
  one here rather than restating it.

## Where work is tracked — the in-repo roadmap

One markdown file per task in `roadmap/tasks/` (`TASK-<N>-<slug>.md`); the frontmatter is the state.
See `roadmap/README.md` for the frontmatter schema, status flow, pick rules, id allocation, and
the single-writer rule. Never guess a task's state from memory — read the file live.

## Working agreement

1. **Read the source of truth before designing** — the roadmap task file + `docs/product-brief.md`
   and the ADRs in `docs/decisions/`. Process (branching, commits, merge policy): the Engineering
   standards section below.
2. **Match the decided stack.** No new framework/storage/transport without a recorded reason.
3. **Keep the first version simple.** Call out overengineering instead of building it.
4. **Record non-obvious decisions**: architecture → ADR in `docs/decisions/` (tracked, goes through
   the branch); task-local decisions → the task file's Notes / pointers section.
5. **Tests before claims.** Never say something works without running its proving command.

## The stages (main agent orchestrates; each stage is a real dispatch)

The split is only real when each stage is an actual subagent dispatch — running a reasoning stage
inline silently collapses it onto the session model. Trivial tasks may collapse tiers; the split
is the default, not ceremony.

| Step | Who / model / effort | Notes |
| --- | --- | --- |
| **TASK** | main, **inline** (discovery → `roadmap-runner`, haiku) | Survey `roadmap/tasks/` (backlog/todo, all `depends_on` done). Pick order is priority-first with a reserved seed lane (`roadmap/README.md`, "Pick order"); only a followup whose parent is still in flight jumps it. Pick, confirm not already claimed — `status:` is the lock. **Set `status: in-dev` before the first edit** (hard rule 2; primary checkout only — single-writer rule). |
| **UNDERSTAND · DESIGN · PLAN** | main, **the session tier** (per-task — "Choosing the tier" below) | The one reasoning stage the orchestrator runs itself (fan-out: feature-dev `code-explorer`/`code-architect`; shape the intent with superpowers `brainstorming`, write it with `writing-plans`; library/API docs via context7 — never from memory; **any UI look-and-feel decision via the `frontend-design` plugin**, per `.claude/rules/web/ui.md`; intensity per `ultracode-orchestration`). Output: numbered steps + file pointers + acceptance criteria — the contract for every stage below. |
| **IMPLEMENT** | dispatch `implementer` (mid tier), medium | One planned step at a time. superpowers `test-driven-development` mandatory in the TDD zones below; repo `.claude/rules/*` self-enforced; tests authored per the test-authoring skill. Minimal diffs elsewhere. Never commits. |
| **REVIEW** | two parallel dispatches: `reviewer` (high tier) + feature-dev `code-reviewer` (plugin agent, reused as-is) | Both fresh-context, never the implementer. `reviewer` (a tier above the implementer) gets the plan + the diff: the repo `code-reviewer` skill checklist; a security lens whenever the diff touches this project's sensitive surface — `<SENSITIVE_SURFACES>`, e.g. file-system access, subprocess/git execution, or the rendering of untrusted input — checklist: the Security section of the repo `code-reviewer` skill (the `security-guidance` plugin runs automatically as hooks, not as a loadable lens); this project's own invariant lenses (the auto-loading rules under `.claude/rules/`); for UI diffs (`apps/web` in this kit's example layout) two further **distinct** lenses — `web-design-guidelines` (accessibility/interaction) and `react-best-practices` (React 19 + render cost). feature-dev `code-reviewer` gets the diff and **no plan** — a plan-blind adversarial pass judging the change on its own terms. Its two caveats, either of which can cost findings: it suppresses everything below 80 confidence (a low-scoring latent hazard can still be worth knowing — `reviewer` carries those), and it has no Bash, so it can never execute anything — which is why it pairs with `reviewer` rather than replacing it. Optional pre-pass: the built-in `simplify` skill on the touched files. Report-only. |
| **VERIFY** | dispatch `verifier` (low tier) | Runs the exact proving commands verbatim, reports exit codes. Default set: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` + the plan's targeted tests. Never fixes; failures escalate to main. |
| **LIVE-VERIFY** | dispatch `live-verifier` (mid tier) | Observe the change on the checkout's own dev-server port via the Playwright MCP (`web-verify` skill). Evidence, not a bare verdict. SKIP for docs/types/tests-only changes; returns a **path-library delta** (drafted path/journey as text) for any uncovered flow worth keeping — or an explicit "no delta". |
| **ENCODE** | dispatch `implementer` (mid tier), low effort | Only when LIVE-VERIFY returned a path-library delta: land the drafted path/journey under the web app's E2E dir (`apps/web/e2e/`), compose from existing paths, and run the new journey green (`pnpm --filter @yourproject/web test:e2e` — its proving command) so the coverage lands in the same PR as the change it pins. No delta → no dispatch. |
| **FINISH** | main, **inline** | Commit(s) titled `TASK-<N>: <description>` (Engineering standards below) → push the branch → open the PR with the `pr-description` skill body → wait for required checks. Task → `in-review` (primary checkout). Record decisions + out-of-scope followups. How: the `dispatch-task` command. |
| **MERGE** | main, **inline** | Gate check per hard rule 1; all green → `gh pr merge --squash`, then confirm the squash landed on `main`. Anything red/pending/ambiguous → stop and report instead. |
| **CLOSE-OUT** | main, **inline**, *after the merge is confirmed on `main`* | Task → `done` (re-read proof); tear the branch down with `close-out.sh TASK-<N>` (deletes the branch here + on `origin`, removes the clone, frees the port block); finally ask before the next task. How: the `dispatch-task` command. |

## Tier map — bump only this block on model releases

- top tier   → `fable`   (most capable; plan + safety-critical implement + safety review)
- high tier  → `opus`    (review)
- mid tier   → `sonnet`  (implement, live-verify)
- low tier   → `haiku`   (verify, mechanical I/O)

## Choosing the tier — recommended by `/pick-task`, decided by the human

The **root** tier (the orchestrator that runs TASK · PLAN · FINISH inline) is chosen once per task,
before dispatch. Default baseline when nothing says otherwise: a **high-tier** orchestrator at
`high` effort. It is chosen once and held for the session on purpose — effort is a request-level
setting, and changing it mid-conversation invalidates the prompt cache.

- **Model and effort are independent axes.** Model answers *how hard is this to reason about*;
  effort answers *how much exploration does it need*. Tuning effort is usually the better lever —
  reach for it before switching model, escalate one axis at a time, and treat top-tier-plus-`xhigh`
  as needing a stated reason rather than a rule that fires on its own. A change's **breadth is an
  effort signal, not a capability one**: more packages means more files to read and more tool
  calls, not deeper reasoning.
- **`/pick-task` recommends** one value on each axis with a one-line rationale, deciding from the
  task file alone so the recommendation itself stays cheap. Model: mid tier when the change's shape
  is already settled, high tier as the baseline for real design decisions, top tier only for
  genuinely open-ended or long-horizon work whose design space is still unresolved. Effort: start
  at `high`, `xhigh` for wide surveys and long agentic loops, `medium`/`low` for scoped or
  mechanical edits. `max` is not a root tier — that spend belongs to the REVIEW fan-out, where it
  buys independent verification instead of a deeper single reasoner. The full rule lives in the
  `pick-task` command; this block is the contract it implements.
- **Its closing output is a table, not a single pick** — one row per dispatchable task, each already
  carrying its own model + effort, followed by the paste-ready hand-off
  `/clear` → `/model <m>` → `/effort <e>` → `/dispatch-task TASK-<N>` for whichever row the human takes.
  `/pick-task` never dispatches inline: a command cannot set `/model` or `/effort`, so the tier is
  only ever established by the human pasting those lines into a fresh session.
- **The human is the final decider** — the recommendation is advice, and `/model` + `/effort` before
  dispatch are what actually set the tier.
- **`/dispatch-task` is tier-agnostic** — it runs at whatever session it is handed: no
  re-validation, no override, no mid-run switch. The two commands never second-guess each other on
  tier.

Stage dispatches below the root keep their own tiers from the map above. Escalate to heavier fan-out
(parallel readers, judge panels, adversarial verify) **per-stage, never session-wide** — PLAN
and REVIEW are where it pays (see the `ultracode-orchestration` skill).

## Mandatory-TDD zones

A mandatory-TDD zone is code whose wrong answers are silent and expensive, and where a test is the
only thing that would have caught them. A zone qualifies if any of these hold:

- **Shared contracts** — types, schemas, or wire formats that more than one package trusts at
  runtime; drift here stays invisible until it reaches a consumer.
- **Rules engines and scoring** — anything whose output is a judgement (classification, ranking,
  eligibility, thresholds): the engine *and* every individual rule.
- **Derivations you cannot eyeball** — traversals, reachability, aggregation, incremental
  recomputation; the output is plausible-looking whether or not it is right.
- **Anything that decides what a human is shown**, or in what order.

List this repo's own zones here so IMPLEMENT can act on them without re-deriving the rubric:
`<CRITICAL_ZONE_1>`, `<CRITICAL_ZONE_2>`, … — each named by path, with one line on why it qualifies.

Elsewhere: test-after where practical; the gate still requires green
`pnpm format && pnpm lint && pnpm typecheck && pnpm test` and the test-file naming convention
(`*.unit-spec.ts(x)` / `*.int-spec.ts` — `docs/testing-conventions.md`). `*.e2e-spec.ts` journeys
are local-only Playwright (`apps/web/e2e/`), excluded from the gate.

## Work isolation — one clone per task

Each task runs in its own **git clone** on its own branch AND its own **port block** of two ports.
`bash .claude/clone-and-work.sh feature/TASK-<N>-<slug>` (or `fix/…`) sets everything up: clone,
branch, install, port-block allocation (`10000 + N×100`: `+00` the web app's dev server `WEB_PORT`,
`+01` the second project-defined port `EXTRA_PORT`), the clone's `apps/web/.env`. Branch naming:
`feature/TASK-<N>-<slug>` and `fix/TASK-<N>-<slug>`; `chore/` reserved for kit-internal tooling
without a task. Task branch → PR → **squash-merge on a green gate** (the pipeline's own merge, hard
rule 1) → `bash .claude/bin/close-out.sh TASK-<N>` undoes the whole setup in one call: branch
deleted here and on `origin`, clone removed, port block freed. It verifies the merge before deleting
anything — squash merges leave no ancestry, so the plain `git branch --merged` answer is not
trusted. Never run two agents that share one mutable resource (a working tree, a port block) at
once. Roadmap files are written only in the primary checkout — never in a clone (single-writer
rule, `roadmap/README.md`) — and `roadmap-status.sh` is the one writer for all three jobs: a status
flip (`roadmap-status.sh TASK-<N> <in-dev|in-review|done>`, which edits, proves, commits and pushes
to `origin/main` in one call), id allocation (`roadmap-status.sh --create <path>` — the caller never
picks an id), and duplicate repair (`--rekey --file <path>`).

## Engineering standards

- Commits / PR titles: `TASK-<N>: <description>` for task work; `chore: <description>` for kit/infra
  work without a task.
- Branches: `feature/TASK-<N>-<slug>` · `fix/TASK-<N>-<slug>` · `chore/<slug>` (kit-internal only).
- `main` must always pass the gate: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.
- CI mirrors the gate on every PR — and only on PRs, since squash-merge means the commit landing on
  `main` was already gated as the PR head. `.github/workflows/gate.yml` runs `lint`, `typecheck` and
  `test` through `turbo run --affected`, so a PR is checked across the packages its own diff can
  reach rather than every package in the workspace; `pnpm lint` is the read-only stand-in for
  `pnpm format` (which writes). Whether that check is **advisory or blocking** is a repo-level
  decision — branch protection and rulesets can require a GitHub plan or a visibility setting the
  repo does not have — so record here which applies: `<CI_ENFORCEMENT>` (advisory, or required via
  branch protection). Root files that change task behaviour must be declared in `turbo.json`'s
  `globalDependencies` or `--affected` cannot see them.
- **A second workflow may exercise the shipped artifact on every PR** — building and installing
  what the repo publishes catches packaging breakage the gate never sees. Keep any such extra
  workflow **advisory** — never a required check, so it can never block a merge on its own. A
  signal worth blocking on belongs in the gate itself, not in a second workflow beside it.
- **The local gate stays the full gate.** VERIFY runs `pnpm format && pnpm lint && pnpm typecheck &&
  pnpm test` unnarrowed — CI's `--affected` narrowing is a cost control on a machine-independent
  second opinion, never a reason to check less before pushing.
- **The gate also includes shell lint**: `pnpm lint` runs `turbo run lint lint:shell`, and
  `.github/workflows/gate.yml` adds `turbo run lint:shell --affected` as its own step. `lefthook.yml`
  carries the rest — `pre-commit` runs the roadmap audit on every commit; `pre-push` runs shellcheck,
  the ADR provenance check, and the roadmap self-test, each glob-gated to fire only when its own
  trigger is in the push range: `.sh` for shellcheck, `docs/decisions/*.md` for ADR provenance, and
  only `roadmap-status.sh` for the self-test.
- Squash merge only (`gh pr merge --squash`), gated on hard rule 1. No merge
  commits, no rebase-merge, no direct push to `main` except metadata-only roadmap commits — and
  those go through `.claude/bin/roadmap-status.sh TASK-<N> <status>`, which flips, commits and pushes
  in one step (never edit-then-commit by hand; an unpushed status is invisible to other sessions).
- A merged branch is deleted, not kept: `close-out.sh` at CLOSE-OUT is what deletes it, here and on
  `origin`. No merged task branch outlives its close-out.
- Unmerged branches stale for 30 days get flagged for deletion.
- Release / hotfix / deploy process: none — that section gets written when a deploy target exists.

## Followups — new roadmap task, separate branch

Out-of-scope work discovered mid-task becomes a NEW task file (`origin: followup`,
`parent: <current TASK-N>`), recorded immediately in the primary checkout (see the `followups` skill
and `roadmap/README.md`) instead of widening the current branch. A followup outranks everything
else during picking **only while its parent is still `in-dev` / `in-review`**; after the parent
merges it sorts on its own `priority`, so give it one deliberately (rubric in `roadmap/README.md`).
A followup is worked later in its own clone/branch.

## Commands (`.claude/commands/`)

- `/pick-task` — scan the roadmap, propose candidates, recommend the root model + effort; don't
  claim yet. Ends with the `/clear` → `/model` → `/effort` → `/dispatch-task` hand-off.
- `/dispatch-task TASK-<N>` — work one task through the full pipeline in its own clone, at whatever
  tier the session was started with.
- `/fix <bug>` — diagnosis-led fix of a bug you describe, in a clone; recorded as an `origin: fix`
  task file at claim time so the roadmap stays the single history.

## Deliberately skipped

- **A planner subagent.** Setting the tier at the session level is what keeps PLAN inline and
  orchestrator-owned — the arrangement mid-flight re-planning needs, since the orchestrator holds
  the whole task in context. A fallback planner agent would reintroduce exactly the decoupling that
  choice removes, and letting dispatch re-judge the tier risks it disagreeing with `/pick-task`.
- **`/monitor` and `/validate-dev`** — they return when telemetry and deploy targets exist.

## Agents (`.claude/agents/`)

`implementer` · `reviewer` · `verifier` · `live-verifier` (Playwright MCP) · `roadmap-runner`
(roadmap file I/O). Each agent's model, tools, and guard hooks are pinned in its own frontmatter —
the tier map above is the intent, the frontmatter is the enforcement; don't restate models here.
REVIEW's plan-blind pass reuses the feature-dev plugin's `code-reviewer` agent as-is — nothing
repo-local to write or maintain for it.

## Skills (`.claude/skills/`) — load on demand

`docs` · `ultracode-orchestration` · `followups` · `roadmap-task` · `test-authoring` · `dev-stack` ·
`web-verify` · `code-reviewer` · `pr-description`.

This project's own invariants live as path-scoped rules in `.claude/rules/` (auto-load on the files
they govern); there is no separate skill for them.

## Plugin skills this repo leans on — no repo-local fork of any of them

| Concern | Owner |
| --- | --- |
| UI visual direction / aesthetic | `frontend-design` (the design authority — see `.claude/rules/web/ui.md`) |
| Accessibility · interaction · UX audit | `web-design-guidelines` |
| React 19 · render performance | `react-best-practices` |
| Component API shape (boolean-prop creep, reuse) | `composition-patterns` |
| Library / framework / CLI docs | `context7` — never answer library questions from memory |
| Intent-shaping before a plan · plan writing | superpowers `brainstorming` · `writing-plans` |
| TDD in the mandatory zones | superpowers `test-driven-development` |
| Bug diagnosis (`/fix`) | superpowers `systematic-debugging` |
| Automated security review (pattern warnings, LLM diff review, commit review) | `security-guidance` — hooks that run on their own; nothing to load at REVIEW |
| Mechanical simplification | the built-in `simplify` skill (suggested by `reviewer`, run deliberately) |
| commit → push → PR mechanics | `commit-commands` |

Design questions go **through `frontend-design`**, not through a hand-maintained design doc in this
repo: one authority, kept current by the plugin. Do not add a repo-local design skill.
