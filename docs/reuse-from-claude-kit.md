# What we can reuse from the `.claude/` kit

The repo currently contains **only** a `.claude/` directory: a portable "Claude Code agent kit" — a
multi-stage, multi-model engineering pipeline extracted from a real project and stripped of its identity.
This note records what's worth adopting for the take-home and what to skip, so we don't over-invest.

## What the kit gives us

- **Roadmap-as-tracker** — one markdown file per task under `roadmap/tasks/`, frontmatter = state. We
  are reusing this directly to track the take-home (see `roadmap/README.md` + `roadmap/tasks/*`).
- **A pipeline contract** — `.claude/orchestration/WORKFLOW.md`: TASK → PLAN → IMPLEMENT → REVIEW →
  VERIFY → LIVE-VERIFY → FINISH → MERGE → CLOSE-OUT, with per-stage model tiers.
- **Agents** — `implementer`, `reviewer`, `verifier`, `live-verifier`, `roadmap-runner`.
- **Skills** — `roadmap-task`, `test-authoring`, `code-reviewer`, `pr-description`, `docs`, `dev-stack`,
  `web-verify`, `followups`, `ultracode-orchestration`.
- **Rules that auto-load per path** — `.claude/rules/`: markdown 120-col wrap, comment discipline,
  TS code style (verb-led names, roadmap-linked TODOs), determinism, UI rules.
- **Guard hooks + tooling** — bash/path/skill guards, roadmap/ADR/session shell tooling, `clone-and-work.sh`.

## What we adopt for THIS task (high value, low cost)

| Reuse | Why it fits the take-home |
| --- | --- |
| `roadmap/tasks/*.md` format + frontmatter | The user asked for tasks tracked as md files — this is the ready-made convention. |
| `rules/shared/markdown-style.md` (120-col) | Keeps every doc we write consistent and review-clean. |
| `rules/shared/code-style.md` + `comments.md` | Verb-led naming, JSDoc on public API, no noise comments — senior-signal in the code. |
| `rules/shared/unit-test-implementation.md` + `test-authoring` skill | Tells us how/where to place tests; the comment service is a TDD-worthy zone. |
| `code-reviewer` skill checklist | Self-review the diff before submitting. |
| `pr-description` skill | The submission itself is effectively a PR description / README. |
| ADR idea (`docs/decisions/`) | The take-home explicitly wants an "explanation of major design decisions" — ADR format is the natural home. |
| Stack assumptions (pnpm + TS + vitest + Biome) | Aligns with Blotato's real stack (Fastify + TS + Supabase). |

## What we deliberately SKIP (cost > value for a take-home)

- **The multi-clone / multi-model orchestration** (`clone-and-work.sh`, per-task git clones, port
  blocks). It presupposes a git repo + pnpm workspace + turborepo + lefthook + CI. This project isn't a
  git repo yet; standing all that up is out of scope for a scoped take-home. We keep the *tracker* and
  *rules*, not the *dispatch machinery*.
- **`roadmap-status.sh --create` id allocation.** It commits to `main` via git + lefthook. No git repo
  here, so we **allocate task ids by hand** (`TASK-1`…`TASK-8`) and note it. If we `git init` the repo
  for submission, the tooling becomes usable again.
- **Playwright `web-verify` / `live-verifier`.** This take-home is a backend API — no browser UI to verify.
- **Turborepo/CI gate wiring.** A single-package repo is enough; we keep the *spirit* of the gate
  (`format && lint && typecheck && test`) as local scripts without the turbo/CI layer.

## Net decision

Reuse the **conventions** (task tracker, rules, doc/ADR structure, test discipline, stack choices) and the
**mental model** of the pipeline as our checklist. Do **not** stand up the full clone/CI orchestration —
it's built for an ongoing multi-engineer repo, not a scoped deliverable. This keeps us fast while still
signaling that we read and understood the engineering culture the kit encodes.
