---
id: TASK-7
title: Write the design-decisions doc and AI-usage note
status: done
priority: medium
depends_on: [TASK-3, TASK-4, TASK-5, TASK-6]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

The take-home explicitly grades the **"explanation of major design decisions"** — Sabrina says she is
evaluating reasoning, not whether our solution matches hers. Write `docs/design-decisions.md` (ADR-flavored)
covering the major forks and the trade-offs behind each. Include the required **AI-usage** note.

## Acceptance criteria

Explain, with the alternative we rejected and why, at least:

- **Cache-in-DB vs. live-passthrough** for reading comments (latency, rate limits, offline queryability).
- **Normalized relational schema vs. per-platform JSON** — how we keep native fidelity + queryability.
- **The adapter/registry boundary** — why this is the extensibility seam and what we chose not to abstract.
- **Reply lifecycle + idempotency** — pending→posted states, avoiding double-posts.
- **Threading model** — flat vs. nested, and how platform differences are reconciled.
- **REST shape** — why these endpoints/verbs, error taxonomy, pagination choice.
- **What we'd do next with more time** (webhooks/real-time sync, moderation, backfill jobs, per-platform
  OAuth, observability).
- **AI-usage note:** which AI tools were used and how (research, scaffolding, test generation, review),
  per the take-home instruction.

## Notes / pointers

- Reuse the ADR framing from `.claude/` (`docs/decisions/`) and the `pr-description` skill's structure.
- Keep it decision-dense, not a tutorial — the reviewer wants the "why", concisely.

## Result

Delivered `docs/design-decisions.md`: one section per required topic (cache-in-DB vs. live passthrough,
normalized schema vs. JSON blob, adapter/registry boundary, reply lifecycle + idempotency, threading model,
REST shape, what's next, AI-usage note), each citing the relevant ADR(s) rather than re-deriving them —
synthesis, not new decisions, so no new ADR was needed for this task itself. Corrected one accuracy issue in
the subagent's first draft of the AI-usage note before closing: it overstated human involvement, implying
each wave's judgment calls were individually confirmed by the human; in fact the human only paced the waves
("start wave 1," "continue to wave 4 when TASK-4 finishes") and every reconciliation inside a wave was an
autonomous AI call, verified (not pre-approved) by the orchestrator and recorded for after-the-fact review —
corrected to state this plainly, since overclaiming oversight in an AI-usage disclosure would undercut the
point of writing one.
