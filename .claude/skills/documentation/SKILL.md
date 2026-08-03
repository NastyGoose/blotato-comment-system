---
name: documentation
description: Use when producing the take-home's required written deliverables — assumptions, schema doc, API doc, design-decisions writeup, README. Reuses the kit `docs` + `pr-description` skills for mechanics.
---

# Documentation — the take-home's graded written deliverables

The written docs are graded as heavily as the code (root `CLAUDE.md`: Sabrina evaluates reasoning). This
skill covers **what** to write and **where**; for the mechanics — source-of-truth discipline, Mermaid
diagrams, schema/code sync — defer to the kit's existing **`docs`** skill (don't duplicate it). Prose
style follows `.claude/rules/shared/markdown-style.md` (120-col wrap).

## The required deliverables and their homes

| Deliverable | File | Owning task |
| --- | --- | --- |
| Documented assumptions | `docs/assumptions.md` | TASK-2 |
| Database schema | `docs/schema.md` (+ `migrations/`) | TASK-3 |
| API design | `docs/api.md` | TASK-6 |
| Major design decisions | `docs/design-decisions.md` + ADRs in `docs/decisions/` | TASK-7 |
| AI-usage note | section in `docs/design-decisions.md` | TASK-7 |
| Run + overview | root `README.md` | TASK-8 |

Every one of these must be reachable in **one hop from the README** — the reviewer should never hunt.

## What each doc must actually do

- **assumptions.md** — state each unspecified detail *and the position we took*, so the reviewer judges a
  decision instead of guessing at a gap. Cover the list in the TASK-2 file (sync model, threading, reply
  semantics, platform differences, tenancy, out-of-scope).
- **schema.md** — a Mermaid ERD + a paragraph per non-obvious choice (native-id + surrogate PK, `jsonb`
  metadata, the uniqueness/idempotency constraint, indexes for the two hot reads). Kept in sync with the
  migration in the *same* change (per the `docs` skill).
- **api.md** — one section per endpoint: method + path, auth, request schema, response schema, status
  codes, an example request/response pair. Mirror Blotato's `/v2` + `blotato-api-key` conventions.
- **design-decisions.md** — decision-dense, not a tutorial. For each major fork: what we chose, the
  alternative rejected, why. Structure it with the **`pr-description`** skill's shape (context → decision
  → trade-offs). End with "what I'd do next" + the AI-usage note.
- **README.md** — overview → run/test steps → deliverable map → assumptions link. Written with the
  `pr-description` skill for tone/structure.

## Method

1. Read the source of truth first (the `docs` skill's core rule): the relevant `docs/research/*`, the
   roadmap task, and the code being documented — never write from memory.
2. Write the decision *and its why*; a doc that only states *what* is noise the reviewer can read from code.
3. Diagrams as Mermaid text. Keep schema/API docs synced with code in the same unit of work.
4. Cross-link: each doc links the ADRs and task files it derives from.
