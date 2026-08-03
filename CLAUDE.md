# CLAUDE.md — project context (always loaded)

> Entry point for Claude Code CLI. This file is auto-loaded every session; the docs it links are the full
> detail. Read this first, then the linked doc for whatever you're working on.

## What this is

A **take-home interview** for the **Senior Fullstack Software Engineer** role at **Blotato** (AI
social-media automation platform; founder **Sabrina**). This is **not** a real Blotato repo — it's our
own deliverable. Full brief (verbatim) + interview context: [docs/research/takehome-brief.md](docs/research/takehome-brief.md).

**The task:** design and partially implement a **comment system** for a multi-platform social-media
scheduling API. Four required operations: retrieve comments for a published post, reply to a comment,
support multiple platforms, expose via REST. Deliverables: **DB schema, API design, TypeScript code,
design-decisions writeup** (+ documented assumptions + an AI-usage note).

**How it's graded:** Sabrina evaluates **reasoning and engineering decisions**, explicitly *not* whether
our solution matches her real implementation. The `docs/design-decisions.md` writeup matters as much as the
code. AI-tool use is allowed and should be described.

## Stack (mirror Blotato's real one)

**Fastify + TypeScript + Postgres** (Supabase is their managed Postgres — write portable SQL, no
vendor-only features). Tests: **vitest**. Format/lint: **Biome**. Single package, kept lean — see the
reuse decision below for why we don't stand up the full multi-clone/CI machinery.

## Blotato API conventions to feel native to

Our endpoints should read like an extension of Blotato's existing `/v2` surface:

- Base `…/v2`, REST/JSON, auth header **`blotato-api-key`** (missing/invalid → `401`).
- **Nested resource objects**; an **`accountId`-centric** model (a published post → connected account →
  platform). 9 platforms today (IG, TikTok, LinkedIn, FB, X, Threads, Bluesky, Pinterest, YouTube),
  "more in future" — extensibility is the core axis being tested.

Detail + sources: [docs/research/blotato-and-role.md](docs/research/blotato-and-role.md).

## Where everything lives

| Area | Path |
| --- | --- |
| Company / API / role research | [docs/research/blotato-and-role.md](docs/research/blotato-and-role.md) |
| Verbatim take-home brief | [docs/research/takehome-brief.md](docs/research/takehome-brief.md) |
| What we reuse from the `.claude/` kit | [docs/reuse-from-claude-kit.md](docs/reuse-from-claude-kit.md) |
| Task tracker (state = frontmatter) | [roadmap/README.md](roadmap/README.md) → `roadmap/tasks/TASK-*.md` |
| Assumptions *(to write — TASK-2)* | `docs/assumptions.md` |
| DB schema *(to write — TASK-3)* | `docs/schema.md` + `migrations/` |
| API design *(to write — TASK-6)* | `docs/api.md` |
| Design decisions + AI-usage *(TASK-7)* | `docs/design-decisions.md` |
| Source code *(to write)* | `src/` (adapters · service · routes · db) |

## How work is tracked

One markdown file per task under `roadmap/tasks/` — the **frontmatter is the state**
(`backlog → in-progress → review → done`). Task ids are allocated by hand (`TASK-1`…`TASK-8`) because
this isn't a git repo yet. Pick order: priority first, then respect `depends_on`. Dependency order:
TASK-1 scaffold → TASK-2 assumptions → TASK-3 schema → TASK-4 platform adapters → TASK-5 comment service
→ TASK-6 REST API → TASK-7 design decisions → TASK-8 README + submission.

## Project skills (load on demand via the Skill tool)

Five task-shaped skills tailored to this take-home live under `.claude/skills/`. They reuse the kit's
generic skills (`docs`, `test-authoring`, `dev-stack`, `pr-description`, `code-reviewer`) for mechanics
rather than duplicating them:

- **`architecture`** — structural decisions: schema shape, the platform-adapter boundary, sync model,
  reply lifecycle, layering. Records ADRs.
- **`documentation`** — the graded written deliverables (assumptions, schema, API, design-decisions, README).
- **`development`** — implementing the TypeScript (routes · service · adapters · repository) within the layering.
- **`testing`** — the TDD zones (service + schema contracts) and the fake-adapter strategy.
- **`wave-execution`** — running `roadmap/tasks` in dependency waves via parallel subagents, with a
  mandatory documentation gate after each wave before the next opens.

## The `.claude/` kit

The repo began as a portable Claude Code agent kit (multi-agent pipeline, roadmap tracker, rules, hooks).
We **reuse its conventions** — the `roadmap/tasks/*.md` tracker, the code/markdown/test rules under
`.claude/rules/`, the ADR + PR-description structure — but **skip its multi-clone / turborepo / CI
orchestration** as overkill for a scoped take-home. Rationale: [docs/reuse-from-claude-kit.md](docs/reuse-from-claude-kit.md).

## Working conventions (from `.claude/rules/`)

- **Markdown** wraps prose at 120 cols (not inside code fences/tables).
- **TypeScript**: strict; verb-led names (`getComments`, `isPublished`); JSDoc on public API only; no
  narrating comments — comment only non-obvious constraints/invariants.
- **Tests**: the comment service (TASK-5) + schema (TASK-3) are TDD-worthy zones (shared contracts;
  ordering/threading decides what a human sees) — write tests first there.
- **Local gate** before calling anything done: `pnpm format && pnpm lint && pnpm typecheck && pnpm test`.
- Never commit secrets — `.env.example` only.
