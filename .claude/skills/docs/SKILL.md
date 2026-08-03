---
name: docs
description: Use when reading or editing project documentation — repo docs are the single source of truth; diagrams as text; schema-doc sync.
---

# Project docs — source of truth & mechanics

## Read the source of truth before designing
In-repo docs are the SOURCE OF TRUTH for all documentation — there is no external wiki, mirror, or
sync machinery. Root `CLAUDE.md` lays them out in tiers: always-loaded essentials (root
`CLAUDE.md` + `.claude/rules/*`), then the full reference (`docs/product-brief.md`,
`docs/testing-conventions.md`, ADRs in `docs/decisions/`), the tracker (`roadmap/`), and the
pipeline contract (`.claude/orchestration/WORKFLOW.md`). Read these as files.

Process/workflow questions (branching, stages, commit format, standards) are answered from
`.claude/orchestration/WORKFLOW.md`. Product-scope questions are answered from
`docs/product-brief.md` and the ADRs that resolve its markers.

**Read the relevant doc before designing, don't guess from memory** — the most common avoidable
mistake is building against a remembered, now-stale spec. Any **binding** constraint (the standing
invariants in `.claude/rules/`, the hard rules in `WORKFLOW.md`) must come from a **fresh**
read every time, never a cached snapshot.

## Diagrams are text (Mermaid), never screenshots
Author diagrams as ```mermaid``` code blocks — they stay diff-friendly plain text, render inline in
most viewers, and are editable in review. A pasted screenshot rots and can't be reviewed.

## Keep schema/architecture docs in sync with code
A schema or architecture diagram must be updated in the **same unit of work** as the code change it
describes — if the repo has a shared schema or contract package (`packages/<pkg>`) that several
others consume, that is the clearest case: its diagram is the one every consumer reads. Consider
keeping a **current** + a **target** diagram and moving items from target → current as work lands,
so the doc always reflects reality plus the agreed direction.
