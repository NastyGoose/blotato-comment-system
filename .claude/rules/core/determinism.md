---
paths:
  - "packages/**"
---

# Determinism

> **Example rule.** This is one of the two sample project invariants shipped with the kit — replace it with an
> invariant your own repo actually has, keeping the shape: a `paths:` glob, a one-line statement, bullets that say
> how it is enforced, and Bad/Good examples.

The glob above is deliberately broad so the rule loads out of the box — narrow it to the packages this invariant
actually governs.

Same inputs produce byte-identical output. Rerunning the pipeline over the same sources and the same working tree
must yield the same bytes, so two runs can be diffed and every difference that shows up is a real one.

- No timestamps, no randomness, no environment leakage (locale, machine, directory enumeration order) in anything
  that reaches the output.
- Never let `Map`/`Set`/object iteration order reach the output — every user-visible collection is explicitly sorted
  with a documented tiebreak, path-lexicographic as the last tiebreak.
- Compare strings by code units, never `localeCompare` — locale varies by machine.
- Determinism is transitive: a value handed to a downstream consumer carries the same guarantee it does in the
  output, so fix its ids and its ordering before it leaves the module rather than relying on the consumer to sort.

## Examples

Bad — wall-clock output makes every run differ:

```ts
return { schemaVersion: 1, generatedAt: new Date().toISOString(), items }
```

Bad — Map iteration order leaks into the output:

```ts
return { items: [...itemMap.values()], links }
```

Good — explicit sort with a documented tiebreak (priority desc, then rule id, then source path, then line):

```ts
items.sort(
  (a, b) =>
    rankPriority(b.priority) - rankPriority(a.priority) ||
    compareCodeUnits(a.ruleId, b.ruleId) ||
    compareCodeUnits(a.source.file, b.source.file) ||
    a.source.line - b.source.line,
)
```
