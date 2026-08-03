---
paths:
  - "packages/**"
  - "apps/**"
---

# Anchors

> **Example rule.** This is one of the two sample project invariants shipped with the kit — replace it with an
> invariant your own repo actually has, keeping the shape: a `paths:` glob, a one-line statement, bullets that say
> how it is enforced, and Bad/Good examples.

The globs above are deliberately broad so the rule loads out of the box — narrow them to the packages this
invariant actually governs.

Every claim shown to a user carries a `file:line` anchor that resolves in the source it describes. Anything the user
cannot click through to verify must not be shown.

- Split presence from correctness: the schema enforces that the field exists (the result shape requires `anchor`);
  the code that produces the claim owns whether it is right — the anchored file must exist and the line must point
  at the code the claim is about.
- The UI never renders an unanchored claim. A claim whose anchor fails to resolve is dropped and surfaced as a
  producer defect — a machine-readable entry in the output's `diagnostics`, also printed to stderr by the CLI —
  never displayed with a guessed location. The same applies to any other user-visible anchor: strip the bad anchor,
  keep whatever else is still true, and record the strip.
- Give each drop reason its own diagnostic code, and record whichever locator survived — an escaped path when the
  input was rejected before it could be anchored, the anchor itself when the item was withheld for an unrelated
  reason (an id collision, a budget overflow). Distinguish "the location was bad" from "the location was fine but
  the item was withheld" so a reader can tell what the diagnostic is evidence of.
- A diagnostic's dropped anchor is evidence about something the user cannot see, never a click-through target.
- Copy states facts the producing rule derived, never speculation — write what the rule matched, not what might
  happen.

## Examples

Bad — a claim with nothing to click through to:

```ts
results.push({
  id: "r-12",
  ruleId: "missing-required-field",
  priority: "high",
  message: "A required field is missing somewhere in the config",
  subjectId: "config/server.yaml#timeoutMs",
})
```

Good — anchored to the exact line the rule matched:

```ts
results.push({
  id: "r-12",
  ruleId: "missing-required-field",
  priority: "high",
  message: "Required field timeoutMs is absent from the server config",
  anchor: { file: "config/server.yaml", line: 12 },
  subjectId: "config/server.yaml#timeoutMs",
})
```

Bad message copy — speculation no rule can back:

```ts
const message = "This setting will probably cause retry storms in production"
```

Good — a fact the rule derived:

```ts
const message = "retries is set to -1; the schema requires a non-negative integer"
```
