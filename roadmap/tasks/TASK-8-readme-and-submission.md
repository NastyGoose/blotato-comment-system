---
id: TASK-8
title: README, run instructions, and GitHub submission
status: backlog
priority: medium
depends_on: [TASK-6, TASK-7]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Package the deliverable for submission: a clear top-level `README.md`, verified run/test instructions, and
a public GitHub repo whose link goes back to Sabrina by email. First impression of the whole take-home.

## Acceptance criteria

- Root `README.md`: one-paragraph overview → how to run (`pnpm install`, migrate, `pnpm dev`, `pnpm test`)
  → where each required deliverable lives (schema, API design, TS code, design decisions) → assumptions link.
- The four required deliverables are each findable in one hop from the README.
- `pnpm install && pnpm typecheck && pnpm lint && pnpm test` all green (the local "gate").
- `git init`, sensible `.gitignore` (node_modules, dist, .env), clean commit history.
- Push to a **public** GitHub repo; confirm the link resolves; draft the reply email to Sabrina with the link.

## Notes / pointers

- Do NOT commit any secrets/API keys — `.env.example` only.
- Sending the email / creating the repo are actions to run past the human first (external, outward-facing).
- The `.claude/` kit is included in the repo — the README can note we reused its tracker + rules
  conventions (see `docs/reuse-from-claude-kit.md`) as an honest account of process.
