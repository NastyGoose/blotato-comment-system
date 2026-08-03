---
paths:
  - "**/*"
---

# Comments

Code is read by developers who read code fluently. A comment that describes WHAT the code does is noise — they can
read it.

Before writing any comment, ask: can a competent developer recover this from the code itself? If yes, delete it.

- Comment public methods and API shortly, follow JSDOC
- In other cases: **Default to NO comments**. Add one ONLY for a reason the code cannot reveal: a hidden constraint,
  a subtle invariant, a workaround for a specific bug, or behavior that would surprise a reader who understood the code
  and still guessed wrong.
- Never narrate behavior or restate the name/signature (e.g. `// Get user` above `getUser()`, an XML doc comment
  repeating the method signature).
- Don't reference the current task / fix / callers ("used by X", "added for the Y flow") — that rots fast and belongs
  in the PR description.
- Prefer self-documenting code (clear naming) over a comment.

## Examples worth keeping

Hidden constraint from an external system:

```ts
// Postgres caps a statement at 65,535 bind parameters — a wider batch fails at execute time, not at build time.
const batches = chunk(rows, Math.floor(65535 / columnsPerRow))
```

Subtle invariant the types don't express:

```ts
// Rows arrive pre-sorted by createdAt; the merge below depends on that order.
return mergeSortedRows(pageA, pageB)
```

Workaround for a specific, documented bug:

```ts
// fs.watch fires duplicate change events per save on macOS (documented Node caveat) — debounce the rebuild.
const onChange = debounce(rebuild, 50)
```

Behavior a competent reader would confidently guess wrong:

```ts
// An empty include list means "include everything", not "nothing" — mirrors git pathspec semantics.
if (include.length === 0) return allFiles
```
