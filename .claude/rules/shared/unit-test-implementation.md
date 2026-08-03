---
paths:
  - "**/*.unit-spec.ts"
  - "**/*.unit-spec.tsx"
---

# Unit tests — implementation rules

(Auto-loads only in unit-spec files. Tier decisions — unit vs integration vs
component — live in the `test-authoring` skill.)

- Zero external dependencies — collaborators mocked via `vi.fn()` / `vi.mock()`; no file I/O,
  network, or subprocesses (spawning a real external tool is integration territory). Each test
  exercises one code path; use `it.each()` / `describe.each()` for input permutations.
- **Two happy paths per unit with optional inputs — full and minimum** (schema payload,
  options object, props): full proves optionals take effect, minimum pins injected defaults
  (or their absence); no optional inputs → one happy path + a one-line comment saying so.
- **Invalid-input tests pin where and why, not just failure** — for schema validation assert
  the failing issue's `path` (and `code` when it disambiguates) from the validator's
  non-throwing parse (e.g. Zod's `safeParse`), not merely that parsing failed.
- **No soft asserts** as the only assertion on a value (`toBeDefined`, `toBeGreaterThan(0)`,
  `not.toBeNull()`…) — if the value is knowable, assert the value.
- Browser-app units: `@testing-library/react` + `jsdom` + `@testing-library/jest-dom` matchers;
  prefer `screen.getByRole()`/accessible queries over test IDs; mock data loading, not
  components. Setup file lives in the app package (e.g. `apps/web/src/test-setup.ts`).
- Skipped tests reference the bug's roadmap task:
  `it.skip("TASK-<N> | <summary> — see roadmap/tasks/TASK-<N>-<slug>.md. <expected post-fix behavior>.")`
  with the body asserting the POST-FIX shape.
