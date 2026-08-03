---
id: TASK-12
title: Global review pass — highlight areas of improvement across the whole system
status: done
priority: low
depends_on: [TASK-9, TASK-10, TASK-11, TASK-13, TASK-14, TASK-15]
parent: null
origin: seed
created: 2026-08-03
updated: 2026-08-03
---

## Goal

Once logging (TASK-9), Swagger (TASK-10), the e2e tier (TASK-11), Docker Compose (TASK-13), Husky hooks
(TASK-14), and CI/CD (TASK-15) all land, run a holistic review across the entire delivered system — schema,
adapters, service, routes, docs, all ADRs, and these six additions — to surface gaps, inconsistencies, or
improvement areas a task-by-task build can miss (e.g. a decision made early that a later task quietly
invalidated, or a doc that's drifted from the code it describes). This is a QA/polish pass, not a redesign:
findings get recorded, not silently fixed, unless genuinely trivial.

## Acceptance criteria

- Use the `code-reviewer` skill (or `/code-review`) across the full codebase/diff, not just the latest
  task's changes — a genuinely global pass, cross-referencing docs against code (e.g. does `docs/schema.md`
  still match `migrations/0001_init.sql`; does `docs/api.md`'s error table still match `error-response.ts`
  after TASK-10's response-schema additions).
- Explicitly check cross-task consistency: do all of `docs/decisions/0001`–`0009` still hold given the
  logging/Swagger/e2e additions, or did any of them (e.g. ADR 0008's named concurrency gap) get addressed and
  need a status update (superseded, not silently left stale)?
- Produce a written, severity-ranked findings list (file:line where applicable) — a new "Review findings"
  section in `docs/design-decisions.md`, or a standalone `docs/review-notes.md` — covering: correctness
  risks, test-coverage gaps, security considerations (the api-key comparison, TASK-9's log redaction), and
  anything worth adding to "what we'd do next" that TASK-7 didn't already capture.
- Every finding gets a stated disposition: fixed now (only if trivial), recorded as a new followup task
  (non-trivial), or explicitly accepted as out of scope with a one-line reason — no finding left dangling.
- Local gate stays green throughout; any trivial fixes made during this pass are covered by existing or
  minimally-added tests.

## Notes / pointers

- Deliberately last in the roadmap: it depends on TASK-9/10/11 landing first so it reviews the system as it
  will actually be submitted, not a snapshot that's immediately stale.
- Keep it a genuine audit, not a rubber-stamp — the take-home's whole grading axis is reasoning, and a
  self-identified gap that's honestly disclosed reads stronger than a submission that implies everything is
  perfect.

## Result

Delivered `docs/review-notes.md`: a genuinely skeptical, severity-ranked audit (Critical/High/Medium/Low/Nit)
across the whole system, not a rubber-stamp. Zero Critical findings. Three High findings, each recorded as a
new followup (not fixed inline, per the task's own rule that logic/query changes aren't "trivial"):
**TASK-19** — on-demand sync (ADR 0007) runs on every `GET`, not just a cold cache, defeating the
cache-in-DB rationale's rate-limit/latency argument on repeated reads; **TASK-18** — a `pending` reply is
visible (with blank/placeholder fields) through `GET .../comments` during its brief in-flight window, though
ADR 0003/`docs/schema.md` state a client never observes one; **TASK-17** — sync-detected soft-delete is fully
documented (ADR 0005, `docs/schema.md`) but was never implemented — nothing ever sets `deleted_at` on a
removed comment. Three ADRs (0003, 0005, 0007) got a short status addendum pointing at the closing followup,
bodies unchanged. Three Medium findings (a narrow timing side-channel in the api-key length check, accepted
as low-exposure at this scale; two stale docs, fixed directly — the AI-usage note and a missing
Swagger/e2e/CI pointer from the README). Several Low/Nit items accepted with stated reasoning. Explicitly
verified clean: no other repository method shares TASK-16's ambiguous-join pattern; ADR 0008's concurrency
gap unchanged by later work; ADR 0012's Swagger-dev-only claim still holds; schema/API docs still match code
exactly. Gate green throughout: `pnpm format && pnpm lint && pnpm typecheck && pnpm test` (86 tests passing).
