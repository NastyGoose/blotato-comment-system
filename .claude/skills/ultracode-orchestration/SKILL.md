---
name: ultracode-orchestration
description: Use when deciding how hard to orchestrate a task stage — where ultracode fan-out pays (PLAN, REVIEW) and why the other stages stay lean.
---

# Ultracode — per-stage orchestration intensity

**Ultracode is an orchestration *intensity*, not a model tier**: xhigh reasoning effort +
multi-agent fan-out (parallel readers, judge panels, adversarial verify). It buys quality where
the work is **divergent reasoning + verification** — independent perspectives change the outcome
— and little where work is convergent, mechanical, or observational. So concentrate it on
**PLAN and REVIEW**; keep *doing* (IMPLEMENT), *running* (VERIFY), *observing* (LIVE-VERIFY), and
*coordinating* (TASK/FINISH) lean.

Escalate **per stage, never session-wide** — a blanket session xhigh quietly pulls
implement/verify up too, flattening the model split that the whole pipeline depends on.

**Scale the fan-out to task risk.** A one-line fix gets one reviewer, no panel; a
safety-critical or broad task gets the full fan-out below.

## Per-stage lift
- **TASK / FINISH — none.** Mechanical coordination I/O; keep it cheap.
- **UNDERSTAND · DESIGN · PLAN — yes, highest leverage.** Parallel readers (one per doc + code
  subsystem) → judge panel of 2–3 independent designs, scored → synthesis → a completeness critic
  ("what's unread / unconsidered?"). A flawed plan poisons every stage below it, and this stage
  is cheap relative to implement.
- **IMPLEMENT — routine: none.** A single TDD edit stream; pipeline only across *genuinely
  independent* steps, clone/worktree-isolated. Safety-critical: add an adversarial edge-case /
  test-generation agent before coding starts.
- **REVIEW — yes, strong.** Parallel lenses (correctness · critical-zone contact · conventions/
  altitude · plan-conformance · security) → each finding adversarially refuted by independent
  skeptics; only confirmed findings survive. Fan-out amplifies the fresh-context rule — N fresh
  contexts instead of one.
- **VERIFY — none.** Deliberately dumb and cheap; fan-out adds nothing.
- **LIVE-VERIFY — none.** The value is observing the real surface, not reasoning fan-out.

(If the harness exposes a Workflow/multi-agent primitive, this is where you'd script the fan-out;
otherwise realize it as several parallel subagent dispatches at the PLAN and REVIEW stages.)
