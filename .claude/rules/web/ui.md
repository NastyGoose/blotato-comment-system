---
paths:
  - "apps/web/**/*.tsx"
  - "apps/web/src/styles.css"
  - "apps/web/index.html"
---

# Web UI

`apps/web` is the example path for a browser app in this scaffold — repoint the globs above at wherever your UI
actually lives.

Design and React decisions are **not** re-derived per task and **not** owned by a repo-local design doc. They come
from the `frontend-design` plugin:

- **Visual direction** (aesthetic, typography, spacing, colour, "does this read as a templated default") →
  the `frontend-design` skill. Invoke it before shaping new UI or restyling existing UI — never freehand a look.
- **Accessibility / interaction / UX audit** → the `web-design-guidelines` skill. It is the checklist any UI diff
  is measured against; `frontend-design` decides, `web-design-guidelines` verifies.
- **React 19 + render performance** → the `react-best-practices` skill.
- **Component API shape** (a component growing boolean props, or one that wants to be reusable) →
  the `composition-patterns` skill.

Registry-based component skills such as `shadcn` apply only where a registry already exists. This scaffold's example
app is React 19 + Vite with plain CSS (`apps/web/src/styles.css`) — no `components.json`, no registry — so they do
not apply as shipped; check your own stack before assuming either way. The durable rule holds whichever stack you have:
adding a component registry, or a second styling system alongside the one already in use, is an architectural change
and not a task detail — it needs a recorded decision (an ADR) first, or the UI ends up styled two ways by accident.

Write-time expectations that hold regardless of which skill you loaded:

- The UI **renders** data produced elsewhere and never derives it itself — no ranking, scoring, or other domain
  logic in the app package (that lives in `packages/<pkg>`).
- Types come from the shared schema package (`@yourproject/<pkg>`) and are inferred, never re-declared —
  the UI does not restate a data shape it consumes.
- Interactive state stays observable: focus, hover, disabled, loading, empty, and error states are all designed and
  visible — a control that changes something with no visible feedback is a defect, not a minor polish item.
- Whatever render-time invariant the domain rules impose, the UI enforces it instead of papering over it — the
  shipped example is `.claude/rules/core/anchors.md`: an item whose evidence cannot be verified is not rendered.
- Rendering must stay deterministic — identical input produces an identical picture, so any layout or ordering the
  UI computes is seeded and sorted (`.claude/rules/core/determinism.md`).
- Component tests are `*.unit-spec.tsx` next to the component (`docs/testing-conventions.md`); real-browser
  evidence comes from the `web-verify` skill at LIVE-VERIFY, not from a screenshot pasted into a claim.
