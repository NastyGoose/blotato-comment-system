---
id: TASK-8
title: README, run instructions, and GitHub submission
status: review
priority: medium
depends_on: [TASK-6, TASK-7]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-04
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

## Result

Local scope complete: root `README.md` delivered (overview, run/migrate/test instructions, a table linking
all four required deliverables + assumptions in one hop, an honest reuse note). Gate independently verified
green: `pnpm install && pnpm typecheck && pnpm lint && pnpm test` (79 tests passing). `.gitignore` confirmed
still accurate (`node_modules/`, `dist/`, `.env` all correctly ignored; no stray untracked file falls outside
what's expected).

**Status is `review`, not `done`, deliberately**: the remaining acceptance criteria — `git commit`, pushing
to a public GitHub repo, and drafting the reply email to Sabrina — are outward-facing/hard-to-reverse actions
the task's own Notes say to run past the human first, and this session's git-safety rules only allow commits
the human explicitly requests. Nothing was committed, pushed, or sent. Left for the human to decide:
1. Whether to commit the current working tree (everything from TASK-1 onward is still uncommitted on top of
   the one pre-existing `chore: bootstrap...` commit).
2. Whether/where to push (repo name, public visibility) and create the GitHub repo.
3. The reply email to Sabrina with the resulting link — drafting it is in scope once (1) and (2) are done;
   sending it is the human's call regardless.

**Update 2026-08-04:** (1) and (2) are done. All work committed in task-grouped commits (`git log`), pushed
to the public repo **https://github.com/NastyGoose/blotato-comment-system** (`main` as default branch, CI
green on the initial-publish PR — both the blocking gate and the non-blocking e2e job). Only the email draft
(3) remains — status stays `review` until that's handed to the human to send.
