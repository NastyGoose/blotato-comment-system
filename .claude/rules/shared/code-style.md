---
paths:
  - "**/*.{ts,tsx}"
---

# Code style

- **TODOs must link a roadmap task.** Format: `TODO(TASK-<N>): <what and why>` (e.g. `TODO(TASK-3): ...`), where
  `TASK-<N>` is an existing file under `roadmap/tasks/`. Never a bare `TODO` or a placeholder key (`TODO(???)`,
  `TODO(follow-up)`).
- **Methods and functions are named with a leading verb.** `getUser`, `createOrder`, `isActive` — never a bare noun
  (`user`, `orderCreation`). Boolean-returning methods read as a question: `is`/`has`/`can`/`should`. Applies to
  class methods, standalone functions, and hooks (`useX` — the `use` prefix is the verb).
